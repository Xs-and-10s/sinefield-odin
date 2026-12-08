/*
The minefield: difficulty, fair spawning, scoring, and collisions.

Difficulty has two stages, both driven by seconds survived:

  1. Density. Mines spawn closer together (measured in distance, not time)
     until GAP_MIN. This stage is front-loaded (ease-out): most of the
     tightening happens in the first few seconds, so the game opens
     approachable and is tense within ~10 s.
  2. Speed. Once density is capped, the scroll speed climbs to SPEED_MAX, so
     the same field arrives faster and every decision gets less time.

Mine size grows with both stages too: early mines are 1x to ~2x, late ones up
to 4x, with small ones always the most common.

After that, nothing ramps; staying alive at full speed is the pressure.

Fairness: the spawner walks an invisible "lane" along with the mines. The
lane is a band tall enough for the ball's whole swing (the player can't stop
the sine wave, so the band must fit it), and no mine is ever placed in the
band between the previous lane height and the new one. Between spawns the
lane moves at most LANE_VSPEED, so a player who follows it always has time to
get there. Mines are placed anywhere else, so there are usually several
paths; the lane only guarantees there's at least one. A big mine can overlap
the next one in x, so the lane holds still while a new mine would overlap an
older one; that way the ball's spot in the lane is clear of both.

Determinism (for races): a run has a seed, and every spawn draws from its own
random generator made from (seed, spawn index). Spawns happen at fixed run
distances, and each spawn's difficulty comes from the ramp time at that
distance, not from the clock. So the same seed gives the same mines and lane
whatever the frame rate, hit-stop or slow-mo, and no float math here goes
through libm (no pow or exp), so iOS and Android agree bit for bit. Two
things stay personal: aimed mines aim at your own ball, and pickups depend on
your shield (shield timing restarts when yours breaks). Neither moves the
lane or changes any later spawn. Screens with a different aspect ratio get the
same sequence of choices, but sizes and gaps in screen widths differ, so a
fair race also needs the same aspect (all recent iPhones are about 0.46).
*/
package game

import "core:log"
import "core:math"
import "core:math/rand"

MAX_MINES :: 64

// Mine look and feel. Mines are squares, like the ball.
MINE_R        :: 0.020 // half the side of a 1x mine, as a fraction of the shorter screen side
HIT_FORGIVE   :: 0.80  // collision size relative to the drawn size; near-misses feel good
// A near miss: the ball got within this many ball half-sizes of a mine's
// hit box as it went by (without touching). The drums react to it.
NEAR_MISS     :: 3.0
PULSE_PERIOD  :: 1.1   // seconds between red pulses; every mine pulses together
PULSE_WIDTH   :: 0.16  // fraction of the period spent going red and back

// Size: 1x to SIZE_MAX_*, skewed small (size = 1 + (max-1) * u^SIZE_SKEW).
SIZE_MAX_START :: 1.8
SIZE_MAX_END   :: 4.0
SIZE_SKEW      :: 2.5

// Difficulty. Gaps are the distance between spawns, in screen widths.
SPEED_START :: 0.40
SPEED_MAX   :: 0.80
GAP_START   :: 0.20 // about 0.5 s between mines at the start
GAP_MIN     :: 0.10
GAP_JITTER  :: 0.20 // each gap varies by up to ±20%
DENSITY_RAMP_SECONDS :: 25.0 // stage 1: GAP_START → GAP_MIN, front-loaded
SPEED_RAMP_SECONDS   :: 40.0 // stage 2: SPEED_START → SPEED_MAX
FIRST_MINE_DISTANCE  :: 0.25 // a moment to breathe before the first mine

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
	half:   f32, // half the side, height units
	size:   f32, // 1..4; bigger mines blast wider and boom deeper
	alive:  bool,
	scored: bool,
	lit:    bool, // fuse burning: it blows when its sound arrives
	near:   bool, // the ball came close going past (a near miss once scored)
	fuse:   f32,  // seconds left
	lane:   f32,  // the guaranteed path's height when this mine spawned (for tests and debugging)
	index:  u32,  // spawn number within the run
	born:   f32,  // run distance at which it spawned
}

Minefield :: struct {
	mines:        [MAX_MINES]Mine,
	seed:         u64, // this run's field: the same seed gives the same mines everywhere
	spawn_index:  u32, // how many spawns so far this run
	run_distance: f32, // how far the world has scrolled since the run started
	next_spawn:   f32, // the run distance at which the next mine appears
	reach_key:    f32, // furthest right edge of any spawned mine, as (spawn distance + width)
	lane:         f32, // height of the guaranteed path at the spawn edge
	intensity:    f32, // 0..1 across both ramps; scales blast radius and mine size
	density:      f32, // 0..1 progress through the density ramp
}

