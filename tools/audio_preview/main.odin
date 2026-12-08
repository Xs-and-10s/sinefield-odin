/*
Renders a preview of the game's audio to WAV files, no window or device:

	odin run tools/audio_preview -- out_dir [seconds] [ramp_speedup]

A solo run: by default fast-forwarded, the difficulty ramp playing out at
1.5x (45 s of sound covers the first ~67 s of a run). For a real-time run,
pass e.g. `105 1`: the ramp tops out at 65 s, then 40 s at full speed. The
ball drifts up and down,
mines are passed at the rate the ramp spawns them, and the run ends in a
boom. A few near misses and a shield hit happen at fixed times
(NEAR_MISSES_AT, SHIELD_AT) so their drum reactions can be heard. Writes
drums+tone.wav, drums-only.wav, and tone-only.wav (16-bit mono, 48 kHz).

To try another tone level, add e.g. -define:TONE_GAIN=0.006 before the `--`.

	odin run tools/audio_preview -- out_dir intro

renders intro.wav instead: the start of a run, three times, the SOLO tap
landing at a different point in the ball's swing each time. Silent menu,
the chime, then the tone and drums coming in.
*/
package audio_preview

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:os"
import "core:strconv"

import game "../../src/game"

ramp_speedup: f64 = 1.5
run_seconds:  f64 = 45 // of sound
TAIL_SECONDS :: 2.5    // after the boom
NEAR_MISSES_AT :: [?]f64{14, 48, 72, 88} // seconds of sound
SHIELD_AT      :: 30.0

main :: proc() {
	dir := len(os.args) > 1 ? os.args[1] : "."
	if len(os.args) > 2 && os.args[2] == "intro" {
		write_wav(fmt.tprintf("%s/intro.wav", dir), render_intro())
		fmt.printfln("wrote %s/intro.wav", dir)
		return
	}
	if len(os.args) > 2 do run_seconds, _ = strconv.parse_f64(os.args[2])
	if len(os.args) > 3 do ramp_speedup, _ = strconv.parse_f64(os.args[3])
	both := render(true)
	drums := render(false)
	write_wav(fmt.tprintf("%s/drums+tone.wav", dir), both)
	write_wav(fmt.tprintf("%s/drums-only.wav", dir), drums)
	write_wav(fmt.tprintf("%s/tone-only.wav", dir), render_tone())
	fmt.printfln("wrote %.1f s to %s (TONE_GAIN %.4f)", run_seconds + TAIL_SECONDS, dir, game.TONE_GAIN)
}

render :: proc(with_tone: bool) -> []f32 {
	// The same random booms and drum hits in both renders, so the two files
	// differ only by the tone (subtract them to hear or measure it alone).
	rand.reset(1)
	a := new(game.Audio)
	game.audio_make_sounds(a)
	a.master = 1
	chunk_s := f64(game.AUDIO_CHUNK) / game.AUDIO_RATE
	chunks := int((run_seconds + TAIL_SECONDS) / chunk_s)
	out := make([]f32, chunks * game.AUDIO_CHUNK)

	score: f32
	last_block := -2
	fill_names := [game.FILL_COUNT]string{"call and response", "stop-time", "rolling build", "three against four", "heavy and sparse"}
	for c in 0 ..< chunks {
		if with_tone && a.drums.running && a.drums.block != last_block {
			last_block = a.drums.block
			fmt.printfln("%d:%04.1f  block %d: %d bars of rhythm, %.1f of silence, ends with %s",
				int(f64(c) * chunk_s) / 60, math.mod(f64(c) * chunk_s, 60),
				a.drums.block, a.drums.block_rhythm / 16, f32(a.drums.block_silence) / 16, fill_names[a.drums.fill])
		}
		t := f64(c) * chunk_s
		alive := t < run_seconds
		ramp_t := f32(t * ramp_speedup)
		diff := game.difficulty_at(ramp_t)
		if alive do score += f32(chunk_s * ramp_speedup) * diff.speed / diff.gap
		else if t - chunk_s < run_seconds {
			game.start_voice(a, {kind = .Boom, gain = 1, rate = 0.85})
		}
		near, shields := 0, 0
		for at in NEAR_MISSES_AT do if t >= at do near += 1
		if t >= SHIELD_AT do shields = 1
		if t >= SHIELD_AT && t - chunk_s < SHIELD_AT {
			game.start_voice(a, {kind = .Shield_Break, gain = 0.6, rate = 1})
		}
		game.drums_update(&a.drums, {
			near_misses   = near,
			shield_breaks = shields,
			playing = alive,
			density = diff.density,
			speed   = clamp((diff.speed - game.SPEED_START) / (game.SPEED_MAX - game.SPEED_START), 0, 1),
			score   = int(score),
		})
		center := 0.5 + 0.25 * math.sin(f32(t) * 0.7) * math.sin(f32(t) * 0.23 + 1)
		src := game.Tone_Source{time = t, center = center, target = center, alive = alive && with_tone}
		game.synth(a, src, t, 1)
		copy(out[c * game.AUDIO_CHUNK:], a.buf[:])
	}
	return out
}

