/*
Headless checks of the minefield, no window needed (SDL still has to be
installed to link). Run with:

	odin test tests/sim

A bot plays perfectly by following the spawner's guaranteed lane, the way a
player could by reading the field. If it ever dies, the "there's always a
path" promise is broken. Another checks that not moving gets you killed fast. A third kills the bot on purpose at different
points in the ramp and counts chain reactions. The rest check that a seed
always makes the same field, whatever the frame rate, and that the start
screen's buttons do what they say.
*/
package sim_test

import "core:fmt"
import "core:math/rand"
import "core:slice"
import "core:testing"

import game "../../src/game"

DT :: 1.0 / 60.0

// Lane of the first mine the ball hasn't passed yet: steer there.
bot_target :: proc(s: ^game.State) -> (y: f32, ok: bool) {
	best := f32(1e9)
	for m in s.mines {
		if !m.alive || m.scored do continue
		if m.x < best {
			best = m.x
			y = m.lane
			ok = true
		}
	}
	return
}

new_state :: proc(aspect: f32, seed: u64) -> ^game.State {
	s := new(game.State)
	s.aspect = aspect
	rand.reset(seed)
	game.start_run(s, seed)
	game.touch_down(s, 1, 0.8, 0.5)
	return s
}

@(test)
lane_is_always_passable :: proc(t: ^testing.T) {
	aspects := [?]f32{393.0 / 852.0, 852.0 / 393.0, 0.75}
	for aspect in aspects {
		for seed in u64(1) ..= 40 {
			s := new_state(aspect, seed)
			defer free(s)
			s.next_shield = 1e9 // no shields: a hit must mean a real death
			// 4 minutes: past both ramps and well into the plateau.
			for _ in 0 ..< 60 * 240 {
				if y, ok := bot_target(s); ok do game.touch_move(s, 1, 0.8, y)
				game.update(s, DT)
				if s.phase == .Dead do break
			}
			if seed == 1 do fmt.printfln("aspect %.2f: score %d after %.0fs, speed %.2f", aspect, s.score, s.run_time, s.speed)
			testing.expectf(t, s.phase == .Playing,
				"aspect %.2f seed %d: bot died at %.1fs, score %d", aspect, seed, s.run_time, s.score)
		}
	}
}

@(test)
standing_still_is_not_safe :: proc(t: ^testing.T) {
	SEEDS :: 40
	times: [SEEDS]f32
	for seed in u64(1) ..= SEEDS {
		s := new_state(393.0 / 852.0, seed + 500)
		defer free(s)
		s.next_shield = 1e9
		// The start tap never drags, so it never steers: the ball stays put.
		for _ in 0 ..< 60 * 120 {
			game.update(s, DT)
			if s.phase == .Dead do break
		}
		times[seed - 1] = s.phase == .Dead ? s.run_time : 999
	}
	slice.sort(times[:])
	median := times[SEEDS / 2]
	fmt.printfln("standing still: dies after %.1fs median, %.1fs worst", median, times[SEEDS - 1])
	testing.expectf(t, median < 12, "standing still survives too long: median %.1fs", median)
	testing.expectf(t, times[SEEDS - 1] < 60, "standing still survived %.1fs", times[SEEDS - 1])
}

@(test)
chains_rare_early_common_late :: proc(t: ^testing.T) {
	deaths := [?]f32{10, 30, 60, 90, 150, 200}
	RUNS :: 60
	for die_at in deaths {
		total, with_chain := 0, 0
		for seed in u64(1) ..= RUNS {
			s := new_state(393.0 / 852.0, seed + 1000)
			defer free(s)
			s.next_shield = 1e9
			for _ in 0 ..< 60 * 300 {
				if s.phase == .Dead {
					if s.dead_time > 3 do break
				} else if s.run_time < die_at {
					if y, ok := bot_target(s); ok do game.touch_move(s, 1, 0.8, y)
				} else {
					// Dive into the next mine.
					for m in s.mines {
						if m.alive && !m.scored && m.x > game.BALL_X {
							game.touch_move(s, 1, 0.8, m.y)
							break
						}
					}
				}
				game.update(s, DT)
			}
			total += s.chain
			if s.chain > 0 do with_chain += 1
		}
		fmt.printfln("died at %3.0fs: %2d/%d runs chained, %.2f chained mines per death",
			die_at, with_chain, RUNS, f32(total) / RUNS)
	}
}

