/*
Procedural audio: nothing is loaded from disk.

	tone   follows the ball: higher on screen, higher pitch. A band-limited
	       square wave by default (see Tone_Wave for the others), softened
	       by a gentle low-pass. It swells slightly at each peak and trough.
	drums  a taiko-feel rhythm track during a run (drums.odin).
	boom   one explosion sample, synthesized at startup (noise through a
	       closing low-pass filter, a falling sub-bass thump, and a crack).
	       Each explosion plays it at a random speed so chains don't sound
	       like one sample on repeat.

Mixing happens on the main thread: every frame, `audio_pump` tops the SDL
audio stream up to AUDIO_AHEAD seconds of sound. That keeps all state on one
thread (no locks). To keep explosions in sync with the picture, a new sound
throws away the queued-but-unplayed audio and re-synthesizes it with the
explosion starting right away, and the app asks SDL for small device buffers
(AUDIO_DEVICE_FRAMES).

On iOS, SDL's default audio session category is "ambient": the ringer switch
silences the game and it mixes with music the player is already playing.
*/
package game

import "core:c"
import "core:math"
import "core:math/rand"
import sdl "vendor:sdl3"

AUDIO_RATE   :: 48000
AUDIO_AHEAD  :: 0.03  // seconds of sound kept queued
AUDIO_DEVICE_FRAMES :: "256" // per device buffer (~5 ms); SDL's default 1024 added ~60 ms of lag
// audio_sync: how much later a sound is heard than a frame drawn at the same
// moment is seen. The tone is synthesized this far ahead, and explosions wait
// this long after their sound starts before they appear.
//
// It depends on where the sound goes: about 0.15 s on Mark's Bluetooth
// headphones (tuned by ear, 2026-12-05), much less on the phone's speaker.
// On iOS the app measures it from the audio route (set_audio_latency) and
// adds AUDIO_SYNC_TRIM; elsewhere it stays at AUDIO_SYNC_DEFAULT.
AUDIO_SYNC_DEFAULT :: 0.03
// Added to the measured latency. Raise it if sound still trails the picture;
// lower it (it can go negative) if sound leads.
AUDIO_SYNC_TRIM :: 0.0
AUDIO_SYNC_MAX  :: 0.4 // ignore nonsense readings

audio_sync: f32 = AUDIO_SYNC_DEFAULT

// The platform layer calls this with the output route's latency in seconds
// (speaker, wired, or Bluetooth). Returns the new sync value.
set_audio_latency :: proc(seconds: f64) -> f32 {
	audio_sync = clamp(f32(seconds) + AUDIO_SYNC_TRIM, 0, AUDIO_SYNC_MAX)
	return audio_sync
}
AUDIO_CHUNK  :: 256   // samples synthesized per step
MAX_VOICES   :: 12

TONE_LOW     :: 330.0 // Hz at the bottom of the screen
TONE_HIGH    :: 990.0 // Hz at the top
TONE_WAVE    :: Tone_Wave.Square
// Quiet: a backing hum under the drums; square waves are loud for their
// size. 0.010 until 2026-12; Mark wanted it at roughly 30-40% of that.
// Previews can try other levels with -define:TONE_GAIN=0.006.
TONE_GAIN    :: #config(TONE_GAIN, 0.004)
TONE_SWELL   :: 0.35  // extra loudness at a peak or trough
TONE_LOWPASS :: 3500.0 // Hz; takes the fizz off the edges
// On the start screen and the race pages the tone plays at least
// MENU_TONE_CYCLES full swings of the ball, starting on the center line and
// ending on a peak (the top of a swing, the highest note), then stays quiet
// until a run starts.
//
// It waits until sound is really coming out: right after launch the audio
// device takes a moment to start, and Bluetooth headphones swallow the first
// part of a sound after a silence. So it starts once the device has been
// draining audio for MENU_TONE_WARMUP, and no sooner than MENU_TONE_DELAY
// into the menu, at the ball's next crossing of the center line.
MENU_TONE_CYCLES :: 3
MENU_TONE_DELAY  :: 0.5  // seconds into the menu
MENU_TONE_WARMUP :: 0.25 // seconds of the device playing before the tone may start
MENU_TONE_FADE   :: 0.06 // fade in and out, so the edges don't click

Tone_Wave :: enum {
	Square,   // hollow, retro, Game Boy
	Pulse,    // 25% duty: thinner and nasal, NES lead
	Triangle, // soft and round, NES bass; between sine and square
	Saw,      // bright and buzzy, synth lead
	Sine,     // pure; the first version (plus a little 2nd harmonic)
}
BOOM_SECONDS :: 1.4

