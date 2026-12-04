/*
Platform-agnostic game state. Knows about touches and time, and draws with
the SDL renderer. It never touches windows, events, or app lifecycle; that
lives in the `sinefield` package one level up.

The sineball sits at a fixed x and bobs up and down on a sine wave around a
horizontal center line. A finger pulls the center line to its height: a quick
lerp on touch, then it follows while you drag. The ball's past positions
scroll left as a trail, which draws the wave it is riding.

Positions are normalized (0..1 on both axes, like SDL touch coordinates) and
only turned into pixels when drawing, so the game ignores screen size.
*/
package game

import "core:c"
import "core:math"
import sdl "vendor:sdl3"

MAX_TOUCHES :: 10

// Tuning. All distances are fractions of the screen height (y) or width (x).
BALL_X          :: 0.5   // ball's fixed horizontal position
AMPLITUDE       :: 0.08  // how far the ball swings above and below the line
FREQUENCY_HZ    :: 0.75  // full up-and-down cycles per second
CENTER_LERP     :: 18.0  // how fast the line chases the finger (1/s); higher is snappier
TRAIL_SPEED     :: 0.35  // how fast the trail scrolls left, in screen widths per second
TRAIL_SAMPLES   :: 512
BALL_RADIUS     :: 0.03  // fraction of the shorter screen side
SHOW_CENTER     :: true  // the red center line; turn off once movement feels right

// A finger on screen, normalized to 0..1.
Touch :: struct {
	id:     u64,
	pos:    [2]f32,
	active: bool,
	order:  u64, // when it went down; the newest finger steers
}

Trail_Sample :: struct {
	time: f64,
	y:    f32,
}

State :: struct {
	time:     f64,
	touches:  [MAX_TOUCHES]Touch,
	next_order: u64,

	center:        f32, // current center line height, 0..1
	center_target: f32, // where it is heading
	initialized:   bool,

	trail:      [TRAIL_SAMPLES]Trail_Sample, // ring buffer of past ball heights
	trail_head: int,
	trail_len:  int,
}

touch_down :: proc(s: ^State, id: u64, x, y: f32) {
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
center_min :: proc() -> f32 { return AMPLITUDE + BALL_RADIUS }
center_max :: proc() -> f32 { return 1 - AMPLITUDE - BALL_RADIUS }

ball_y :: proc(s: ^State) -> f32 {
	return s.center + AMPLITUDE * math.sin(f32(s.time) * FREQUENCY_HZ * math.TAU)
}

update :: proc(s: ^State, dt: f64) {
	if !s.initialized {
		s.center, s.center_target = 0.5, 0.5
		s.initialized = true
	}
	s.time += dt

	if pos, ok := steering_touch(s); ok {
		s.center_target = clamp(pos.y, center_min(), center_max())
	}

	// Frame-rate independent exponential lerp: the same feel at 60 or 120 Hz.
	k := 1 - math.exp(-CENTER_LERP * f32(dt))
	s.center += (s.center_target - s.center) * k

	// Record where the ball is now for the trail.
	s.trail[s.trail_head] = {time = s.time, y = ball_y(s)}
	s.trail_head = (s.trail_head + 1) % TRAIL_SAMPLES
	s.trail_len = min(s.trail_len + 1, TRAIL_SAMPLES)
}

draw :: proc(s: ^State, r: ^sdl.Renderer) {
	w, h: c.int
	_ = sdl.GetRenderOutputSize(r, &w, &h)
	fw, fh := f32(w), f32(h)

	sdl.SetRenderDrawColorFloat(r, 0.04, 0.05, 0.12, 1)
	sdl.RenderClear(r)

	// Center line.
	when SHOW_CENTER {
		cy := s.center * fh
		sdl.SetRenderDrawColorFloat(r, 0.9, 0.15, 0.15, 1)
		sdl.RenderLine(r, 0, cy, fw, cy)
	}

	// Trail, newest first, scrolling left from the ball.
	pts: [TRAIL_SAMPLES]sdl.FPoint
	n := 0
	for i in 0 ..< s.trail_len {
		idx := (s.trail_head - 1 - i + TRAIL_SAMPLES) % TRAIL_SAMPLES
		sample := s.trail[idx]
		x := BALL_X - f32(s.time - sample.time) * TRAIL_SPEED
		pts[n] = {x * fw, sample.y * fh}
		n += 1
		if x < 0 do break
	}
	if n >= 2 {
		sdl.SetRenderDrawColorFloat(r, 0.45, 0.85, 1, 1)
		sdl.RenderLines(r, raw_data(pts[:]), c.int(n))
	}

	// The ball: a filled circle made of one horizontal span per pixel row.
	radius := BALL_RADIUS * f32(min(w, h))
	bx, by := BALL_X * fw, ball_y(s) * fh
	MAX_ROWS :: 512
	rows: [MAX_ROWS]sdl.FRect
	count := 0
	rr := int(radius)
	for dy in -rr ..= rr {
		if count == MAX_ROWS do break
		half := math.sqrt(max(radius * radius - f32(dy * dy), 0))
		rows[count] = {bx - half, by + f32(dy), half * 2, 1}
		count += 1
	}
	sdl.SetRenderDrawColorFloat(r, 1, 0.55, 0.3, 1)
	sdl.RenderFillRects(r, raw_data(rows[:]), c.int(count))

	sdl.RenderPresent(r)
}
