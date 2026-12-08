/*
Explosions and game juice.

When the ball touches a mine, in order:

	hit-stop     the world freezes for HITSTOP seconds so the hit registers
	flash        the screen flashes white and fades
	shake        trauma-based: shake grows with trauma squared, trauma decays
	slow-mo      time runs slow for a moment after the freeze, then recovers
	explosions   an expanding shockwave ring, a hot core, and sparks
	chains       any mine inside a growing blast radius detonates too

The blast radius grows with intensity (how far into the difficulty ramp the
run is). Early mines are far apart and blasts are small, so chains are rare.
Late, mines are dense and blasts are big, so chains are expected. Each chained
mine adds a bonus point to the final score.
*/
package game

import "core:math"
import "core:math/rand"

MAX_EXPLOSIONS :: 64
MAX_PARTICLES  :: 1024

// Blast radius, as a fraction of the shorter screen side.
BLAST_R_EARLY :: 0.05
BLAST_R_LATE  :: 0.30
BLAST_GROW    :: 0.20 // seconds for the shockwave to reach full radius
BLAST_LIFE    :: 0.55 // seconds the ring and core stay visible
CHAIN_BONUS   :: 1    // points per chained mine; 0 turns the bonus off

HITSTOP       :: 0.10  // seconds frozen after the blast appears (on top of the audio_sync freeze before it)
SLOWMO_TIME   :: 0.45  // seconds to recover from slow-mo after the freeze
SLOWMO_SCALE  :: 0.25  // time speed at the start of slow-mo
SHAKE_PX      :: 0.035 // max shake offset, as a fraction of screen height
TRAUMA_DECAY  :: 1.6   // trauma lost per second
FLASH_DECAY   :: 5.0   // flash lost per second

RESTART_DELAY :: 1.3 // seconds after death before a tap restarts (your finger is probably still down)

Explosion :: struct {
	x, y:   f32, // x in screen widths, y in screen heights
	age:    f32, // negative while waiting to go off (chain delay)
	radius: f32, // full blast radius, height units
	big:    bool, // the ball's own explosion
	size:   f32,  // the mine's size, 1..4
	active: bool,
}

Particle :: struct {
	x, y:   f32, // screen widths, screen heights
	vx, vy: f32, // height units per second
	life:   f32, // seconds remaining
	max:    f32,
	size:   f32, // half size, height units
	white:  bool, // ball debris stays white; mine sparks run hot to red
}

Fx :: struct {
	explosions: [MAX_EXPLOSIONS]Explosion,
	particles:  [MAX_PARTICLES]Particle,
	next_particle: int,
	trauma:    f32,
	flash:     f32,
	hitstop:   f32,
	impact_pending: bool, // contact made; the blast waits for its sound
	impact_mine:    int,
	slowmo:    f32, // 1 right after the freeze, falls to 0
	score_pop: f32, // 1 when a point is scored, falls to 0; makes the score bump
}

time_scale :: proc(s: ^State) -> f32 {
	return math.lerp(f32(1), f32(SLOWMO_SCALE), s.slowmo)
}

// Grows with intensity squared: density arrives fast now, so blasts lag
// behind it to keep chains rare early.
blast_radius :: proc(s: ^State) -> f32 {
	return math.lerp(f32(BLAST_R_EARLY), f32(BLAST_R_LATE), s.intensity * s.intensity) * shorter(s)
}

// Screen shake offset in pixels, from smooth pseudo-noise so it rattles
// rather than jitters.
shake_offset :: proc(s: ^State, h: f32) -> (ox, oy: f32) {
	amount := s.trauma * s.trauma * SHAKE_PX * h
	t := f32(s.fx_time)
	ox = amount * (math.sin(t * 61) * 0.6 + math.sin(t * 97 + 1.3) * 0.4)
	oy = amount * (math.sin(t * 73 + 2.1) * 0.6 + math.sin(t * 113 + 0.7) * 0.4)
	return
}

add_trauma :: proc(s: ^State, amount: f32) {
	s.trauma = min(s.trauma + amount, 1)
}

// Things that run in real time, even during hit-stop.
fx_update_realtime :: proc(s: ^State, dt: f32) {
	burn_fuses(s, dt)
	if s.impact_pending && s.hitstop <= HITSTOP do ball_explode(s)
	s.trauma = max(s.trauma - TRAUMA_DECAY * dt, 0)
	s.flash = max(s.flash - FLASH_DECAY * dt, 0)
	s.score_pop = max(s.score_pop - 4 * dt, 0)
	if s.hitstop <= 0 {
		s.slowmo = max(s.slowmo - dt / SLOWMO_TIME, 0)
	}
}

// Contact. Sound travels slower than light here: audio is heard audio_sync
// after it's queued. So start the boom now, freeze on the moment of contact
// while it's on its way, and set off the visuals (ball_explode) as it arrives.
// The freeze before the blast doubles as anticipation.
// Returns false if a shield took the hit and the run goes on.
ball_hit :: proc(s: ^State, mine_index: int) -> (dead: bool) {
	if s.shield {
		shield_break(s, mine_index)
		return false
	}
	play_sfx(s, .Boom, 1.0, 0.85) // the ball's own blast: louder and deeper
	s.hitstop = audio_sync + HITSTOP
	s.impact_pending = true
	s.impact_mine = mine_index
	s.mines[mine_index].lit = true // don't let it count as passed while frozen
	return true
}