Sfx_Kind :: enum {
	Boom,
	Chime,        // +5: two quick rising square blips
	Shield_Up,    // a rising triangle sweep
	Shield_Break, // a bright crack and a falling sweep
}

Sfx :: struct {
	kind: Sfx_Kind,
	gain: f32,
	rate: f32, // playback speed; below 1 is deeper and longer
}

Voice :: struct {
	kind:   Sfx_Kind,
	pos:    f32, // read position in the sample, fractional
	rate:   f32,
	gain:   f32,
	active: bool,
}

Audio :: struct {
	stream: ^sdl.AudioStream,
	samples: [Sfx_Kind][]f32,
	voices: [MAX_VOICES]Voice,

	wave:       Tone_Wave,
	tone_phase: f32, // 0..1
	tone_lp:    f32, // low-pass filter state
	tone_freq:  f32,
	tone_gain:  f32,
	master:     f32, // fades toward 0 when muted, so muting doesn't click
	menu_start:   f64, // game time the menu tone starts; < 0 = not yet (see MENU_TONE_CYCLES)
	flowing:      f64, // seconds the device has been taking audio
	last_queued:  c.int, // bytes queued after the last top-up
	drums:      Drums,
	buf:        [AUDIO_CHUNK]f32,
}

// Returns false if there's no audio device; the game runs silently then.
audio_init :: proc(a: ^Audio) -> bool {
	audio_make_sounds(a)
	spec := sdl.AudioSpec{format = .F32, channels = 1, freq = AUDIO_RATE}
	a.stream = sdl.OpenAudioDeviceStream(sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, nil, nil)
	if a.stream == nil do return false
	sdl.ResumeAudioStreamDevice(a.stream)
	return true
}

// Synthesizes every sample, with no device (tools/audio_preview uses this).
audio_make_sounds :: proc(a: ^Audio) {
	a.samples[.Boom] = make_boom()
	a.samples[.Chime] = make_chime()
	a.samples[.Shield_Up] = make_sweep(440, 1320, 0.22, .Triangle, 0.5)
	a.samples[.Shield_Break] = make_shield_break()
	drums_init(&a.drums)
	a.tone_freq = TONE_LOW
	a.wave = TONE_WAVE
	a.menu_start = -1
}

audio_quit :: proc(a: ^Audio) {
	if a.stream != nil do sdl.DestroyAudioStream(a.stream)
	for buf in a.samples do delete(buf)
	drums_quit(&a.drums)
	a^ = {}
}

audio_pause :: proc(a: ^Audio, paused: bool) {
	if a.stream == nil do return
	if paused {
		sdl.PauseAudioStreamDevice(a.stream)
		clear_queued(a)
	} else {
		sdl.ResumeAudioStreamDevice(a.stream)
	}
}

make_boom :: proc() -> []f32 {
	n := int(BOOM_SECONDS * AUDIO_RATE)
	out := make([]f32, n)
	lp, phase, peak: f32
	for i in 0 ..< n {
		t := f32(i) / AUDIO_RATE
		noise := rand.float32_range(-1, 1)

		// Rumble: noise through a one-pole low-pass that closes over time.
		k := 0.015 + 0.45 * math.exp(-t * 9)
		lp += (noise - lp) * k
		rumble := lp * 2.2 * math.exp(-t * 3.0)

		// Thump: a sine that drops from ~110 Hz to ~40 Hz.
		freq := 40 + 70 * math.exp(-t * 14)
		phase += math.TAU * freq / AUDIO_RATE
		thump := math.sin(phase) * math.exp(-t * 6)

		// Crack: a short burst of raw noise at the very start.
		crack := noise * 0.6 * math.exp(-t * 70)

		attack := min(t / 0.002, 1)
		v := math.tanh((rumble + thump + crack) * 1.3) * attack
		out[i] = v
		peak = max(peak, abs(v))
	}
	if peak > 0 do for &v in out do v *= 0.9 / peak
	return out
}

// Two short square blips, a fifth apart: a classic pickup.
make_chime :: proc() -> []f32 {
	BLIP :: 0.07
	n := int(2 * BLIP * AUDIO_RATE)
	out := make([]f32, n)
	phase: f32
	for i in 0 ..< n {
		t := f32(i) / AUDIO_RATE
		freq: f32 = t < BLIP ? 988 : 1480
		local := t < BLIP ? t : t - BLIP
		dt := freq / AUDIO_RATE
		phase += dt
		if phase >= 1 do phase -= 1
		env := math.exp(-local * 18) * min(local / 0.002, 1)
		out[i] = oscillator(.Square, phase, dt) * env * 0.5
	}
	return out
}

