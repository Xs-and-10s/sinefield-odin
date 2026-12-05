/*
Platform-agnostic game state. Knows about touches and time, and draws with
the SDL renderer. It never touches windows, events, or app lifecycle; that
lives in the `sinefield` package one level up.

The sineball sits at a fixed x and bobs up and down on a sine wave around a
horizontal center line. A finger pulls the center line to its height: a quick
lerp on touch, then it follows while you drag. The sineball navigates through
the minefield: mines scroll in from the right, and each one it passes scores a
point. Touch a mine and both explode, along with any mines the blast reaches.

Files in this package:

	game.odin       state, input, the per-frame update
	minefield.odin  difficulty ramp, fair mine spawning, scoring, collisions
	fx.odin         explosions, chain reactions, particles, shake, hit-stop
	draw.odin       rendering and the HUD

Positions are normalized: x in screen widths and y in screen heights (0..1,
like SDL touch coordinates). Sizes and distances that must look round or be
compared across axes (collisions, blast radii) are in "height units", where
x is first multiplied by the aspect ratio (width / height).
*/
package game

import "core:math"

MAX_TOUCHES :: 10

// Movement tuning. Distances are fractions of the screen height (y) or width (x).
BALL_X          :: 0.35  // ball's fixed horizontal position; left of center so you see more of what's coming
AMPLITUDE       :: 0.08  // how far the ball swings above and below the line
FREQUENCY_HZ    :: 0.75  // full up-and-down cycles per second
CENTER_LERP     :: 18.0  // how fast the line chases the finger (1/s); higher is snappier
BALL_HALF       :: 0.015 // half the square's side, as a fraction of the shorter screen side
SHADOW_COUNT    :: 14    // shadow copies behind the ball
SHADOW_INTERVAL :: 0.07  // seconds between shadows
SHADOW_SHRINK   :: 0.88  // each shadow's size relative to the one before it
SHADOW_FADE     :: 0.80  // each shadow's opacity relative to the one before it
SHOW_CENTER     :: true  // the red center line; turn off once movement feels right

// A finger on screen, normalized to 0..1.
Touch :: struct {
	id:     u64,
	pos:    [2]f32,
	active: bool,
	order:  u64, // when it went down; the newest finger steers
}

Trail_Sample :: struct {
	distance: f32, // how far the world had scrolled when this was recorded
	y:        f32,
}

Phase :: enum {
	Playing,
	Dead, // the explosion plays out, then "tap to retry"
}

State :: struct {
	time:       f64, // game time; stops during hit-stop
	fx_time:    f64, // real time; drives screen shake and blinking
	touches:    [MAX_TOUCHES]Touch,
	next_order: u64,
	aspect:     f32, // width / height, refreshed every draw

	center:        f32, // current center line height, 0..1
	center_target: f32, // where it is heading
	initialized:   bool,

	trail:       [SHADOW_COUNT]Trail_Sample, // ring buffer of past ball heights
	trail_head:  int,
	trail_len:   int,
	next_shadow: f64, // time the next shadow is recorded

	phase:     Phase,
	run_time:  f32, // seconds alive this run; drives difficulty
	dead_time: f32, // seconds since the ball exploded
	distance:  f32, // how far the world has scrolled, in screen widths
	speed:     f32, // scroll speed, screen widths per second
	score:     int, // mines passed
	chain:     int, // mines destroyed by chain reaction after the hit
	best:      int,
	prev_best: int, // best before this run, to spot a new record

	using field: Minefield,
	using fx:    Fx,
}

touch_down :: proc(s: ^State, id: u64, x, y: f32) {
	if s.phase == .Dead && s.dead_time >= RESTART_DELAY {
		restart(s)
	}
	for &t in s.touches {
		if !t.active {
			s.next_order += 1
			t = {id = id, pos = {x, y}, active = true, order = s.next_order}
			return
		}
	}
}

