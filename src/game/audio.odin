/*
Procedural audio: nothing is loaded from disk.

	tone   a soft sine that follows the ball: higher on screen, higher pitch.
	       It swells slightly at each peak and trough, with the glow.
	boom   one explosion sample, synthesized at startup (noise through a
	       closing low-pass filter, a falling sub-bass thump, and a crack).
	       Each explosion plays it at a random speed so chains don't sound
	       like one sample on repeat.

Mixing happens on the main thread: every frame, `audio_pump` tops the SDL
audio stream up to AUDIO_AHEAD seconds of sound. That keeps all state on one
thread (no locks) at the cost of a few frames of latency.

On iOS, SDL's default audio session category is "ambient": the ringer switch
silences the game and it mixes with music the player is already playing.
*/
package game

import "core:c"
import "core:math"
import "core:math/rand"
import sdl "vendor:sdl3"

AUDIO_RATE   :: 48000
AUDIO_AHEAD  :: 0.05  // seconds of sound kept queued
AUDIO_CHUNK  :: 256   // samples synthesized per step
MAX_VOICES   :: 12

TONE_LOW     :: 330.0 // Hz at the bottom of the screen
TONE_HIGH    :: 990.0 // Hz at the top
TONE_GAIN    :: 0.07
TONE_SWELL   :: 0.6   // extra loudness at a peak or trough
BOOM_SECONDS :: 1.4

Sfx_Kind :: enum {
	Boom,
}

Sfx :: struct {
	kind: Sfx_Kind,
	gain: f32,
	rate: f32, // playback speed; below 1 is deeper and longer
}

Voice :: struct {
	pos:    f32, // read position in the sample, fractional
	rate:   f32,
	gain:   f32,
	active: bool,
}

Audio :: struct {
	stream: ^sdl.AudioStream,
	boom:   []f32,
	voices: [MAX_VOICES]Voice,

	tone_phase: f32,
	tone_freq:  f32,
	tone_gain:  f32,
	master:     f32, // fades toward 0 when muted, so muting doesn't click
	buf:        [AUDIO_CHUNK]f32,
}

// Returns false if there's no audio device; the game runs silently then.
audio_init :: proc(a: ^Audio) -> bool {
	a.boom = make_boom()
	a.tone_freq = TONE_LOW
	spec := sdl.AudioSpec{format = .F32, channels = 1, freq = AUDIO_RATE}
	a.stream = sdl.OpenAudioDeviceStream(sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, nil, nil)
	if a.stream == nil do return false
	sdl.ResumeAudioStreamDevice(a.stream)
	return true
}

audio_quit :: proc(a: ^Audio) {
	if a.stream != nil do sdl.DestroyAudioStream(a.stream)
	delete(a.boom)
	a^ = {}
}

audio_pause :: proc(a: ^Audio, paused: bool) {
	if a.stream == nil do return
	if paused {
		sdl.PauseAudioStreamDevice(a.stream)
		sdl.ClearAudioStream(a.stream)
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

// Call once per frame, after update. Starts requested sounds and keeps the
// stream fed.
audio_pump :: proc(a: ^Audio, s: ^State) {
	for e in s.sfx[:s.sfx_count] do start_voice(a, e)
	s.sfx_count = 0
	if a.stream == nil do return

	// Targets for this frame; the synth glides toward them per sample.
	target_freq, target_gain := tone_targets(s)
	target_master: f32 = s.settings.muted ? 0 : 1

	ahead := c.int(AUDIO_AHEAD * AUDIO_RATE * size_of(f32))
	for sdl.GetAudioStreamQueued(a.stream) < ahead {
		synth(a, target_freq, target_gain, target_master)
		sdl.PutAudioStreamData(a.stream, &a.buf[0], c.int(size_of(a.buf)))
	}
}

// Pitch from the ball's height; loudness swells at each turn and goes
// quiet when the ball is gone.
tone_targets :: proc(s: ^State) -> (freq, gain: f32) {
	y := ball_y(s)
	freq = f32(TONE_LOW) * math.pow(f32(TONE_HIGH / TONE_LOW), clamp(1 - y, 0, 1))
	gain = s.phase == .Dead ? 0 : TONE_GAIN * (1 + TONE_SWELL * turn_glow(s))
	return
}

start_voice :: proc(a: ^Audio, e: Sfx) {
	// A free voice, or else steal the quietest.
	slot, quietest := -1, f32(1e9)
	for v, i in a.voices {
		if !v.active { slot = i; break }
		if v.gain < quietest { quietest = v.gain; slot = i }
	}
	a.voices[slot] = {rate = e.rate, gain = e.gain, active = true}
}

synth :: proc(a: ^Audio, target_freq, target_gain, target_master: f32) {
	glide := f32(1 - math.exp(-1.0 / (0.01 * AUDIO_RATE))) // ~10 ms smoothing
	for &out in a.buf {
		a.tone_freq += (target_freq - a.tone_freq) * glide
		a.tone_gain += (target_gain - a.tone_gain) * glide
		a.master += (target_master - a.master) * glide

		a.tone_phase += math.TAU * a.tone_freq / AUDIO_RATE
		if a.tone_phase > math.TAU do a.tone_phase -= math.TAU
		// A touch of second harmonic so it isn't a test tone.
		v := (math.sin(a.tone_phase) + 0.18 * math.sin(2 * a.tone_phase)) * a.tone_gain

		for &voice in a.voices {
			if !voice.active do continue
			i := int(voice.pos)
			if i + 1 >= len(a.boom) {
				voice.active = false
				continue
			}
			f := voice.pos - f32(i)
			v += (a.boom[i] * (1 - f) + a.boom[i + 1] * f) * voice.gain
			voice.pos += voice.rate
		}

		out = math.tanh(v) * a.master // soft limit when chains stack up
	}
}