Spawn :: struct {
	index:         u32,
	born, y, half: f32,
	lane:          f32,
}

// Plays a run that can't die (no steering, always invulnerable) and records
// every spawn. frame_dt picks the length of frame i.
record_field :: proc(seed: u64, seconds: f32, frame_dt: proc(i: int) -> f64) -> [dynamic]Spawn {
	s := new(game.State)
	defer free(s)
	s.aspect = 393.0 / 852.0
	game.start_run(s, seed)
	s.next_shield = 1e9
	spawns: [dynamic]Spawn
	seen := -1
	for i := 0; s.run_time < seconds; i += 1 {
		s.invulnerable = 1e9
		game.update(s, frame_dt(i))
		for m in s.mines {
			if m.alive && int(m.index) > seen {
				append(&spawns, Spawn{m.index, m.born, m.y, m.half, m.lane})
			}
		}
		for m in s.mines do if m.alive do seen = max(seen, int(m.index))
	}
	return spawns
}

steady_60 :: proc(i: int) -> f64 { return 1.0 / 60 }

// 30 to 120 Hz, changing every frame, with a few long hitches mixed in.
ragged :: proc(i: int) -> f64 {
	h := u32(i) * 2654435761
	h ~= h >> 15
	if h % 97 == 0 do return 0.09
	return 1.0 / 120 + f64(h % 1000) / 1000 * (1.0 / 30 - 1.0 / 120)
}

@(test)
same_seed_same_field_at_any_frame_rate :: proc(t: ^testing.T) {
	for seed in ([?]u64{1, 42, 0xDEADBEEF}) {
		a := record_field(seed, 90, steady_60)
		b := record_field(seed, 90, ragged)
		defer delete(a)
		defer delete(b)
		n := min(len(a), len(b))
		testing.expectf(t, n > 300, "seed %d: only %d spawns", seed, n)
		testing.expectf(t, abs(len(a) - len(b)) <= 2, "seed %d: %d vs %d spawns", seed, len(a), len(b))
		mismatches := 0
		for i in 0 ..< n {
			if a[i] != b[i] {
				if mismatches == 0 do fmt.printfln("seed %d spawn %d: %v vs %v", seed, i, a[i], b[i])
				mismatches += 1
			}
		}
		testing.expectf(t, mismatches == 0, "seed %d: %d of %d spawns differ", seed, mismatches, n)
	}
}

@(test)
different_seeds_different_fields :: proc(t: ^testing.T) {
	a := record_field(7, 20, steady_60)
	b := record_field(8, 20, steady_60)
	defer delete(a)
	defer delete(b)
	same := 0
	for i in 0 ..< min(len(a), len(b)) do if a[i].y == b[i].y do same += 1
	testing.expectf(t, same < 3, "seeds 7 and 8 share %d mine heights", same)
}

@(test)
ramp_distance_inverts :: proc(t: ^testing.T) {
	for d in ([?]f32{0, 1, 9.99, 10, 15, 33.9, 34, 60, 200}) {
		back := f32(game.ramp_distance(f64(game.ramp_time_at(d))))
		testing.expectf(t, abs(back - d) < 1e-4, "distance %v came back as %v", d, back)
	}
}

