/*
End-to-end check of live races through the real bridge and a real SpacetimeDB
server, with three players in three processes. Not part of `odin test`: run
it with scripts/test_net_local.sh, which starts all three.

	main <uri> <database> <A|B|C> <scratch dir>

A opens a private race and writes its code to the scratch dir; B and C join
with it. A and B vote (a majority of 3), so a 5 s countdown starts without C.
They race; C explodes first, then B, then A, and the lobby finishes with A
first. A asks for a rematch, which puts the lobby back to waiting. Then B and
C leave for Quick Race, land in the same public lobby, never vote, and the
45 s auto start starts their race anyway.
*/
package race_e2e

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

import "sf:net"

role: string
started: time.Tick

log :: proc(f: string, args: ..any) {
	fmt.printf("[%s %5.1f] ", role, time.duration_seconds(time.tick_since(started)))
	fmt.printfln(f, ..args)
}

fail :: proc(f: string, args: ..any) {
	fmt.eprintf("FAIL [%s]: ", role)
	fmt.eprintfln(f, ..args)
	os.exit(1)
}

expect :: proc(ok: bool, f: string, args: ..any) {
	if !ok do fail(f, ..args)
}

// Drains events; returns the last lobby error, if any.
pump :: proc() -> (lobby_error: string) {
	e: net.Event
	for net.poll(&e) != 0 {
		text := net.str(e.text[:])
		#partial switch e.kind {
		case .Connect_Error, .Disconnected: fail("connection: %s", text)
		case .Lobby_Error:
			log("lobby error: %s", text)
			lobby_error = strings.clone(text)
		}
	}
	return
}

lobby :: proc() -> (l: net.Lobby, ok: bool) {
	ok = net.lobby(&l) != 0
	return
}

// Waits until `cond` holds for our lobby.
wait_lobby :: proc(what: string, cond: proc(l: net.Lobby) -> bool, seconds: f64 = 10) -> net.Lobby {
	t := time.tick_now()
	for time.duration_seconds(time.tick_since(t)) < seconds {
		pump()
		if l, ok := lobby(); ok && cond(l) do return l
		time.sleep(20 * time.Millisecond)
	}
	l, ok := lobby()
	fail("timed out waiting for %s (in lobby: %v, state %v, members %d)", what, ok, l.state, l.members)
	return {}
}

wait_error :: proc(seconds: f64 = 5) -> string {
	t := time.tick_now()
	for time.duration_seconds(time.tick_since(t)) < seconds {
		if e := pump(); e != "" do return e
		time.sleep(20 * time.Millisecond)
	}
	fail("expected a lobby error")
	return ""
}

me :: proc() -> (m: net.Member) {
	all: [6]net.Member
	n := int(net.members(raw_data(all[:]), len(all)))
	for &x in all[:n] do if x.me != 0 do return x
	fail("not among the members")
	return
}

// Plays a race: distance grows at 0.3 screen widths a second, reports 4
// times a second, and explodes after `life` seconds.
race :: proc(race_no: u32, life: f64) -> f32 {
	t := time.tick_now()
	d: f32
	for {
		pump()
		el := time.duration_seconds(time.tick_since(t))
		d = f32(el) * 0.3
		alive := el < life
		net.report(race_no, d, u8(100 + 20 * len(role)), alive ? 1 : 0, u32(el * 10))
		if !alive do return d
		time.sleep(250 * time.Millisecond)
	}
}

