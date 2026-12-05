/*
Headless checks of the minefield, no window needed (SDL still has to be
installed to link). Run with:

	odin test tests/sim

A bot plays perfectly by following the spawner's guaranteed lane, the way a
player could by reading the field. If it ever dies, the "there's always a
path" promise is broken. Another checks that not moving gets you killed fast. A third kills the bot on purpose at different
points in the ramp and counts chain reactions.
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
