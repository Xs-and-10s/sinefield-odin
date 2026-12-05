/*
The drum track: procedural, rhythm-only, taiko in feel. It plays during a
solo run and stays out of the Sineball tone's way.

Voices (synthesized once at startup, like the boom):

	don       the drum's center: a deep, pitched-down thump
	don_soft  a softer, lower don for the heartbeat
	odaiko    the big drum: very low and long, marks the top of a phrase
	ka        a hit on the rim: a short, bright click
	stick     two wooden sticks struck together: hollow and dry

Staying clear of the tone. The tone lives between TONE_LOW and TONE_HIGH
(330-990 Hz). The drums are either very low (thumps under ~200 Hz) or bright
and short (clicks above ~1.1 kHz), and every voice goes through a wide notch
centered on that band (DRUM_NOTCH_*). The drums also dip for a moment while
the tone swells at each peak and trough (DRUM_DUCK).

Layers. Intensity follows the difficulty ramp, one layer at a time:

	start          a heartbeat (lub-dub, twice a bar)
	density ramp   rim clicks, then stick patterns as mines crowd in
	speed ramp     full dons, then fills every 4 bars, then double time
	               with fills every 2 bars as the speed nears its cap

The tempo creeps from DRUM_TEMPO_START to DRUM_TEMPO_END with the scroll
speed. Each mine passed accents the next rim or stick hit (on the grid, so it
never sounds late; it's a lift in the groove, not feedback). Explosions are
NOT quantized to the beat: that would add up to a 16th of lag.

Timing. The drums keep their own clock in samples synthesized. When the mixer
throws away queued audio to start a new sound right away, the clock rewinds
by the same amount and the hits in that stretch are rendered again exactly as
before, so the groove never skips. Hits are played statelessly from the
pre-rendered samples, so re-rendering is exact.

Determinism: nothing here touches core:math/rand. Humanizing uses its own
hash of the step number, so the minefield's seeded spawns are untouched.
*/
package game

import "core:math"

DRUMS_ENABLED :: true // false: no drum track at all

DRUM_GAIN        :: 0.12  // overall drum level (the tone is TONE_GAIN = 0.015, a square wave)
DRUM_TEMPO_START :: 92.0  // BPM at the start of a run
DRUM_TEMPO_END   :: 104.0 // BPM at full scroll speed
DRUM_DUCK        :: 0.55  // how far the drums dip at the peak of a tone swell (0..1)
DRUM_NOTCH_HZ    :: 572.0 // center of the cut: the middle (geometric) of 330-990 Hz
DRUM_NOTCH_DB    :: -18.0
DRUM_NOTCH_Q     :: 0.7   // wide: about two octaves
DRUM_ACCENT      :: 0.45  // extra loudness on the hit after a mine is passed
DRUM_FADE_OUT    :: 0.8   // seconds to fade out after the ball explodes
DRUM_MIN_GAIN    :: 0.03  // skip hits quieter than this

Drum_Kind :: enum {
	Don,
	Don_Soft,
	Odaiko,
	Ka,
	Stick,
}

Drum_Hit :: struct {
	kind:   Drum_Kind,
	start:  i64, // sample on the drum clock where it begins
	gain:   f32,
	active: bool,
}

MAX_DRUM_HITS :: 48
// Hits are kept a little after they finish, in case a rewind needs them again.
DRUM_KEEP_SAMPLES :: AUDIO_RATE / 4

// What the drums need from the game each frame.
Drum_Source :: struct {
	playing: bool,
	density: f32, // 0..1 through the density ramp
	speed:   f32, // 0..1 through the speed ramp
	score:   int,
}

Drums :: struct {
	samples:   [Drum_Kind][]f32,
	hits:      [MAX_DRUM_HITS]Drum_Hit,
	clock:     i64, // samples synthesized so far
	next_step: f64, // drum-clock sample of the next 16th note
	step:      int, // 16ths since the run started
	src:       Drum_Source,
	running:   bool, // scheduling new hits
	level:     f32,  // 1 while running; fades to 0 after death
	accent:    f32,  // pending lift for the next rim or stick hit
	accent_age: int, // steps it has waited
	last_score: int,
}