main :: proc() {
	started = time.tick_now()
	args := os.args
	expect(len(args) == 5, "usage: main <uri> <database> <A|B|C> <scratch dir>")
	role = args[3]
	code_file := fmt.tprintf("%s/code", args[4])

	expect(net.connect(fmt.ctprint(args[1]), fmt.ctprint(args[2]), "") != 0, "connect")
	for {
		e: net.Event
		if net.poll(&e) != 0 {
			if e.kind == .Connected do break
			fail("connect: %v %s", e.kind, net.str(e.text[:]))
		}
		time.sleep(20 * time.Millisecond)
	}
	log("connected")

	// No lobby yet: voting is refused, and so is a code nobody has.
	net.set_ready(1)
	wait_error()
	net.join_code("ZZZZ")
	wait_error()

	code: string
	if role == "A" {
		net.create_private()
		l := wait_lobby("my private lobby", proc(l: net.Lobby) -> bool { return true })
		expect(l.public == 0 && l.state == .Waiting, "new private lobby should be waiting")
		code = strings.clone(net.str(l.code[:]))
		log("made %s", code)
		tmp := fmt.tprintf("%s.tmp", code_file)
		expect(os.write_entire_file(tmp, transmute([]u8)code) == nil, "write code")
		expect(os.rename(tmp, code_file) == nil, "rename code")
	} else {
		for {
			data, err := os.read_entire_file_from_path(code_file, context.allocator)
			if err == nil && len(data) == 4 {
				code = string(data)
				break
			}
			time.sleep(50 * time.Millisecond)
		}
		// Lower case and spaces are fine.
		net.join_code(fmt.ctprintf(" %s", strings.to_lower(code)))
	}
	l := wait_lobby("all three", proc(l: net.Lobby) -> bool { return l.members == 3 })
	expect(net.str(l.code[:]) == code, "joined %s, wanted %s", net.str(l.code[:]), code)
	expect(l.auto_start > 30 && l.auto_start <= 45, "auto start should be counting from 45, is %.1f", l.auto_start)
	log("three in %s, auto start in %.0f s", code, l.auto_start)

	if role != "C" do net.set_ready(1)
	l = wait_lobby("countdown", proc(l: net.Lobby) -> bool { return l.state == .Countdown || l.state == .Racing })
	if l.state == .Countdown {
		expect(l.countdown > 2 && l.countdown <= 5, "majority countdown should be 5 s, is %.1f", l.countdown)
		log("countdown %.1f s", l.countdown)
	}
	l = wait_lobby("race start", proc(l: net.Lobby) -> bool { return l.state == .Racing }, 8)
	expect(l.race == 1 && l.seed != 0, "race 1 with a seed")
	log("racing, seed %x", l.seed)

	if role == "A" {
		// Too fast to be true: turned down.
		net.report(l.race, 50, 128, 1, 0)
		e := wait_error()
		expect(strings.contains(e, "too fast"), "expected too fast, got %s", e)
	}
	life := role == "A" ? 4.0 : role == "B" ? 3.0 : 2.0
	mine := race(l.race, life)
	log("exploded at %.2f", mine)

	l = wait_lobby("finish", proc(l: net.Lobby) -> bool { return l.state == .Finished }, 6)
	all: [6]net.Member
	n := int(net.members(raw_data(all[:]), len(all)))
	expect(n == 3, "3 members at the finish, got %d", n)
	best: net.Member
	for &m in all[:n] {
		expect(m.alive == 0, "%s still alive at the finish", net.str(m.name[:]))
		if m.distance > best.distance do best = m
	}
	log("finished; winner %s at %.2f", net.str(best.name[:]), best.distance)
	expect(best.distance > 1.1, "winner went %.2f", best.distance)
	if role == "A" do expect(best.me != 0, "A should win")

	// A asks for a rematch: everyone's lobby goes back to waiting.
	if role == "A" {
		time.sleep(500 * time.Millisecond)
		net.rematch()
	}
	l = wait_lobby("rematch", proc(l: net.Lobby) -> bool { return l.state == .Waiting || l.state == .Countdown })
	log("rematch: %v", l.state)
	if role == "A" do expect(me().ready != 0, "asking for a rematch should vote")

	// B and C go to Quick Race and never vote; the auto start starts it.
	if role == "A" {
		wait_lobby("the others to leave", proc(l: net.Lobby) -> bool { return l.members == 1 }, 10)
		l, _ = lobby()
		expect(l.state == .Waiting && l.auto_start < 0, "alone: no countdown, no auto start")
		net.leave_lobby()
		t := time.tick_now()
		for time.duration_seconds(time.tick_since(t)) < 5 {
			pump()
			if _, ok := lobby(); !ok do break
			time.sleep(20 * time.Millisecond)
		}
		_, ok := lobby()
		expect(!ok, "should be out of the lobby after leaving")
		log("left; done")
		return
	}
	private_id := l.id
	if role == "C" do time.sleep(1500 * time.Millisecond) // B opens the public lobby, C finds it
	net.quick_race()
	l = wait_lobby("a public lobby", proc(l: net.Lobby) -> bool { return l.public != 0 })
	expect(l.id != private_id, "Quick Race must not use the private lobby")
	l = wait_lobby("both in quick race", proc(l: net.Lobby) -> bool { return l.members == 2 })
	log("quick race %s with 2, auto start in %.0f s", net.str(l.code[:]), l.auto_start)
	l = wait_lobby("auto start", proc(l: net.Lobby) -> bool { return l.state == .Racing }, 55)
	log("auto started")
	race(l.race, 1)
	wait_lobby("finish", proc(l: net.Lobby) -> bool { return l.state == .Finished }, 6)
	net.leave_lobby()
	log("done")
}
