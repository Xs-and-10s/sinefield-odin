/*
The minefield: difficulty, fair spawning, scoring, and collisions.

Difficulty has two stages, both driven by seconds survived:

  1. Density. Mines spawn closer together (measured in distance, not time)
     until GAP_MIN.
  2. Speed. Once density is capped, the scroll speed climbs to SPEED_MAX, so
     the same field arrives faster and every decision gets less time.

After that, nothing ramps; staying alive at full speed is the pressure.

Fairness: the spawner walks an invisible "lane" along with the mines. The
lane is a band tall enough for the ball's whole swing (the player can't stop
the sine wave, so the band must fit it), and no mine is ever placed in the
band between the previous lane height and the new one. Between spawns the
lane moves at most LANE_VSPEED, so a player who follows it always has time to
get there. Mines are placed anywhere else, so there are usually several
paths; the lane only guarantees there's at least one.
*/
package game

import "core:math"
import "core:math/rand"

MAX_MINES :: 64

// Mine look and feel. Mines are squares, like the ball.
MINE_R        :: 0.020 // half the side, as a fraction of the shorter screen side
HIT_FORGIVE   :: 0.80  // collision size relative to the drawn size; near-misses feel good
PULSE_PERIOD  :: 1.1   // seconds between red pulses; every mine pulses together
PULSE_WIDTH   :: 0.16  // fraction of the period spent going red and back

// Difficulty. Gaps are the distance between spawns, in screen widths.
SPEED_START :: 0.35 // the scroll speed the movement was tuned at
SPEED_MAX   :: 0.70
GAP_START   :: 0.26 // about 0.75 s between mines at the start
GAP_MIN     :: 0.12
GAP_JITTER  :: 0.20 // each gap varies by up to ±20%
DENSITY_RAMP_SECONDS :: 60.0 // stage 1: GAP_START → GAP_MIN
SPEED_RAMP_SECONDS   :: 80.0 // stage 2: SPEED_START → SPEED_MAX
FIRST_MINE_DISTANCE  :: 0.3  // a moment to breathe before the first mine

// Standing still must not be safe: some mines are aimed at where the ball is
// now. They still respect the lane, so a player who moves always has a way.
AIM_START :: 0.6  // chance a mine is aimed, at the start
AIM_END   :: 0.75 // ... and once density is maxed
AIM_SPREAD :: 0.6 // aimed mines land within this fraction of the swing of the center line

// The guaranteed path.
LANE_VSPEED :: 0.55 // fastest the lane moves, screen heights per second
LANE_MARGIN :: 0.02 // extra room above and below the ball's swing
LANE_HOLD   :: 0.35 // chance the lane stays put at a spawn, so it isn't always wriggling

DEATH_BRAKE :: 2.5 // how quickly the world stops after the ball explodes (1/s)

Mine :: struct {
	x, y:   f32, // x in screen widths, y in screen heights
	alive:  bool,
	scored: bool,
	lit:    bool, // fuse burning: it blows when its sound arrives
	fuse:   f32,  // seconds left
	lane:   f32, // the guaranteed path's height when this mine spawned (for tests and debugging)
}

Minefield :: struct {
	mines:      [MAX_MINES]Mine,
	next_spawn: f32, // the distance at which the next mine appears
	lane:       f32, // height of the guaranteed path at the spawn edge
	intensity:  f32, // 0..1 across both ramps; scales blast radius
	density:    f32, // 0..1 progress through the density ramp
}

minefield_init :: proc(s: ^State) {
	s.speed = SPEED_START
	s.next_spawn = FIRST_MINE_DISTANCE
	s.lane = s.center
}

smoothstep :: proc(x: f32) -> f32 {
	t := clamp(x, 0, 1)
	return t * t * (3 - 2 * t)
}

// Stage 1, then stage 2. Returns the current spawn gap.
difficulty_update :: proc(s: ^State) -> (gap: f32) {
	d := smoothstep(s.run_time / DENSITY_RAMP_SECONDS)
	v := smoothstep((s.run_time - DENSITY_RAMP_SECONDS) / SPEED_RAMP_SECONDS)
	s.speed = math.lerp(f32(SPEED_START), f32(SPEED_MAX), v)
	s.intensity = (d + v) / 2
	s.density = d
	return math.lerp(f32(GAP_START), f32(GAP_MIN), d)
}

mine_r_h :: proc(s: ^State) -> f32 { return MINE_R * shorter(s) }

minefield_update :: proc(s: ^State, wdt: f32) {
	// Scroll. Mines live in screen space and slide left as the world scrolls.
	r_w := mine_r_h(s) / s.aspect
	for &m in s.mines {
		if !m.alive do continue
		m.x -= s.speed * wdt
		if m.x < -r_w - 0.05 do m.alive = false
	}

	if s.phase != .Playing do return

	if s.distance >= s.next_spawn {
		gap := difficulty_update(s)
		spawn_mine(s, gap)
		s.next_spawn = s.distance + gap * rand.float32_range(1 - GAP_JITTER, 1 + GAP_JITTER)
	}

	// Score and collide.
	bx := BALL_X * s.aspect
	by := ball_y(s)
	bh := ball_half_h(s)
	hit_r := mine_r_h(s) * HIT_FORGIVE
	for &m, i in s.mines {
		if !m.alive do continue
		mx := m.x * s.aspect
		if !m.scored && mx + mine_r_h(s) < bx - bh {
			m.scored = true
			s.score += 1
			s.score_pop = 1
		}
		// Square against square.
		if !m.lit && abs(mx - bx) < bh + hit_r && abs(m.y - by) < bh + hit_r {
			ball_hit(s, i)
			return
		}
	}
}

spawn_mine :: proc(s: ^State, gap: f32) {
	r := mine_r_h(s)

	// Move the lane by at most what a player can follow before the next mine.
	prev := s.lane
	if rand.float32() >= LANE_HOLD {
		seconds := gap / max(s.speed, 0.01)
		max_dy := LANE_VSPEED * seconds
		s.lane += rand.float32_range(-max_dy, max_dy)
		// Bounce off the edges rather than sticking to them.
		lo, hi := center_min(), center_max()
		if s.lane < lo do s.lane = lo + (lo - s.lane)
		if s.lane > hi do s.lane = hi - (s.lane - hi)
		s.lane = clamp(s.lane, lo, hi)
	}

	// Keep out of the band the ball sweeps while following the lane.
	half_band := AMPLITUDE + ball_half_h(s) + r + LANE_MARGIN
	keep_lo := min(prev, s.lane) - half_band
	keep_hi := max(prev, s.lane) + half_band

	// Pick y uniformly from what's left: [r, keep_lo] ∪ [keep_hi, 1 - r].
	below := max(keep_lo - r, 0)
	above := max((1 - r) - keep_hi, 0)
	total := below + above
	if total <= 0.001 do return // the band fills the screen (tiny window); skip this one
	u := rand.float32() * total
	y := u < below ? r + u : keep_hi + (u - below)

	// Or aim it at the ball, if that doesn't block the lane.
	if rand.float32() < math.lerp(f32(AIM_START), f32(AIM_END), s.density) {
		aim := s.center + rand.float32_range(-AIM_SPREAD, AIM_SPREAD) * AMPLITUDE
		aim = clamp(aim, r, 1 - r)
		if aim < keep_lo || aim > keep_hi do y = aim
	}

	for &m in s.mines {
		if m.alive do continue
		m = {
			x     = 1 + r / s.aspect, // just off the right edge
			y     = y,
			alive = true,
			lane  = s.lane,
		}
		return
	}
}
