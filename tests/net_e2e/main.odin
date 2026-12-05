/*
End-to-end check of the Daily Race through the real bridge and a real
SpacetimeDB server. Not part of `odin test`: it needs a server. Run it with
scripts/test_net_local.sh, which starts a local server, publishes the module
and runs this twice (two different players).

	main <uri> <database> <expected other runs>
*/
package net_e2e

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"

import "sf:net"

wait_for :: proc(want: net.Event_Kind, seconds: f64 = 10) -> (e: net.Event) {
	deadline := time.tick_now()
	for time.duration_seconds(time.tick_since(deadline)) < seconds {
		for net.poll(&e) != 0 {
			fmt.printfln("  event %v %s", e.kind, net.str(e.text[:]))
			if e.kind == want do return
			if e.kind == .Connect_Error || e.kind == .Disconnected {
				fail("connection: %s", net.str(e.text[:]))
			}
		}
		time.sleep(20 * time.Millisecond)
	}
	fail("timed out waiting for %v", want)
	return
}

fail :: proc(f: string, args: ..any) {
	fmt.eprintf("FAIL: ")
	fmt.eprintfln(f, ..args)
	os.exit(1)
}

expect :: proc(ok: bool, f: string, args: ..any) {
	if !ok do fail(f, ..args)
}

main :: proc() {
	args := os.args
	expect(len(args) == 4, "usage: main <uri> <database> <expected other runs>")
	others, _ := strconv.parse_int(args[3])

	uri := fmt.ctprint(args[1])
	db := fmt.ctprint(args[2])
	expect(net.connect(uri, db, "") != 0, "connect")
	wait_for(.Connected)
	buf: [4096]u8
	expect(net.token(raw_data(buf[:]), len(buf)) > 0, "no token after connecting")

	// Submitting without starting is refused.
	expect(net.submit_run(0, 1, 1, nil, 0) != 0, "send submit_run")
	wait_for(.Run_Rejected)

	expect(net.start_daily() != 0, "send start_daily")
	ready := wait_for(.Daily_Ready)
	fmt.printfln("today is day %d, seed %x", ready.day, ready.seed)

	ghosts := int(net.pick_ghosts(ready.day))
	fmt.printfln("%d ghosts to race", ghosts)
	expect(ghosts == others, "expected %d ghosts, got %d", others, ghosts)
	for i in 0 ..< ghosts {
		info: net.Run
		path: [64]u8
		expect(net.ghost(uint(i), &info, raw_data(path[:]), len(path)) != 0, "ghost %d", i)
		fmt.printfln("  ghost %d: %s, %.2f widths, %d samples", i, net.str(info.name[:]), info.distance, info.path_len)
		expect(info.me == 0, "a ghost is my own run")
		expect(info.path_len > 0 && path[0] == 128, "ghost path didn't come through")
	}

	// Too far for the time since start_daily: refused, and that used up the attempt.
	expect(net.submit_run(ready.day, 500, 9, nil, 0) != 0, "send fast submit_run")
	wait_for(.Run_Rejected)

	// A believable run: 1.5 screen widths, one sample per PATH_STEP.
	expect(net.start_daily() != 0, "send start_daily again")
	wait_for(.Daily_Ready)
	distance := f32(1.5) - f32(others) * 0.1 // so the second player places behind
	samples := int(distance / 0.0125) + 1 // PATH_STEP in src/game/ghosts.odin
	path: [256]u8
	for &b in path do b = 128
	expect(net.submit_run(ready.day, distance, 7, raw_data(path[:]), uint(samples)) != 0, "send submit_run")
	wait_for(.Run_Saved)

	runs: [5]net.Run
	rank, total: u32
	n := int(net.board(ready.day, raw_data(runs[:]), len(runs), &rank, &total))
	for &r, i in runs[:n] {
		fmt.printfln("  #%d %s %.2f %s", i + 1, net.str(r.name[:]), r.distance, r.me != 0 ? "(me)" : "")
	}
	expect(int(total) == others + 1, "expected %d runs today, got %d", others + 1, total)
	expect(int(rank) == others + 1, "expected to place %d, got %d", others + 1, rank)
	expect(runs[rank - 1].me == 1 && len(net.str(runs[rank - 1].name[:])) > 0, "my run should have my generated name")

	net.disconnect()
	fmt.println("PASS")
}