touch_move :: proc(s: ^State, id: u64, x, y: f32) {
	for &t in s.touches {
		if t.active && t.id == id {
			t.pos = {x, y}
			return
		}
	}
}

touch_up :: proc(s: ^State, id: u64) {
	for &t in s.touches {
		if t.active && t.id == id {
			t.active = false
			return
		}
	}
}

// Drop every touch, e.g. when the window loses focus or the app goes to the
// background, so a missed "up" event can't leave a finger stuck down.
clear_touches :: proc(s: ^State) {
	for &t in s.touches do t.active = false
}

// The newest finger that is still down, if any.
steering_touch :: proc(s: ^State) -> (pos: [2]f32, ok: bool) {
	best: u64
	for t in s.touches {
		if t.active && t.order > best {
			best = t.order
			pos = t.pos
			ok = true
		}
	}
	return
}

// The line may not go so high or low that the ball's swing leaves the screen.
center_min :: proc() -> f32 { return AMPLITUDE + 2 * BALL_HALF }
center_max :: proc() -> f32 { return 1 - AMPLITUDE - 2 * BALL_HALF }

ball_y :: proc(s: ^State) -> f32 {
	return s.center + AMPLITUDE * math.sin(f32(s.time) * FREQUENCY_HZ * math.TAU)
}

// The shorter screen side, in height units. Sprite sizes scale with it so the
// ball and mines look the same in portrait and landscape.
shorter :: proc(s: ^State) -> f32 { return min(s.aspect, 1) }

ball_half_h :: proc(s: ^State) -> f32 { return BALL_HALF * shorter(s) }

// Start a fresh run, keeping fingers, the best score, and the screen shape.
restart :: proc(s: ^State) {
	keep_touches, keep_order := s.touches, s.next_order
	keep_best, keep_aspect := s.best, s.aspect
	keep_fx_time := s.fx_time
	s^ = {}
	s.touches, s.next_order = keep_touches, keep_order
	s.best, s.aspect = keep_best, keep_aspect
	s.fx_time = keep_fx_time
}

update :: proc(s: ^State, dt: f64) {
	if !s.initialized {
		s.center, s.center_target = 0.5, 0.5
		if s.aspect == 0 do s.aspect = 393.0 / 852.0 // until the first draw tells us
		minefield_init(s)
		s.initialized = true
	}
	s.fx_time += dt
	fx_update_realtime(s, f32(dt))

	// Hit-stop: the whole world freezes for a few frames on impact.
	if s.hitstop > 0 {
		s.hitstop -= f32(dt)
		return
	}
	wdt := f32(dt) * time_scale(s) // world dt, slowed briefly after impact
	s.time += f64(wdt)

	if s.phase == .Playing {
		if pos, ok := steering_touch(s); ok {
			s.center_target = clamp(pos.y, center_min(), center_max())
		}
	}

	// Frame-rate independent exponential lerp: the same feel at 60 or 120 Hz.
	k := 1 - math.exp(-CENTER_LERP * wdt)
	s.center += (s.center_target - s.center) * k

	switch s.phase {
	case .Playing:
		s.run_time += wdt
		difficulty_update(s)
	case .Dead:
		s.dead_time += f32(dt)
		s.speed *= math.exp(-DEATH_BRAKE * wdt) // the world coasts to a stop
	}
	s.distance += s.speed * wdt

	minefield_update(s, wdt)
	fx_update(s, wdt)

	// Drop a shadow at fixed time steps, so spacing doesn't depend on frame rate.
	if s.phase == .Playing && s.time >= s.next_shadow {
		s.trail[s.trail_head] = {distance = s.distance, y = ball_y(s)}
		s.trail_head = (s.trail_head + 1) % SHADOW_COUNT
		s.trail_len = min(s.trail_len + 1, SHADOW_COUNT)
		s.next_shadow = s.time + SHADOW_INTERVAL
	}
}