drums_init :: proc(d: ^Drums) {
	for kind in Drum_Kind do d.samples[kind] = make_drum(kind)
}

drums_quit :: proc(d: ^Drums) {
	for buf in d.samples do delete(buf)
}

drum_source :: proc(s: ^State) -> Drum_Source {
	return {
		playing = DRUMS_ENABLED && s.phase == .Playing,
		density = s.density,
		speed   = clamp((s.speed - SPEED_START) / (SPEED_MAX - SPEED_START), 0, 1),
		score   = s.score,
	}
}

// Once a frame, before synthesis.
drums_update :: proc(d: ^Drums, src: Drum_Source) {
	if src.playing && !d.running {
		// A run starts: bar one, beat one, right now.
		d.running = true
		d.level = 1
		d.step = 0
		d.next_step = f64(d.clock)
		d.accent = 0
		d.last_score = src.score
	}
	if !src.playing do d.running = false
	if src.playing && src.score > d.last_score {
		d.accent = 1
		d.accent_age = 0
	}
	d.last_score = src.score
	d.src = src
}

// The mixer dropped `samples` of queued, unplayed audio: they'll be
// synthesized again.
drums_rewind :: proc(d: ^Drums, samples: i64) {
	d.clock = max(d.clock - samples, 0)
}

// One output sample. `duck` is 0..1, how hard the tone is swelling.
drums_sample :: proc(d: ^Drums, duck: f32) -> f32 {
	for d.running && f64(d.clock) >= d.next_step {
		schedule_step(d, i64(d.next_step))
		d.next_step += drum_step_samples(d.src.speed)
		d.step += 1
	}
	if !d.running {
		d.level = max(d.level - 1.0 / (DRUM_FADE_OUT * AUDIO_RATE), 0)
	}

	v: f32
	for &h in d.hits {
		if !h.active do continue
		buf := d.samples[h.kind]
		i := d.clock - h.start
		if i < 0 do continue
		if i >= i64(len(buf)) {
			if i >= i64(len(buf)) + DRUM_KEEP_SAMPLES do h.active = false
			continue
		}
		v += buf[i] * h.gain
	}
	d.clock += 1
	return v * DRUM_GAIN * d.level * (1 - DRUM_DUCK * clamp(duck, 0, 1))
}

drum_step_samples :: proc(speed: f32) -> f64 {
	bpm := math.lerp(f64(DRUM_TEMPO_START), f64(DRUM_TEMPO_END), f64(speed))
	return AUDIO_RATE * 60 / (bpm * 4)
}

// 0 below lo, 1 above hi, smooth between.
ramp :: proc(x, lo, hi: f32) -> f32 {
	return smoothstep((x - lo) / (hi - lo))
}

// A repeatable 0..1 value for a step and a salt (splitmix64, nothing shared).
drum_hash :: proc(step: int, salt: u64) -> f32 {
	z := u64(step) * 0x9E3779B97F4A7C15 + salt * 0xD1B54A32D192ED03
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	z ~= z >> 31
	return f32(z >> 40) / f32(1 << 24)
}

drum_hit :: proc(d: ^Drums, kind: Drum_Kind, start: i64, gain: f32) {
	if gain < DRUM_MIN_GAIN do return
	g := gain * (0.88 + 0.24 * drum_hash(d.step, u64(kind) + 1)) // a human hand
	if (kind == .Ka || kind == .Stick) && d.accent > 0 {
		g += DRUM_ACCENT * d.accent
		d.accent = 0
	}
	// A free slot, or else replace the oldest.
	slot, oldest := 0, i64(max(i64))
	for h, i in d.hits {
		if !h.active { slot = i; break }
		if h.start < oldest { oldest = h.start; slot = i }
	}
	d.hits[slot] = {kind = kind, start = start, gain = g, active = true}
}