@(test)
start_screen_buttons :: proc(t: ^testing.T) {
	for aspect in ([?]f32{393.0 / 852.0, 852.0 / 393.0}) {
		s := new(game.State)
		defer free(s)
		s.aspect = aspect
		game.update(s, DT)

		race := game.menu_button_rect(s, .Race)
		tap(s, race)
		testing.expect(t, s.phase == .Ready && s.screen == .Race_Menu, "RACE should open the race menu")
		tap(s, game.menu_button_rect(s, .Race_Back))
		testing.expect(t, s.screen == .Main, "BACK should return to the start screen")

		game.touch_down(s, 2, 0.5, 0.2) // empty space: steers, doesn't start
		game.touch_up(s, 2)
		testing.expect(t, s.phase == .Ready, "a tap outside the buttons started the game")

		solo := game.menu_button_rect(s, .Solo)
		testing.expect(t, solo[3] < race[1], "SOLO should sit above RACE")
		game.touch_down(s, 3, (solo[0] + solo[2]) / 2, (solo[1] + solo[3]) / 2)
		testing.expect(t, s.phase == .Playing, "SOLO should start the game")
	}
}

tap :: proc(s: ^game.State, rect: [4]f32) {
	game.touch_down(s, 99, (rect[0] + rect[2]) / 2, (rect[1] + rect[3]) / 2)
	game.touch_up(s, 99)
}

die :: proc(s: ^game.State) {
	for _ in 0 ..< 60 * 60 {
		game.update(s, DT)
		if s.phase == .Dead do break
	}
}

@(test)
game_over_buttons :: proc(t: ^testing.T) {
	s := new(game.State)
	defer free(s)
	s.aspect = 393.0 / 852.0
	game.update(s, DT)
	tap(s, game.menu_button_rect(s, .Solo))
	game.touch_up(s, 3)
	die(s)
	testing.expect(t, s.phase == .Dead, "standing still should die")

	retry := game.menu_button_rect(s, .Retry)
	tap(s, retry)
	testing.expect(t, s.phase == .Dead, "RETRY must not work the instant you die")
	for s.dead_time < game.RESTART_DELAY do game.update(s, DT)
	game.touch_down(s, 5, 0.5, 0.2)
	game.touch_up(s, 5)
	testing.expect(t, s.phase == .Dead, "a tap away from the buttons must not restart")
	back := game.menu_button_rect(s, .Back)
	testing.expect(t, retry[3] < back[1], "RETRY should sit above MENU")
	tap(s, retry)
	testing.expect(t, s.phase == .Playing, "RETRY should start a new run")

	die(s)
	for s.dead_time < game.RESTART_DELAY do game.update(s, DT)
	tap(s, back)
	testing.expect(t, s.phase == .Ready && s.screen == .Main, "MENU should go to the start screen")
}

racer :: proc(name: string, me, ready, alive: bool, distance: f32 = 0) -> (r: game.Racer) {
	r.name_len = copy(r.name[:], name)
	r.me, r.ready, r.alive, r.distance, r.y = me, ready, alive, distance, 0.5
	return
}

