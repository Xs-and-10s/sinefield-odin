/*
The drum track: procedural, rhythm-only, taiko in feel. It plays during a
solo run and stays out of the Sineball tone's way.

Voices (synthesized once at startup, like the boom):

	don       the drum's center: a deep, pitched-down thump
	don_soft  a softer, lower don for the heartbeat
	odaiko    the big drum: very low and long, marks the top of a phrase
	ka        a hit on the rim: a short, bright click
	stick     two wooden sticks struck together: hollow and dry
	roll      a short, soft don for rolls (the top-speed tremolo)

Staying clear of the tone. The tone lives between TONE_LOW and TONE_HIGH
(330-990 Hz). The drums are either very low (thumps under ~200 Hz) or bright
and short (clicks above ~1.1 kHz), and every voice goes through a wide notch
centered on that band (DRUM_NOTCH_*). The drums also dip for a moment while
the tone swells at each peak and trough (DRUM_DUCK).

Rhythm and silence. From the first bar, the run alternates between blocks
of rhythm and stretches of near-silence with only the heartbeat under it
(and, at top speed, the tremolo). Each rhythm block ends with a fill or a
hard stop, the silence comes after it, and the next block crashes back in on
the big drum. Early on the silences are long (two bars after two bars of
rhythm); as the run intensifies the rhythm blocks grow and the silences
shrink, down to half a bar at top speed. A silence can be a whole number of
half-bars, so re-entries don't always fall on a bar line.

Inside a rhythm block, layers follow the difficulty ramp:

	always         light dons and rim clicks, so rhythm reads as rhythm
	density ramp   more rims, then stick patterns as mines crowd in
	speed ramp     full dons, then double time; the fills that end the
	               blocks grow from short ones to whole bars (call and
	               response, stop-time, a rolling build, 3-against-4, heavy
	               and sparse), never the same twice running
	near miss      the drums drop out at once to the heartbeat for half a
	               bar, then crash back in on the big drum, on a beat
	shield hit     a drum and a rim crack, at once, off the grid
	death          the drums cut dead at contact, so the boom lands alone
	top speed      a quiet ambient bed (a low drone and a breath of air,
	               both outside the tone's band) and a rolling tremolo that
	               swells across each block and carries through the silence

Hands, not a grid: every hit lands a few ms late by a repeatable amount and
varies a little in loudness, and the biggest hits are flams (a soft grace
note just before).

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

DRUM_GAIN        :: 0.30  // overall drum level; about 1.75x as loud as the tone during rhythm
DRUM_TEMPO_START :: 92.0  // BPM at the start of a run
DRUM_TEMPO_END   :: 104.0 // BPM at full scroll speed
DRUM_DUCK        :: 0.55  // how far the drums dip at the peak of a tone swell (0..1)
DRUM_NOTCH_HZ    :: 572.0 // center of the cut: the middle (geometric) of 330-990 Hz
DRUM_NOTCH_DB    :: -18.0
DRUM_NOTCH_Q     :: 0.7   // wide: about two octaves
DRUM_ACCENT      :: 0.45  // extra loudness on the hit after a mine is passed
DRUM_FADE_OUT    :: 0.008 // seconds: the drums cut dead at contact, so the boom lands in silence
DRUM_MIN_GAIN    :: 0.03  // skip hits quieter than this
DRUM_AMBIENT     :: 0.22  // the top-speed drone and air, relative to the drums
DRUM_TREMOLO     :: 0.45  // loudest point of the top-speed roll
DRUM_NEAR_MISS_STEPS :: 8   // 16ths of near-silence after a near miss (at least; then to the next beat)
DRUM_NEAR_MISS_GAP   :: 4.0 // seconds before another near miss can do it again

Drum_Kind :: enum {
	Don,
	Don_Soft,
	Odaiko,
	Ka,
	Stick,
	Roll,
}

Drum_Hit :: struct {
	kind:   Drum_Kind,
	start:  i64, // sample on the drum clock where it begins
	gain:   f32,
	active: bool,
	choke:  i64, // drum-clock sample where it's damped (a near-miss dropout); 0 = never
}

DRUM_CHOKE :: 0.04 // seconds for a damped hit to fall silent

MAX_DRUM_HITS :: 64
// Hits are kept a little after they finish, in case a rewind needs them again.
DRUM_KEEP_SAMPLES :: AUDIO_RATE / 4

// What the drums need from the game each frame.
Drum_Source :: struct {
	playing: bool,
	density: f32, // 0..1 through the density ramp
	speed:   f32, // 0..1 through the speed ramp
	score:   int,
	near_misses:   int,
	shield_breaks: int,
	start_delay:   f64, // seconds from the next sample to beat one, when a run starts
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
	last_near:   int,
	last_shield: int,
	near_pending: bool, // a near miss to react to at the next step
	near_clock:  i64,   // drum clock of the last reaction
	hold:        int,   // steps of near-miss dropout left
	near_crash:  bool,  // crash back in on this step

	// The current block: rhythm, then silence. In 16th steps.
	block:         int, // blocks so far this run
	block_start:   int, // step it began
	block_rhythm:  int, // steps of rhythm (whole bars)
	block_silence: int, // steps of silence after it (whole half-bars)
	fill:          int, // which fill ends the rhythm
}

drums_init :: proc(d: ^Drums) {
	for kind in Drum_Kind do d.samples[kind] = make_drum(kind)
}

drums_quit :: proc(d: ^Drums) {
	for buf in d.samples do delete(buf)
}

drum_source :: proc(s: ^State) -> Drum_Source {
	return {
		playing = DRUMS_ENABLED && s.phase == .Playing && !s.impact_pending, // cut at contact
		density = s.density,
		speed   = clamp((s.speed - SPEED_START) / (SPEED_MAX - SPEED_START), 0, 1),
		score   = s.score,
		near_misses   = s.near_misses,
		shield_breaks = s.shield_breaks,
	}
}

// Once a frame, before synthesis.
drums_update :: proc(d: ^Drums, src: Drum_Source) {
	if src.playing && !d.running {
		// A run starts: bar one, beat one, when the tone comes in.
		d.running = true
		d.level = 1
		d.step = 0
		d.next_step = f64(d.clock) + src.start_delay * AUDIO_RATE
		d.accent = 0
		d.last_score = src.score
		d.hold = 0
		d.near_crash = false
		d.near_pending = false
		d.near_clock = -(1 << 40)
		d.block = -1
		d.block_start = 0
		d.block_rhythm = 0
		d.block_silence = 0
	}
	if !src.playing do d.running = false
	if src.playing && src.score > d.last_score {
		d.accent = 1
		d.accent_age = 0
	}
	d.last_score = src.score
	if src.playing && src.near_misses > d.last_near &&
	   d.clock - d.near_clock > i64(DRUM_NEAR_MISS_GAP * AUDIO_RATE) {
		d.near_pending = true
	}
	// A shield took a hit: a drum and a rim crack, right now, off the grid.
	if src.playing && src.shield_breaks > d.last_shield {
		drum_hit(d, .Don, d.clock, 1.0)
		drum_hit(d, .Ka, d.clock, 0.9)
	}
	d.last_near, d.last_shield = src.near_misses, src.shield_breaks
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
		g := h.gain
		if h.choke > 0 && d.clock >= h.choke {
			g *= max(1 - f32(d.clock - h.choke) / (DRUM_CHOKE * AUDIO_RATE), 0)
		}
		v += buf[i] * g
	}
	v += ambient_at(d.clock, ramp(d.src.speed, 0.85, 1)) * DRUM_AMBIENT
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

DRUM_JITTER :: 0.006 // seconds: hits land up to this late, by a repeatable amount
DRUM_FLAM   :: 0.022 // seconds between a flam's grace note and its main hit

drum_hit :: proc(d: ^Drums, kind: Drum_Kind, at: i64, gain: f32) {
	if gain < DRUM_MIN_GAIN do return
	// A human hand: a little late, a little uneven. Always late, never early,
	// so a hit never starts in audio that's already been rendered.
	jitter: f32 = kind == .Roll ? DRUM_JITTER / 4 : DRUM_JITTER
	start := at + i64(jitter * AUDIO_RATE * drum_hash(d.step, u64(kind) + 17))
	g := gain * (0.88 + 0.24 * drum_hash(d.step, u64(kind) + 1))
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

// A big hit played as a flam: a soft grace note, then the hit.
flam :: proc(d: ^Drums, kind: Drum_Kind, at: i64, gain: f32) {
	drum_hit(d, .Roll, at, gain * 0.35)
	drum_hit(d, kind, at + i64(DRUM_FLAM * AUDIO_RATE), gain)
}

FILL_COUNT :: 5

// How far into the arrangement: 0 at the start of a run, 1 at top speed.
progress :: proc(src: Drum_Source) -> f32 {
	return clamp(0.45 * src.density + 0.55 * src.speed, 0, 1)
}

// Shape the next block: rhythm grows and silence shrinks with progress.
begin_block :: proc(d: ^Drums) {
	d.block += 1
	d.block_start = d.step
	p := progress(d.src)
	h := drum_hash(d.block, 301)
	bars := 2 + int(p * p * 9 + 0.5)   // 2 bars early, slowly growing to ~11
	if p > 0.4 && h < 0.35 do bars += 2 // some longer stretches later on
	else if h > 0.85 && bars > 3 do bars -= 1
	if d.block == 0 do bars = 2
	d.block_rhythm = bars * 16
	halves := 4 - int(p * 3.5)         // 2 bars of silence early, half a bar at top speed
	if p < 0.85 && drum_hash(d.block, 302) < 0.25 do halves += 1 // a longer breath now and then
	d.block_silence = max(halves, 1) * 8
	next := int(drum_hash(d.block, 303) * (FILL_COUNT - 1))
	d.fill = (d.fill + 1 + next) % FILL_COUNT
}

// The patterns: 16 steps to a bar, inside blocks of rhythm and silence.
schedule_step :: proc(d: ^Drums, at: i64) {
	if d.block < 0 || d.step - d.block_start >= d.block_rhythm + d.block_silence {
		begin_block(d)
	}
	local := d.step - d.block_start
	i := local % 16
	bar := local / 16
	dens, spd := d.src.density, d.src.speed
	p := progress(d.src)

	heart  := 1 - 0.5 * ramp(spd, 0.1, 0.5) // recedes as the full dons arrive
	rims   := max(ramp(dens, 0.12, 0.45), 0.6)
	sticks := ramp(dens, 0.45, 0.85)
	light  := 1 - ramp(spd, 0.0, 0.3) // the early, lighter don pattern
	dons   := ramp(spd, 0.0, 0.3)
	fills  := ramp(spd, 0.2, 0.5)
	double := ramp(spd, 0.6, 0.9)
	top    := ramp(spd, 0.85, 1.0)
	half   := i64(drum_step_samples(spd) / 2)
	total  := d.block_rhythm + d.block_silence

	// The top-speed tremolo: a roll in 32nds that swells across each block
	// and carries on through the silence.
	if top > 0.02 {
		pos := f32(local) / f32(total)
		swell := 0.35 + 0.65 * pos * pos
		g := DRUM_TREMOLO * top * swell
		drum_hit(d, .Roll, at, g * (0.85 + 0.15 * f32(i % 2)))
		drum_hit(d, .Roll, at + half, g * 0.8)
	}

	// A near miss: drop out to the heartbeat at once, for half a bar and on
	// to the next beat, then crash back in. The groove keeps counting
	// underneath, so it comes back where it would have been.
	if d.near_pending {
		d.near_pending = false
		hold := DRUM_NEAR_MISS_STEPS + (4 - (local + DRUM_NEAR_MISS_STEPS) % 4) % 4
		if d.hold == 0 && local < d.block_rhythm {
			// Near the end of a block, it runs into the block's own silence.
			d.hold = min(hold, d.block_rhythm - local)
			d.near_clock = d.clock
			// Damp whatever is still ringing, so the silence is real.
			for &h in d.hits do if h.active && h.start <= at && h.kind != .Roll do h.choke = at
		}
	}
	if d.hold > 0 {
		d.hold -= 1
		switch d.hold % 8 {
		case 7: drum_hit(d, .Don_Soft, at, 0.8)
		case 5: drum_hit(d, .Don_Soft, at, 0.55)
		}
		if d.hold == 0 do d.near_crash = true
		return
	}
	if d.near_crash && local < d.block_rhythm {
		flam(d, .Odaiko, at, 1.15)
		drum_hit(d, .Don, at + i64(DRUM_FLAM * AUDIO_RATE), 0.9)
	}
	d.near_crash = false

	// Silence: only the heartbeat. At the very end, a rim call, and (before
	// the tremolo is there to do it) a soft roll rising into the crash.
	if local >= d.block_rhythm {
		s := local - d.block_rhythm
		left := d.block_silence - s
		switch s % 8 {
		case 0: drum_hit(d, .Don_Soft, at, 0.8)
		case 2: drum_hit(d, .Don_Soft, at, 0.55)
		}
		if left <= 6 && top < 0.5 && p > 0.15 {
			u := f32(6 - left) / 5
			g := (0.1 + 0.3 * u * u) * (1 - top)
			drum_hit(d, .Roll, at, g)
			drum_hit(d, .Roll, at + half, g * 0.85)
		}
		if left == 2 do drum_hit(d, .Ka, at, 0.4 + 0.3 * p)
		return
	}

	// The very first beat of a run: one clean don, nothing else. The big
	// drum is saved for the crashes back in.
	if d.block == 0 && local == 0 {
		drum_hit(d, .Don, at, 1.0)
		return
	}

	// The crash back in: the big drum, flammed, with a don under it.
	if local == 0 {
		flam(d, .Odaiko, at, 1.0 + 0.25 * p)
		drum_hit(d, .Don, at + i64(DRUM_FLAM * AUDIO_RATE), 0.6 + 0.4 * p)
	}

	// The last bar of rhythm: a whole-bar fill once the speed climbs, else a
	// short fill or a hard stop. Then the silence.
	if bar == d.block_rhythm / 16 - 1 {
		if fills > 0.5 {
			if play_fill(d, d.fill, i, at, half) do return
		} else if i >= 12 {
			variant := d.fill % 4
			if variant == 3 {
				if i == 12 { // a hard stop
					flam(d, .Don, at, 0.9)
					drum_hit(d, .Ka, at, 0.6)
				}
			} else {
				short_fill(d, variant, i, at, half, 0.8 + 0.2 * fills)
			}
			return
		}
	} else if (bar + 1) % 4 == 0 && fills > 0.05 && i >= 12 {
		// Inside long blocks, phrases end with short fills, varied, sometimes left out.
		variant := int(drum_hash(d.step, 401) * 4)
		if variant < 3 {
			short_fill(d, variant, i, at, half, fills)
			if i % 2 == 0 do drum_hit(d, .Don_Soft, at, 0.4 * heart)
			return
		}
	}

	// A big drum at the top of each 4-bar phrase inside long blocks.
	if i == 0 && bar > 0 && bar % 4 == 0 do drum_hit(d, .Odaiko, at, 0.8 * ramp(spd, 0.1, 0.4))

	// Heartbeat: lub-dub, twice a bar, under the rhythm too.
	switch i {
	case 0, 8:  drum_hit(d, .Don_Soft, at, 0.9 * heart)
	case 2, 10: drum_hit(d, .Don_Soft, at, 0.6 * heart)
	}

	// Early, lighter dons: enough to make the rhythm blocks a rhythm.
	switch i {
	case 0:  drum_hit(d, .Don, at, 0.55 * light)
	case 6:  drum_hit(d, .Don, at, 0.4 * light)
	case 11: drum_hit(d, .Don, at, 0.45 * light)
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

// The last bar of a rhythm block. Returns false where the groove should play
// instead (the first half of the half-bar fills).
play_fill :: proc(d: ^Drums, fill, i: int, at, half: i64) -> bool {
	switch fill {
	case 0: // call and response: rim asks, drum answers, a breath, then land
		switch i {
		case 0:  drum_hit(d, .Don, at, 0.9)
		case 3:  drum_hit(d, .Ka, at, 0.6)
		case 4:  drum_hit(d, .Ka, at, 0.75)
		case 6:  drum_hit(d, .Don, at, 0.85)
		case 8:  drum_hit(d, .Ka, at, 0.7)
		case 9:  drum_hit(d, .Ka, at, 0.55)
		case 10: drum_hit(d, .Don, at, 0.95)
		case 12: flam(d, .Don, at, 1.05)
		case 13: drum_hit(d, .Don, at, 0.8)
		}
		return true
	case 1: // stop-time: the groove, one huge unison hit, then nothing
		if i < 8 do return false
		if i == 8 {
			flam(d, .Don, at, 1.1)
			drum_hit(d, .Ka, at, 0.8)
			drum_hit(d, .Odaiko, at, 0.7)
		}
		return true
	case 2: // a rolling build with uneven accents
		if i < 8 do return false
		switch i {
		case 8:  drum_hit(d, .Don, at, 0.75)
		case 9:  drum_hit(d, .Don, at, 0.45)
		case 10: drum_hit(d, .Don, at, 0.85)
		case 11: drum_hit(d, .Ka, at, 0.55)
		case 12:
			drum_hit(d, .Don, at, 0.95)
			drum_hit(d, .Don, at + half, 0.55)
		case 13:
			drum_hit(d, .Don, at, 0.7)
			drum_hit(d, .Don, at + half, 0.8)
		case 14: drum_hit(d, .Ka, at, 0.85)
		case 15: flam(d, .Don, at, 1.1)
		}
		return true
	case 3: // three against four: dotted 8ths across the bar
		switch i {
		case 0:  drum_hit(d, .Don, at, 0.95)
		case 3:  drum_hit(d, .Ka, at, 0.6)
		case 6:  drum_hit(d, .Don, at, 0.85)
		case 9:  drum_hit(d, .Don, at, 0.9)
		case 12: drum_hit(d, .Ka, at, 0.75)
		case 14: drum_hit(d, .Don, at, 1.0)
		case 15: drum_hit(d, .Don, at, 0.75)
		}
		return true
	case 4: // heavy and sparse: room between every blow
		switch i {
		case 0:  flam(d, .Odaiko, at, 0.9)
		case 6:  drum_hit(d, .Don, at, 1.0)
		case 10: drum_hit(d, .Don, at, 0.9)
		case 12: drum_hit(d, .Don, at, 1.05)
		case 14: drum_hit(d, .Ka, at, 0.7)
		}
		return true
	}
	return false
}

short_fill :: proc(d: ^Drums, variant, i: int, at, half: i64, g: f32) {
	switch variant {
	case 0: // don ka don-don don
		switch i {
		case 12: drum_hit(d, .Don, at, 0.85 * g)
		case 13: drum_hit(d, .Ka, at, 0.7 * g)
		case 14:
			drum_hit(d, .Don, at, 0.9 * g)
			drum_hit(d, .Don, at + half, 0.65 * g)
		case 15: drum_hit(d, .Don, at, 1.0 * g)
		}
	case 1: // ka ka don, and a rest
		switch i {
		case 12: drum_hit(d, .Ka, at, 0.7 * g)
		case 13: drum_hit(d, .Ka, at, 0.55 * g)
		case 14: drum_hit(d, .Don, at, 0.95 * g)
		}
	case 2: // a late flurry
		switch i {
		case 14:
			drum_hit(d, .Don, at, 0.8 * g)
			drum_hit(d, .Don, at + half, 0.6 * g)
		case 15:
			drum_hit(d, .Don, at, 0.95 * g)
			drum_hit(d, .Ka, at + half, 0.5 * g)
		}
	}
}

// The top-speed ambient bed at drum-clock sample n, `amount` 0..1. A low
// drone (A1, its fifth and octave, slowly beating and breathing) and a breath
// of high air. Both are pure functions of n, so a rewind replays them exactly,
// and both stay clear of 330-990 Hz.
ambient_at :: proc(n: i64, amount: f32) -> f32 {
	if amount <= 0 do return 0
	t := f64(n) / AUDIO_RATE
	breathe := f32(0.6 + 0.4 * math.sin(math.TAU * t / 7.3))
	drone := math.sin(math.TAU * 55 * t) + 0.6 * math.sin(math.TAU * 82.6 * t) +
		0.45 * math.sin(math.TAU * 110.4 * t) + 0.2 * math.sin(math.TAU * 165.2 * t)
	// Air: white noise through a second difference, a steep high-pass
	// (about 44 dB down at 600 Hz) that needs no filter state.
	h0 := drum_noise(int(n), 99)
	h1 := drum_noise(int(n - 1), 99)
	h2 := drum_noise(int(n - 2), 99)
	air := (h0 - 2 * h1 + h2) * 0.25
	air_swell := f32(0.5 + 0.5 * math.sin(math.TAU * t / 11.1 + 1))
	return amount * (f32(drone) * 0.45 * breathe + air * 0.12 * air_swell)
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
	case .Don_Soft: seconds, level = 0.45, 1.0
	case .Odaiko:   seconds, level = 2.2, 1.6
	case .Ka:       seconds, level = 0.12, 0.65
	case .Stick:    seconds, level = 0.15, 0.7
	case .Roll:     seconds, level = 0.2, 0.6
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
			// Huge and slow: a deep fundamental that keeps sinking, a second
			// mode for body, the slap of the skin, and a long dark room tail.
			lp += (noise - lp) * 0.012
			x = falling_sine(t, 88, 31, 9) * math.exp(-t * 1.9)
			x += 0.35 * falling_sine(t, 140, 52, 12) * math.exp(-t * 4.5)
			x += 0.25 * falling_sine(t, 230, 120, 30) * math.exp(-t * 18) // skin slap
			x += lp * 3.2 * math.exp(-t * 3.5)                            // room
			x = math.tanh(x * 2.0)
		case .Roll:
			// A short, soft don: many of these in a row make the tremolo.
			lp += (noise - lp) * 0.025
			x = falling_sine(t, 130, 70, 30) * math.exp(-t * 18)
			x += lp * 1.6 * math.exp(-t * 40)
			x = math.tanh(x * 1.4)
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