// The patterns: 16 steps to a bar, 4 bars to a phrase.
schedule_step :: proc(d: ^Drums, at: i64) {
	i := d.step % 16
	bar := d.step / 16
	phrase_bar := bar % 4
	dens, spd := d.src.density, d.src.speed

	heart  := 1 - 0.5 * ramp(spd, 0.1, 0.5) // recedes as the full dons arrive
	rims   := ramp(dens, 0.12, 0.45)
	sticks := ramp(dens, 0.45, 0.85)
	dons   := ramp(spd, 0.0, 0.3)
	fills  := ramp(spd, 0.25, 0.55)
	double := ramp(spd, 0.6, 0.9)

	// Fills replace the end of a phrase (and of every other bar once in
	// double time): don ka don-don, building.
	fill_bar := phrase_bar == 3 || (double > 0.5 && phrase_bar == 1)
	if fill_bar && fills > 0.05 && i >= 12 {
		switch i {
		case 12: drum_hit(d, .Don, at, 0.75 * fills)
		case 13: drum_hit(d, .Ka, at, 0.6 * fills)
		case 14: drum_hit(d, .Don, at, 0.85 * fills)
		case 15: drum_hit(d, .Don, at, 1.0 * fills)
		}
		// The quiet layers carry on underneath.
		if i % 2 == 0 do drum_hit(d, .Don_Soft, at, 0.4 * heart)
		return
	}

	// The big drum opens the run and, once things speed up, every phrase.
	if i == 0 && (d.step == 0 || phrase_bar == 0) {
		drum_hit(d, .Odaiko, at, d.step == 0 ? 0.8 : 0.9 * ramp(spd, 0.1, 0.4))
	}

	// Heartbeat: lub-dub, twice a bar.
	switch i {
	case 0, 8:  drum_hit(d, .Don_Soft, at, 0.9 * heart)
	case 2, 10: drum_hit(d, .Don_Soft, at, 0.6 * heart)
	}

	// Rim clicks on the backbeat, with a pickup into odd bars.
	switch i {
	case 4, 12: drum_hit(d, .Ka, at, 0.8 * rims)
	case 15:    if bar % 2 == 0 do drum_hit(d, .Ka, at, 0.35 * rims)
	}

	// Sticks: two syncopated patterns, alternating by bar.
	if bar % 2 == 0 {
		switch i {
		case 3:  drum_hit(d, .Stick, at, 0.85 * sticks)
		case 6:  drum_hit(d, .Stick, at, 0.6 * sticks)
		case 9:  drum_hit(d, .Stick, at, 0.7 * sticks)
		case 11: drum_hit(d, .Stick, at, 0.5 * sticks)
		case 14: drum_hit(d, .Stick, at, 0.8 * sticks)
		}
	} else {
		switch i {
		case 2:  drum_hit(d, .Stick, at, 0.7 * sticks)
		case 5:  drum_hit(d, .Stick, at, 0.85 * sticks)
		case 7:  drum_hit(d, .Stick, at, 0.5 * sticks)
		case 10: drum_hit(d, .Stick, at, 0.8 * sticks)
		case 13: drum_hit(d, .Stick, at, 0.6 * sticks)
		case 14: drum_hit(d, .Stick, at, 0.45 * sticks)
		}
	}

	// Full dons once the speed starts to climb.
	switch i {
	case 0:  drum_hit(d, .Don, at, 1.0 * dons)
	case 7:  drum_hit(d, .Don, at, 0.7 * dons)
	case 10: drum_hit(d, .Don, at, 0.85 * dons)
	}

	// Double time: dons fill in the 8ths and quiet sticks the gaps.
	switch i {
	case 4, 12: drum_hit(d, .Don, at, 0.6 * double)
	case 2, 14: drum_hit(d, .Don, at, 0.45 * double)
	}
	if i % 2 == 1 do drum_hit(d, .Stick, at, 0.3 * double)

	// A passed mine that found no rim or stick hit soon gets a soft one.
	if d.accent > 0 {
		d.accent_age += 1
		if d.accent_age >= 2 {
			d.accent = 0
			drum_hit(d, .Ka, at, DRUM_ACCENT * 0.6)
		}
	}
}

// --- Voices ---------------------------------------------------------------

// White noise from a hash: the drums never touch the shared generator.
drum_noise :: proc(i: int, salt: u64) -> f32 {
	return drum_hash(i, salt) * 2 - 1
}

// A sine whose pitch falls from f0 to f1 with rate k (1/s): the phase is the
// exact integral, so it's clean at any length.
falling_sine :: proc(t, f0, f1, k: f32) -> f32 {
	return math.sin(math.TAU * (f1 * t + (f0 - f1) * (1 - math.exp(-k * t)) / k))
}