@(test)
live_race_flow :: proc(t: ^testing.T) {
	s := new(game.State)
	defer free(s)
	s.aspect = 393.0 / 852.0
	game.update(s, DT)

	// Join a friend by code.
	tap(s, game.menu_button_rect(s, .Race))
	tap(s, game.menu_button_rect(s, .Join_Code))
	testing.expect(t, s.screen == .Code_Entry, "JOIN WITH CODE should show the keypad")
	for k in ([?]int{0, 1, game.KEY_COUNT - 1, 1, 2, 3}) do tap(s, game.key_rect(s, k)) // A B DEL B C D
	testing.expect(t, s.race_request == .Join && string(s.code_entry[:]) == "ABCD", "four letters should ask to join ABCD")
	testing.expect(t, s.screen == .Lobby && s.mode == .Race, "should wait in the lobby")
	s.race_request = .None

	// The server puts us in a lobby with one other player.
	v: game.Lobby_View
	v.joined, v.state, v.count = true, .Waiting, 2
	v.racers[0] = racer("Teal Comet", false, true, false)
	v.racers[1] = racer("Crimson Nova", true, false, false)
	game.set_lobby(s, v)
	game.update(s, DT)
	tap(s, game.menu_button_rect(s, .Vote))
	testing.expect(t, s.race_request == .Vote, "VOTE TO START should vote")
	s.race_request = .None

	// The race starts.
	v.state, v.race, v.seed = .Racing, 1, 77
	v.racers[0].alive, v.racers[1].alive = true, true
	game.set_lobby(s, v)
	game.update(s, DT)
	testing.expect(t, s.phase == .Playing && s.seed == 77, "racing should start the run on the lobby's seed")
	reports := 0
	for _ in 0 ..< 60 {
		game.update(s, DT)
		if s.report_pending {
			reports += 1
			s.report_pending = false
		}
	}
	testing.expectf(t, reports >= 3 && reports <= 5, "%d reports in a second, expected about 4", reports)

	// We die first: no rematch until the other one is out.
	die(s)
	testing.expect(t, s.report_pending, "dying should send a last report")
	for s.dead_time < game.RESTART_DELAY do game.update(s, DT)
	testing.expect(t, .Retry not_in game.shown_buttons(s), "no REMATCH while someone is still racing")
	place, field := game.race_place(s)
	testing.expect(t, place == 2 && field == 2, "the one still racing is ahead")

	v.state = .Finished
	v.racers[0].alive, v.racers[0].distance = false, s.run_distance + 1
	v.racers[1].alive = false
	game.set_lobby(s, v)
	game.update(s, DT)
	tap(s, game.menu_button_rect(s, .Retry))
	testing.expect(t, s.race_request == .Rematch, "REMATCH should ask for one")
	s.race_request = .None

	// The lobby comes back: so do we.
	v.state = .Waiting
	game.set_lobby(s, v)
	game.update(s, DT)
	testing.expect(t, s.phase == .Ready && s.screen == .Lobby, "a rematch should go back to the lobby")

	// A second race starts straight from the lobby.
	v.state, v.race, v.seed = .Racing, 2, 78
	v.racers[0].alive, v.racers[1].alive = true, true
	game.set_lobby(s, v)
	game.update(s, DT)
	testing.expect(t, s.phase == .Playing && s.seed == 78 && s.race_no == 2, "the rematch should start")

	// Server trouble while finding a race goes back to the race menu.
	game.back_to_menu(s)
	game.set_lobby(s, {})
	tap(s, game.menu_button_rect(s, .Race))
	tap(s, game.menu_button_rect(s, .Quick))
	testing.expect(t, s.race_request == .Quick, "QUICK RACE should ask for one")
	game.race_failed(s, "no race with that code")
	testing.expect(t, s.screen == .Race_Menu && s.race_error_t > 0, "an error should show on the race menu")
}

// Plays a lane-following bot for `seconds` on a seed and returns its path.
bot_path :: proc(seed: u64, seconds: f32, frame_dt: proc(i: int) -> f64) -> []u8 {
	s := new_state(393.0 / 852.0, seed)
	defer free(s)
	s.next_shield = 1e9
	for i := 0; s.run_time < seconds && s.phase == .Playing; i += 1 {
		if y, ok := bot_target(s); ok do game.touch_move(s, 1, 0.8, y)
		game.update(s, frame_dt(i))
	}
	return slice.clone(game.recorded_path(s))
}

@(test)
ghost_replays_the_recorded_run :: proc(t: ^testing.T) {
	// Same frame times both ways, so any gap is the recording, not the bot.
	path := bot_path(9, 30, steady_60)
	defer delete(path)
	testing.expectf(t, len(path) > 400, "only %d samples in 30 s", len(path))

	s := new_state(393.0 / 852.0, 9)
	defer free(s)
	defer game.clear_ghosts(s)
	s.next_shield = 1e9
	game.set_ghost(s, 0, "Teal Comet", 1, f32(len(path)) * game.PATH_STEP, path)
	worst, total: f32
	frames := 0
	for s.run_time < 29 && s.phase == .Playing {
		if y, ok := bot_target(s); ok do game.touch_move(s, 1, 0.8, y)
		game.update(s, DT)
		gap := abs(game.ghost_y(&s.ghosts[0], s.run_distance) - game.ball_y(s))
		worst = max(worst, gap)
		total += gap
		frames += 1
	}
	mean := total / f32(frames)
	fmt.printfln("ghost vs replay: %.4f mean, %.4f worst gap, in screen heights", mean, worst)
	// The ghost sits on the ball, give or take one quantization step (0.004)
	// and the straight line between samples, which cuts corners a little
	// when the bot snaps to a new lane far faster than a thumb would.
	testing.expectf(t, mean < 0.004, "ghost is %.4f screen heights off the replay on average", mean)
	testing.expectf(t, worst < 0.03, "ghost drifted %.3f screen heights from the replay", worst)
}