// A pitch sweep from f0 to f1 Hz over `seconds`.
make_sweep :: proc(f0, f1, seconds: f32, wave: Tone_Wave, gain: f32) -> []f32 {
	n := int(seconds * AUDIO_RATE)
	out := make([]f32, n)
	phase: f32
	for i in 0 ..< n {
		u := f32(i) / f32(n)
		freq := f0 * math.pow(f1 / f0, u)
		dt := freq / AUDIO_RATE
		phase += dt
		if phase >= 1 do phase -= 1
		env := min(u / 0.02, 1) * (1 - u)
		out[i] = oscillator(wave, phase, dt) * env * gain
	}
	return out
}

// Glass-like: a burst of bright noise over a falling square sweep.
make_shield_break :: proc() -> []f32 {
	out := make_sweep(1760, 220, 0.35, .Square, 0.35)
	prev: f32
	for &v, i in out {
		t := f32(i) / AUDIO_RATE
		noise := rand.float32_range(-1, 1)
		hp := noise - prev // crude high-pass: keep the sparkle, lose the rumble
		prev = noise
		v += hp * 0.35 * math.exp(-t * 25)
	}
	return out
}

// Throw away queued, unplayed audio. The drum clock steps back to match, so
// the groove carries on without a skip.
clear_queued :: proc(a: ^Audio) {
	queued := sdl.GetAudioStreamQueued(a.stream)
	sdl.ClearAudioStream(a.stream)
	if queued > 0 do drums_rewind(&a.drums, i64(queued) / size_of(f32))
}

// Call once per frame, after update. Starts requested sounds and keeps the
// stream fed.
audio_pump :: proc(a: ^Audio, s: ^State) {
	started := s.sfx_count > 0
	for e in s.sfx[:s.sfx_count] do start_voice(a, e)
	s.sfx_count = 0
	if a.stream == nil do return

	// Is the device really playing? Then it has drained some of what we
	// queued last frame.
	if sdl.GetAudioStreamQueued(a.stream) < a.last_queued {
		a.flowing += f64(AUDIO_AHEAD) // roughly; only compared to MENU_TONE_WARMUP
	}

	// Drop audio that's queued but not yet playing, so the new sound starts
	// now instead of after it. The tone loses a few ms, which the boom hides.
	if started do clear_queued(a)
	drums_update(&a.drums, drum_source(s))

	menu := s.phase == .Ready
	if !menu {
		a.menu_start = -1
	} else if a.menu_start < 0 && a.flowing >= MENU_TONE_WARMUP {
		// The next center-line crossing (every half period) after the delay,
		// as it will be heard.
		first := max(s.time + f64(audio_sync), MENU_TONE_DELAY)
		half := 0.5 / f64(FREQUENCY_HZ)
		a.menu_start = math.ceil(first / half) * half
	}
	src := Tone_Source{
		time       = s.time,
		center     = s.center,
		target     = s.center_target,
		alive      = s.phase != .Dead,
		menu       = menu,
		menu_start = a.menu_start,
	}
	master: f32 = s.settings.muted ? 0 : 1
	bytes_per_second := f64(AUDIO_RATE * size_of(f32))
	ahead := c.int(AUDIO_AHEAD * bytes_per_second)
	for {
		queued := sdl.GetAudioStreamQueued(a.stream)
		if queued >= ahead do break
		// This chunk will be heard after what's queued ahead of it plays,
		// so synthesize the ball as it will be then.
		t0 := s.time + f64(queued) / bytes_per_second + f64(audio_sync)
		synth(a, src, t0, master)
		sdl.PutAudioStreamData(a.stream, &a.buf[0], c.int(size_of(a.buf)))
	}
	a.last_queued = sdl.GetAudioStreamQueued(a.stream)
}

// A snapshot of what the tone needs, so the synth can work out where the
// ball will be a few milliseconds from now.
Tone_Source :: struct {
	time:   f64, // game time of the snapshot
	center: f32,
	target: f32, // where the center line is heading
	alive:  bool,
	menu:   bool, // not in a run yet: only MENU_TONE_CYCLES swings are heard
	menu_start: f64, // when those start; < 0 = not yet
}