// The shield pops instead of the ball: the mine blows (and can chain), the
// screen kicks, and the ball gets a moment of grace to get clear.
shield_break :: proc(s: ^State, mine_index: int) {
	s.shield = false
	s.shield_breaks += 1
	s.invulnerable = SHIELD_GRACE
	schedule_shield(s) // a held shield doesn't bank time toward the next one
	play_sfx(s, .Shield_Break, 0.6)
	play_haptic(s, .Shield_Break)
	detonate(s, mine_index)
	s.chain += CHAIN_BONUS // a mine destroyed is a mine passed
	s.score_pop = 1
	s.hitstop = 0.05
	add_trauma(s, 0.45)
	s.flash = max(s.flash, 0.4)
}

ball_explode :: proc(s: ^State) {
	s.impact_pending = false
	bx, by := f32(BALL_X), ball_y(s)

	s.phase = .Dead
	s.dead_time = 0
	play_haptic(s, .Death) // now, as the boom is heard and the blast appears
	s.hitstop = HITSTOP
	s.slowmo = 1
	s.flash = 1
	add_trauma(s, 0.9)

	// The ball's own explosion: bigger, with white debris.
	start_explosion(s, bx, by, 0, true)
	for _ in 0 ..< 18 {
		a := rand.float32() * math.TAU
		v := rand.float32_range(0.25, 0.9)
		emit(s, bx, by, math.cos(a) * v, math.sin(a) * v, rand.float32_range(0.5, 1.1),
			ball_half_h(s) * rand.float32_range(0.35, 0.7), true)
	}
	m := &s.mines[s.impact_mine]
	m.alive = false
	start_explosion(s, m.x, m.y, 0, false, m.size)

	s.prev_best = s.settings.best
	record_best(s)
}

// Light a mine's fuse: its sound starts now and it blows when the sound is
// heard, audio_sync later.
detonate :: proc(s: ^State, i: int) {
	m := &s.mines[i]
	if !m.alive || m.lit do return
	m.lit = true
	m.fuse = audio_sync
	// Bigger mines boom louder and deeper.
	play_sfx(s, .Boom, min(0.45 + 0.15 * m.size, 1), rand.float32_range(0.95, 1.3) / math.sqrt(m.size))
}

// Fuses burn in real time, like the audio they're waiting for.
burn_fuses :: proc(s: ^State, dt: f32) {
	for &m in s.mines {
		if !m.alive || !m.lit || m.fuse <= 0 do continue
		m.fuse -= dt
		if m.fuse <= 0 {
			m.alive = false
			start_explosion(s, m.x, m.y, 0, false, m.size)
			play_haptic(s, .Mine, 0.4 + 0.15 * m.size) // bigger mines hit harder
		}
	}
}

start_explosion :: proc(s: ^State, x, y, age: f32, big: bool, size: f32 = 1) {
	for &e in s.explosions {
		if e.active do continue
		r := blast_radius(s) * math.sqrt(size) // bigger mines blast wider
		if big do r = max(r, BLAST_R_EARLY * 1.4 * shorter(s))
		e = {x = x, y = y, age = age, radius = r, big = big, size = size, active = true}
		if age >= 0 do explosion_burst(s, &e)
		return
	}
}

// Sparks and shake at the moment an explosion actually goes off.
explosion_burst :: proc(s: ^State, e: ^Explosion) {
	n := e.big ? 70 : int(35 + 15 * e.size)
	for _ in 0 ..< n {
		a := rand.float32() * math.TAU
		v := rand.float32_range(0.1, 1.0)
		v = v * v * 1.6 // most sparks slow, a few fast
		emit(s, e.x, e.y, math.cos(a) * v, math.sin(a) * v, rand.float32_range(0.25, 0.8),
			MINE_R * shorter(s) * rand.float32_range(0.12, 0.3) * math.sqrt(max(e.size, 1)), false)
	}
	if !e.big {
		add_trauma(s, 0.3)
		s.flash = max(s.flash, 0.35)
	}
}

emit :: proc(s: ^State, x, y, vx, vy, life, size: f32, white: bool) {
	s.particles[s.next_particle] = {x = x, y = y, vx = vx, vy = vy, life = life, max = life, size = size, white = white}
	s.next_particle = (s.next_particle + 1) % MAX_PARTICLES
}

fx_update :: proc(s: ^State, wdt: f32) {
	scroll := s.speed * wdt

	for &e in s.explosions {
		if !e.active do continue
		was_waiting := e.age < 0
		e.age += wdt
		e.x -= scroll
		if e.age < 0 do continue
		if was_waiting do explosion_burst(s, &e)
		if e.age > BLAST_LIFE {
			e.active = false
			continue
		}
		// Chain: any live mine the growing shockwave touches.
		if e.age < BLAST_GROW {
			reach := e.radius * ease_out(e.age / BLAST_GROW)
			for &m, i in s.mines {
				if !m.alive || m.lit do continue
				r := reach + m.half
				dx := (m.x - e.x) * s.aspect
				dy := m.y - e.y
				if dx * dx + dy * dy < r * r {
					detonate(s, i)
					s.chain += CHAIN_BONUS
					s.score_pop = 1
					if s.phase == .Dead do record_best(s)
				}
			}
		}
	}

	drag := math.exp(-3.5 * wdt)
	for &p in s.particles {
		if p.life <= 0 do continue
		p.life -= wdt
		p.x += p.vx / s.aspect * wdt - scroll
		p.y += p.vy * wdt
		p.vx *= drag
		p.vy *= drag
		p.vy += 0.25 * wdt // a little gravity
	}
}

ease_out :: proc(x: f32) -> f32 {
	t := clamp(x, 0, 1)
	return 1 - (1 - t) * (1 - t) * (1 - t)
}

total_score :: proc(s: ^State) -> int {
	return s.score + s.chain + s.bonus
}

record_best :: proc(s: ^State) {
	total := total_score(s)
	if total > s.settings.best {
		s.settings.best = total
		s.settings_dirty = true
	}
}