minefield_init :: proc(s: ^State) {
	s.speed = SPEED_START
	s.lane = 0.5
}

// Reset the field for a run on this seed.
minefield_start :: proc(s: ^State, seed: u64) {
	s.seed = seed
	s.spawn_index = 0
	s.run_distance = 0
	s.next_spawn = FIRST_MINE_DISTANCE
	s.reach_key = -1e9
	s.lane = 0.5
}

// A generator seed for one spawn: splitmix64 of (seed, index), so nearby
// indices give unrelated streams.
spawn_seed :: proc(seed: u64, index: u32) -> u64 {
	z := seed + (u64(index) + 1) * 0x9E3779B97F4A7C15
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

smoothstep :: proc(x: f32) -> f32 {
	t := clamp(x, 0, 1)
	return t * t * (3 - 2 * t)
}

ease_out_quad :: proc(x: f32) -> f32 {
	t := clamp(x, 0, 1)
	return 1 - (1 - t) * (1 - t)
}

Difficulty :: struct {
	speed, gap, intensity, density: f32,
}

// Stage 1, then stage 2, at t seconds into a run.
difficulty_at :: proc(t: f32) -> Difficulty {
	d := ease_out_quad(t / DENSITY_RAMP_SECONDS)
	v := smoothstep((t - DENSITY_RAMP_SECONDS) / SPEED_RAMP_SECONDS)
	return {
		speed     = math.lerp(f32(SPEED_START), f32(SPEED_MAX), v),
		gap       = math.lerp(f32(GAP_START), f32(GAP_MIN), d),
		intensity = (d + v) / 2,
		density   = d,
	}
}

// The scroll speed and blast size follow the clock, frame by frame.
difficulty_update :: proc(s: ^State) {
	diff := difficulty_at(s.run_time)
	s.speed, s.intensity, s.density = diff.speed, diff.intensity, diff.density
}

// How far the world has scrolled t seconds into a run: the integral of the
// speed ramp (the integral of smoothstep on 0..u is u^3 - u^4/2).
ramp_distance :: proc(t: f64) -> f64 {
	d := SPEED_START * min(t, DENSITY_RAMP_SECONDS)
	if t > DENSITY_RAMP_SECONDS {
		u := min((t - DENSITY_RAMP_SECONDS) / SPEED_RAMP_SECONDS, 1)
		d += SPEED_RAMP_SECONDS * (SPEED_START * u + (SPEED_MAX - SPEED_START) * (u * u * u - u * u * u * u / 2))
	}
	if t > DENSITY_RAMP_SECONDS + SPEED_RAMP_SECONDS {
		d += SPEED_MAX * (t - DENSITY_RAMP_SECONDS - SPEED_RAMP_SECONDS)
	}
	return d
}

// The inverse: seconds into a run at which the world has scrolled d. Found by
// bisection (speed never drops below SPEED_START, so t <= d / SPEED_START).
ramp_time_at :: proc(d: f32) -> f32 {
	lo, hi := f64(0), f64(d) / SPEED_START
	for _ in 0 ..< 48 {
		mid := (lo + hi) / 2
		if ramp_distance(mid) < f64(d) do lo = mid
		else do hi = mid
	}
	return f32((lo + hi) / 2)
}

ball_half_w :: proc(s: ^State) -> f32 { return ball_half_h(s) / s.aspect }

minefield_update :: proc(s: ^State, wdt: f32) {
	// Scroll. Mines live in screen space and slide left as the world scrolls.
	for &m in s.mines {
		if !m.alive do continue
		m.x -= s.speed * wdt
		if m.x < -m.half / s.aspect - 0.05 do m.alive = false
	}

	if s.phase != .Playing do return

	for s.run_distance >= s.next_spawn do spawn_next(s)

	// Score and collide.
	bx := BALL_X * s.aspect
	by := ball_y(s)
	bh := ball_half_h(s)
	for &m, i in s.mines {
		if !m.alive do continue
		mx := m.x * s.aspect
		if !m.scored && mx + m.half < bx - bh {
			m.scored = true
			s.score += 1
			s.score_pop = 1
			if m.near {
				s.near_misses += 1
				play_haptic(s, .Near_Miss, 0.8)
				log.infof("near miss %d", s.near_misses) // in Xcode's console
			}
		}
		// Square against square.
		hit := m.half * HIT_FORGIVE
		if !m.scored && abs(mx - bx) < bh + hit {
			gap := abs(m.y - by) - (bh + hit)
			if gap >= 0 && gap < NEAR_MISS * bh do m.near = true
		}
		if !m.lit && s.invulnerable <= 0 && abs(mx - bx) < bh + hit && abs(m.y - by) < bh + hit {
			if ball_hit(s, i) do return
		}
	}
}

// The next spawn, at run distance s.next_spawn. Everything that shapes later
// spawns (the next gap, the lane, the size) is drawn first, from this spawn's
// own generator; the personal parts (aim, pickups) come last.
spawn_next :: proc(s: ^State) {
	at := s.next_spawn
	index := s.spawn_index
	s.spawn_index += 1

	state := rand.create(spawn_seed(s.seed, index))
	context.random_generator = rand.default_random_generator(&state)

	t := ramp_time_at(at)
	diff := difficulty_at(t)
	s.next_spawn = at + diff.gap * rand.float32_range(1 - GAP_JITTER, 1 + GAP_JITTER)
	if m := spawn_mine(s, index, at, diff); m != nil do maybe_spawn_pickup(s, m, t)
}

// SIZE_SKEW is 2.5: u^2.5 without pow, so every platform gets the same bits.
skew :: proc(u: f32) -> f32 {
	#assert(SIZE_SKEW == 2.5)
	return u * u * math.sqrt(u)
}

spawn_mine :: proc(s: ^State, index: u32, at: f32, diff: Difficulty) -> ^Mine {
	size_max := math.lerp(f32(SIZE_MAX_START), f32(SIZE_MAX_END), diff.intensity)
	size := 1 + (size_max - 1) * skew(rand.float32())
	half := MINE_R * shorter(s) * size

	// Hold the lane while the new mine would overlap an older one in x: the
	// ball must then be clear of both at once. Every mine ever spawned counts,
	// even ones you blew up, so your play can't change the lane.
	overlaps := s.reach_key - at + 2 * ball_half_w(s) >= 0

	// Move the lane by at most what a player can follow before the next mine.
	prev := s.lane
	if !overlaps && rand.float32() >= LANE_HOLD {
		seconds := diff.gap / max(diff.speed, 0.01)
		max_dy := LANE_VSPEED * seconds
		s.lane += rand.float32_range(-max_dy, max_dy)
		// Bounce off the edges rather than sticking to them.
		lo, hi := center_min(), center_max()
		if s.lane < lo do s.lane = lo + (lo - s.lane)
		if s.lane > hi do s.lane = hi - (s.lane - hi)
		s.lane = clamp(s.lane, lo, hi)
	}

	// Place it; if a big one won't fit beside the lane, try a 1x one.
	y, ok := place_mine(s, prev, half, diff.density)
	if !ok {
		size = 1
		half = MINE_R * shorter(s)
		y, ok = place_mine(s, prev, half, diff.density)
		if !ok do return nil // the band fills the screen (tiny window); skip this one
	}
	s.reach_key = max(s.reach_key, at + 2 * half / s.aspect)

	slot: ^Mine
	for &m in s.mines {
		if !m.alive { slot = &m; break }
	}
	if slot == nil do return nil

	slot^ = {
		// Just off the right edge at distance `at`; the frame may have
		// scrolled a little past it.
		x     = 1 + half / s.aspect - (s.run_distance - at),
		y     = y,
		half  = half,
		size  = size,
		alive = true,
		lane  = s.lane,
		index = index,
		born  = at,
	}
	return slot
}

// A height for a mine of this size that keeps clear of the band the ball
// sweeps while following the lane from prev to s.lane.
place_mine :: proc(s: ^State, prev, half, density: f32) -> (y: f32, ok: bool) {
	half_band := AMPLITUDE + ball_half_h(s) + half + LANE_MARGIN
	keep_lo := min(prev, s.lane) - half_band
	keep_hi := max(prev, s.lane) + half_band

	// Uniform over what's left: [half, keep_lo] ∪ [keep_hi, 1 - half].
	below := max(keep_lo - half, 0)
	above := max((1 - half) - keep_hi, 0)
	total := below + above
	if total <= 0.001 do return 0, false
	u := rand.float32() * total
	y = u < below ? half + u : keep_hi + (u - below)

	// Or aim it at the ball, if that doesn't block the lane. This is the one
	// personal part of the field: it aims at your ball, not someone else's.
	if rand.float32() < math.lerp(f32(AIM_START), f32(AIM_END), density) {
		aim := s.center + rand.float32_range(-AIM_SPREAD, AIM_SPREAD) * AMPLITUDE
		aim = clamp(aim, half, 1 - half)
		if aim < keep_lo || aim > keep_hi do y = aim
	}
	return y, true
}