// Pitch and loudness at game time t. Pitch follows the ball's height;
// loudness swells at each peak and trough and goes quiet once the ball is gone
// (or, on the menus, after MENU_TONE_CYCLES swings).
tone_at :: proc(src: Tone_Source, t: f64) -> (freq, gain: f32) {
	ahead := f32(max(t - src.time, 0))
	center := src.target + (src.center - src.target) * math.exp(-CENTER_LERP * ahead)
	w := math.sin(f32(t) * FREQUENCY_HZ * math.TAU)
	y := center + AMPLITUDE * w
	freq = f32(TONE_LOW) * math.pow(f32(TONE_HIGH / TONE_LOW), clamp(1 - y, 0, 1))
	gain = src.alive ? TONE_GAIN * (1 + TONE_SWELL * math.pow(abs(w), GLOW_SHARPNESS)) : 0
	if src.menu {
		if src.menu_start < 0 do return freq, 0
		end := menu_tone_end(src.menu_start)
		gain *= clamp(f32(min(t - src.menu_start, end - t)) / MENU_TONE_FADE, 0, 1)
	}
	return
}

// When the menu tone stops: the first peak (top of the swing, highest note)
// after MENU_TONE_CYCLES full swings. The ball is highest on screen where the
// wave is -1 (y grows downward), a quarter period before a cycle ends.
menu_tone_end :: proc(start: f64) -> f64 {
	f := f64(FREQUENCY_HZ)
	k := math.ceil((start + MENU_TONE_CYCLES / f) * f - 0.75)
	return (k + 0.75) / f
}

start_voice :: proc(a: ^Audio, e: Sfx) {
	// A free voice, or else steal the quietest.
	slot, quietest := -1, f32(1e9)
	for v, i in a.voices {
		if !v.active { slot = i; break }
		if v.gain < quietest { quietest = v.gain; slot = i }
	}
	a.voices[slot] = {kind = e.kind, rate = e.rate, gain = e.gain, active = true}
}

// Fills a.buf; sample i is heard at game time t0 + i / AUDIO_RATE.
synth :: proc(a: ^Audio, src: Tone_Source, t0: f64, target_master: f32) {
	// Pitch is computed exactly per sample (no smoothing, so no lag). Only
	// loudness changes are smoothed, over ~3 ms, to avoid clicks.
	glide := f32(1 - math.exp(-1.0 / (0.003 * AUDIO_RATE)))
	lp_k := f32(1 - math.exp(-math.TAU * TONE_LOWPASS / AUDIO_RATE))
	for &out, n in a.buf {
		target_freq, target_gain := tone_at(src, t0 + f64(n) / AUDIO_RATE)
		a.tone_freq = target_freq
		a.tone_gain += (target_gain - a.tone_gain) * glide
		a.master += (target_master - a.master) * glide

		dt := a.tone_freq / AUDIO_RATE
		a.tone_phase += dt
		if a.tone_phase >= 1 do a.tone_phase -= 1
		raw := oscillator(a.wave, a.tone_phase, dt)
		a.tone_lp += (raw - a.tone_lp) * lp_k
		v := a.tone_lp * a.tone_gain

		// Drums dip while the tone swells, so the swell reads clearly.
		swell := (a.tone_gain / TONE_GAIN - 1) / TONE_SWELL
		v += drums_sample(&a.drums, swell)

		for &voice in a.voices {
			if !voice.active do continue
			buf := a.samples[voice.kind]
			i := int(voice.pos)
			if i + 1 >= len(buf) {
				voice.active = false
				continue
			}
			f := voice.pos - f32(i)
			v += (buf[i] * (1 - f) + buf[i + 1] * f) * voice.gain
			voice.pos += voice.rate
		}

		out = math.tanh(v) * a.master // soft limit when chains stack up
	}
}

// One sample of the tone at phase t (0..1). dt is the phase step per sample;
// polyBLEP rounds off the jumps in square, pulse, and saw so high notes don't
// alias into harsh extra tones.
oscillator :: proc(wave: Tone_Wave, t, dt: f32) -> f32 {
	switch wave {
	case .Square:
		v: f32 = t < 0.5 ? 1 : -1
		return v + poly_blep(t, dt) - poly_blep(math.mod(t + 0.5, 1), dt)
	case .Pulse:
		DUTY :: 0.25
		v: f32 = t < DUTY ? 1 : -1
		return (v + poly_blep(t, dt) - poly_blep(math.mod(t + 1 - DUTY, 1), dt)) * 0.8
	case .Triangle:
		return (4 * abs(t - 0.5) - 1) * 1.3
	case .Saw:
		return (2 * t - 1 - poly_blep(t, dt)) * 1.2
	case .Sine:
		p := t * math.TAU
		return (math.sin(p) + 0.18 * math.sin(2 * p)) * 1.6
	}
	return 0
}

poly_blep :: proc(t, dt: f32) -> f32 {
	if t < dt {
		x := t / dt
		return x + x - x * x - 1
	}
	if t > 1 - dt {
		x := (t - 1) / dt
		return x * x + x + x + 1
	}
	return 0
}
