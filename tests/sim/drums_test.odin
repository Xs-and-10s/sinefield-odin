/*
The drum track: rewinding after the mixer drops queued audio must replay the
same samples, the drums stay silent outside a run, they leave the global
random generator alone, and they keep out of the tone's 330-990 Hz band.
*/
package sim_test

import "core:math"
import "core:math/rand"
import "core:testing"

import game "../../src/game"

new_drums :: proc() -> ^game.Drums {
	d := new(game.Drums)
	game.drums_init(d)
	return d
}

free_drums :: proc(d: ^game.Drums) {
	game.drums_quit(d)
	free(d)
}

// Top speed, so every layer plays: sections, fills, tremolo, ambient.
busy :: game.Drum_Source{playing = true, density = 1, speed = 1}

@(test)
drums_rewind_replays_exactly :: proc(t: ^testing.T) {
	d := new_drums()
	defer free_drums(d)
	game.drums_update(d, busy)
	N :: 2048
	for _ in 0 ..< 17 * game.AUDIO_RATE do game.drums_sample(d, 0) // into the break and big fill
	first: [N]f32
	for &v in first do v = game.drums_sample(d, 0)
	game.drums_rewind(d, N)
	for v, i in first {
		again := game.drums_sample(d, 0)
		if again != v {
			testing.expectf(t, false, "sample %d differs after rewind: %v vs %v", i, again, v)
			return
		}
	}
}

@(test)
drums_silent_outside_a_run :: proc(t: ^testing.T) {
	d := new_drums()
	defer free_drums(d)
	for _ in 0 ..< game.AUDIO_RATE {
		if game.drums_sample(d, 0) != 0 {
			testing.expect(t, false, "drums played before a run")
			return
		}
	}
	game.drums_update(d, busy)
	for _ in 0 ..< game.AUDIO_RATE do game.drums_sample(d, 0)
	game.drums_update(d, {}) // the ball exploded
	for _ in 0 ..< int(game.DRUM_FADE_OUT * game.AUDIO_RATE) + 1 do game.drums_sample(d, 0)
	for _ in 0 ..< game.AUDIO_RATE {
		if game.drums_sample(d, 0) != 0 {
			testing.expect(t, false, "drums still playing after the fade")
			return
		}
	}
}

@(test)
drums_leave_global_rand_alone :: proc(t: ^testing.T) {
	rand.reset(1234)
	want := rand.uint64()
	rand.reset(1234)
	d := new_drums()
	defer free_drums(d)
	game.drums_update(d, busy)
	for _ in 0 ..< 3 * game.AUDIO_RATE do game.drums_sample(d, 0)
	testing.expect(t, rand.uint64() == want, "the drums used the shared random generator")
}

// Energy at frequency f (Goertzel), per sample.
power_at :: proc(x: []f32, f: f32) -> f32 {
	k := 2 * math.cos(math.TAU * f / game.AUDIO_RATE)
	s1, s2: f32
	for v in x {
		s0 := v + k * s1 - s2
		s2, s1 = s1, s0
	}
	return (s1 * s1 + s2 * s2 - k * s1 * s2) / f32(len(x))
}

@(test)
drums_stay_out_of_the_tone_band :: proc(t: ^testing.T) {
	d := new_drums()
	defer free_drums(d)
	game.drums_update(d, busy)
	x := make([]f32, 24 * game.AUDIO_RATE) // a whole 8-bar section
	defer delete(x)
	for &v in x do v = game.drums_sample(d, 0)
	band, below: f32
	for f := f32(330); f <= 990; f += 20 do band = max(band, power_at(x, f))
	for f := f32(40); f <= 120; f += 10 do below = max(below, power_at(x, f))
	// At least 30 dB down from the thumps anywhere in the tone's range.
	testing.expectf(t, band < below * 0.001, "band %v vs low %v", band, below)
}

@(test)
drums_duck :: proc(t: ^testing.T) {
	a, b := new_drums(), new_drums()
	defer { free_drums(a); free_drums(b) }
	game.drums_update(a, busy)
	game.drums_update(b, busy)
	sa, sb: f32
	for _ in 0 ..< game.AUDIO_RATE {
		sa += abs(game.drums_sample(a, 0))
		sb += abs(game.drums_sample(b, 1))
	}
	testing.expect(t, sb < sa * (1 - game.DRUM_DUCK) * 1.01, "a full swell should duck by DRUM_DUCK")
}