make_drum :: proc(kind: Drum_Kind) -> []f32 {
	seconds: f32
	level: f32
	switch kind {
	case .Don:      seconds, level = 0.6, 1.0
	case .Don_Soft: seconds, level = 0.45, 0.85
	case .Odaiko:   seconds, level = 1.4, 1.1
	case .Ka:       seconds, level = 0.12, 0.65
	case .Stick:    seconds, level = 0.15, 0.7
	}
	n := int(seconds * AUDIO_RATE)
	out := make([]f32, n)
	lp, hp_prev: f32
	salt := u64(kind) * 7 + 3
	for &v, i in out {
		t := f32(i) / AUDIO_RATE
		noise := drum_noise(i, salt)
		hp := noise - hp_prev // crude high-pass: just the sparkle
		hp_prev = noise
		attack := min(t / 0.0015, 1)
		x: f32
		switch kind {
		case .Don:
			// Skin: a falling fundamental plus a faster-dying upper mode,
			// a puff of low noise, and the stick's tiny click.
			lp += (noise - lp) * 0.03
			x = falling_sine(t, 165, 58, 28) * math.exp(-t * 6.5)
			x += 0.3 * falling_sine(t, 250, 92, 34) * math.exp(-t * 16)
			x += lp * 2.5 * math.exp(-t * 35)
			x += hp * 0.12 * math.exp(-t * 400)
			x = math.tanh(x * 1.6) // a little grit, so phone speakers hear more than the sub
		case .Don_Soft:
			lp += (noise - lp) * 0.02
			x = falling_sine(t, 110, 47, 24) * math.exp(-t * 8.5)
			x += lp * 1.5 * math.exp(-t * 30)
			x = math.tanh(x * 1.3)
		case .Odaiko:
			lp += (noise - lp) * 0.012
			x = falling_sine(t, 96, 36, 11) * math.exp(-t * 3.0)
			x += 0.25 * falling_sine(t, 150, 60, 14) * math.exp(-t * 7)
			x += lp * 3.0 * math.exp(-t * 6)
			x = math.tanh(x * 1.5)
		case .Ka:
			// Wood on the rim: bright resonances, a hint of the skin under it.
			x = 0.55 * math.sin(math.TAU * 2350 * t) * math.exp(-t * 85)
			x += 0.3 * math.sin(math.TAU * 3650 * t) * math.exp(-t * 120)
			x += 0.35 * math.sin(math.TAU * 175 * t) * math.exp(-t * 55)
			x += hp * 0.45 * math.exp(-t * 180)
		case .Stick:
			// Two hollow wooden sticks: inharmonic modes, short and dry.
			x = math.sin(math.TAU * 1180 * t) * math.exp(-t * 50)
			x += 0.6 * math.sin(math.TAU * 1730 * t) * math.exp(-t * 65)
			x += 0.25 * math.sin(math.TAU * 2960 * t) * math.exp(-t * 110)
			x += hp * 0.35 * math.exp(-t * 350)
		}
		// End without a click.
		tail := min((seconds - t) / 0.02, 1)
		v = x * attack * tail
	}
	notch(out, DRUM_NOTCH_HZ, DRUM_NOTCH_DB, DRUM_NOTCH_Q)
	peak: f32
	for v in out do peak = max(peak, abs(v))
	if peak > 0 do for &v in out do v *= level / peak
	return out
}

// A peaking cut (RBJ cookbook biquad), applied in place.
notch :: proc(buf: []f32, hz, db, q: f32) {
	A := math.pow(f32(10), db / 40)
	w0 := math.TAU * hz / AUDIO_RATE
	alpha := math.sin(w0) / (2 * q)
	cw := math.cos(w0)
	a0 := 1 + alpha / A
	b0 := (1 + alpha * A) / a0
	b1 := -2 * cw / a0
	b2 := (1 - alpha * A) / a0
	a1 := -2 * cw / a0
	a2 := (1 - alpha / A) / a0
	x1, x2, y1, y2: f32
	for &v in buf {
		x := v
		y := b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
		x2, x1 = x1, x
		y2, y1 = y1, y
		v = y
	}
}
