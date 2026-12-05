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
		game.touch_down(s, 1, (race[0] + race[2]) / 2, (race[1] + race[3]) / 2)
		game.touch_up(s, 1)
		testing.expect(t, s.phase == .Ready, "RACE must not start a game yet")
		testing.expect(t, s.race_nudge > 0, "RACE should say coming soon")

		game.touch_down(s, 2, 0.5, 0.2) // empty space: steers, doesn't start
		game.touch_up(s, 2)
		testing.expect(t, s.phase == .Ready, "a tap outside the buttons started the game")

		solo := game.menu_button_rect(s, .Solo)
		testing.expect(t, solo[3] < race[1], "SOLO should sit above RACE")
		game.touch_down(s, 3, (solo[0] + solo[2]) / 2, (solo[1] + solo[3]) / 2)
		testing.expect(t, s.phase == .Playing, "SOLO should start the game")
	}
}