@(test)
daily_race_flow :: proc(t: ^testing.T) {
	s := new(game.State)
	defer free(s)
	defer game.clear_ghosts(s)
	s.aspect = 393.0 / 852.0
	game.update(s, DT)

	daily := game.menu_button_rect(s, .Daily)
	game.touch_down(s, 1, (daily[0] + daily[2]) / 2, (daily[1] + daily[3]) / 2)
	game.touch_up(s, 1)
	testing.expect(t, s.net_request == .Start_Daily, "DAILY RACE should ask for today's race")
	testing.expect(t, s.daily_wait > 0 && s.phase == .Ready, "should wait on the start screen")
	s.net_request = .None // the app took it

	ghost := [?]u8{128, 128, 128}
	game.set_ghost(s, 0, "Amber Nova", 2, 0.05, ghost[:])
	game.begin_daily(s, 20_000, 42)
	testing.expect(t, s.phase == .Playing && s.mode == .Daily && s.seed == 42, "begin_daily should start the run")

	// Stand still until something hits.
	for _ in 0 ..< 60 * 60 {
		game.update(s, DT)
		if s.phase == .Dead do break
	}
	testing.expect(t, s.phase == .Dead, "standing still should die")
	testing.expect(t, s.ghosts[0].popped > 0, "the ghost that died at 0.05 should have popped")
	testing.expect(t, s.net_request == .Submit_Run && s.submit_state == .Sending, "a finished run should be sent")
	path := game.recorded_path(s)
	expected := int(s.run_distance / game.PATH_STEP) + 1
	testing.expectf(t, abs(len(path) - expected) <= 1, "path has %d samples, expected %d", len(path), expected)

	// No answer from the server: the start screen says OFFLINE.
	game.back_to_menu(s)
	testing.expect(t, s.ghost_count == 0 && s.mode == .Solo, "MENU should clear the race")
	game.request_daily(s)
	for _ in 0 ..< int(game.NET_TIMEOUT * 60) + 5 do game.update(s, DT)
	testing.expect(t, s.daily_wait == 0 && s.offline > 0, "a silent server should show OFFLINE")
}

@(test)
buttons_never_overlap :: proc(t: ^testing.T) {
	overlap :: proc(a, b: [4]f32) -> bool {
		return a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3]
	}
	for aspect in ([?]f32{393.0 / 852.0, 3.0 / 4.0, 852.0 / 393.0}) {
		s := new(game.State)
		defer free(s)
		s.aspect = aspect
		for b0 in game.Menu_Button {
			for b1 in game.Menu_Button {
				if b0 >= b1 || b0 == .None do continue
				// Buttons that never share a screen may overlap.
				same := [?]bit_set[game.Menu_Button]{
					{.Solo, .Daily, .Race},
					{.Quick, .Private, .Join_Code, .Race_Back},
					{.Vote, .Leave},
					{.Retry, .Back},
				}
				for set in same {
					if b0 in set && b1 in set {
						testing.expectf(t, !overlap(game.menu_button_rect(s, b0), game.menu_button_rect(s, b1)),
							"%v and %v overlap at aspect %.2f", b0, b1, aspect)
					}
				}
			}
		}
		back := game.menu_button_rect(s, .Race_Back)
		for k in 0 ..< game.KEY_COUNT {
			testing.expectf(t, !overlap(game.key_rect(s, k), back), "key %d overlaps BACK at aspect %.2f", k, aspect)
		}
	}
}