// Three run starts, each with the tap at a different point in the swing.
render_intro :: proc() -> []f32 {
	TAKE_AFTER_TAP :: 7.0 // seconds of run after the tap
	GAP :: 0.8            // silence between takes
	out: [dynamic]f32
	period := 1 / f64(game.FREQUENCY_HZ)
	for phase in ([?]f64{0.1, 0.45, 0.8}) {
		rand.reset(1)
		a := new(game.Audio)
		game.audio_make_sounds(a)
		a.master = 1
		tap := 1.0 + phase * period // a second of silent menu first
		tone_in := game.tone_in_time(tap)
		fmt.printfln("take: tap at %.2f s, tone and drums in at %.2f s (%.0f ms after the tap)", tap, tone_in, (tone_in - tap) * 1000)
		chunk_s := f64(game.AUDIO_CHUNK) / game.AUDIO_RATE
		chunks := int((tap + TAKE_AFTER_TAP) / chunk_s)
		for c in 0 ..< chunks {
			t := f64(c) * chunk_s
			playing := t >= tap
			if playing && t - chunk_s < tap do game.start_voice(a, {kind = .Chime, gain = 0.45, rate = 1})
			run_t := f32(max(t - tap, 0))
			diff := game.difficulty_at(run_t)
			game.drums_update(&a.drums, {
				playing     = playing,
				density     = diff.density,
				speed       = clamp((diff.speed - game.SPEED_START) / (game.SPEED_MAX - game.SPEED_START), 0, 1),
				start_delay = max(tone_in - t, 0),
			})
			center := 0.5 + 0.25 * math.sin(f32(t) * 0.7) * math.sin(f32(t) * 0.23 + 1)
			src := game.Tone_Source{time = t, center = center, target = center, alive = true, menu = !playing, tone_in = tone_in}
			game.synth(a, src, t, 1)
			append(&out, ..a.buf[:])
		}
		for _ in 0 ..< int(GAP * game.AUDIO_RATE) do append(&out, 0)
		game.audio_quit(a)
	}
	return out[:]
}

// The tone by itself, exactly as the mixer makes it, for measuring how loud
// it is against the drums. (drums+tone minus drums-only isn't just the
// tone: the drums duck under its swells.)
render_tone :: proc() -> []f32 {
	a := new(game.Audio)
	a.wave = game.TONE_WAVE
	a.tone_freq = game.TONE_LOW
	chunk_s := f64(game.AUDIO_CHUNK) / game.AUDIO_RATE
	chunks := int((run_seconds + TAIL_SECONDS) / chunk_s)
	out := make([]f32, chunks * game.AUDIO_CHUNK)
	lp_k := f32(1 - math.exp(-math.TAU * game.TONE_LOWPASS / game.AUDIO_RATE))
	for i in 0 ..< len(out) {
		t := f64(i) / game.AUDIO_RATE
		center := 0.5 + 0.25 * math.sin(f32(t) * 0.7) * math.sin(f32(t) * 0.23 + 1)
		src := game.Tone_Source{time = t, center = center, target = center, alive = t < run_seconds}
		freq, gain := game.tone_at(src, t)
		dt := freq / game.AUDIO_RATE
		a.tone_phase += dt
		if a.tone_phase >= 1 do a.tone_phase -= 1
		a.tone_lp += (game.oscillator(a.wave, a.tone_phase, dt) - a.tone_lp) * lp_k
		out[i] = a.tone_lp * gain
	}
	return out
}

write_wav :: proc(path: string, samples: []f32) {
	data := make([]byte, 44 + 2 * len(samples))
	put32 :: proc(b: []byte, at: int, v: u32) { b[at], b[at+1], b[at+2], b[at+3] = u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24) }
	put16 :: proc(b: []byte, at: int, v: u16) { b[at], b[at+1] = u8(v), u8(v >> 8) }
	copy(data[0:], "RIFF")
	put32(data, 4, u32(36 + 2 * len(samples)))
	copy(data[8:], "WAVEfmt ")
	put32(data, 16, 16)
	put16(data, 20, 1) // PCM
	put16(data, 22, 1) // mono
	put32(data, 24, game.AUDIO_RATE)
	put32(data, 28, game.AUDIO_RATE * 2)
	put16(data, 32, 2)
	put16(data, 34, 16)
	copy(data[36:], "data")
	put32(data, 40, u32(2 * len(samples)))
	for v, i in samples {
		put16(data, 44 + 2 * i, u16(i16(clamp(v, -1, 1) * 32767)))
	}
	if err := os.write_entire_file(path, data); err != nil {
		fmt.eprintfln("can't write %s: %v", path, err)
		os.exit(1)
	}
}
