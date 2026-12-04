/*
Platform-agnostic game state. Knows about touches and time, and draws with
the SDL renderer. It never touches windows, events, or app lifecycle; that
lives in the `sinefield` package one level up.
*/
package game

import "core:c"
import "core:math"
import sdl "vendor:sdl3"

MAX_TOUCHES :: 10

// A finger on screen. Position is normalized to 0..1 on both axes, which is
// what SDL reports, so the game stays resolution-independent.
Touch :: struct {
	id:     u64,
	pos:    [2]f32,
	active: bool,
}

State :: struct {
	time:    f64,
	touches: [MAX_TOUCHES]Touch,
}

touch_down :: proc(s: ^State, id: u64, x, y: f32) {
	for &t in s.touches {
		if !t.active {
			t = {id = id, pos = {x, y}, active = true}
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

update :: proc(s: ^State, dt: f64) {
	s.time += dt
}

draw :: proc(s: ^State, r: ^sdl.Renderer) {
	w, h: c.int
	sdl.GetRenderOutputSize(r, &w, &h)
	fw, fh := f32(w), f32(h)
	t := f32(s.time)

	// Clear: a slowly breathing dark blue.
	sdl.SetRenderDrawColorFloat(r, 0.04, 0.05 + 0.03 * math.sin(t * 0.5), 0.12, 1)
	sdl.RenderClear(r)

	// One sine wave across the screen. Each touch bends it toward the finger.
	SAMPLES :: 160
	pts: [SAMPLES]sdl.FPoint
	amp := fh * 0.08
	for &p, i in pts {
		fx := f32(i) / f32(SAMPLES - 1)
		y := 0.5 + (amp / fh) * math.sin(fx * 2 * math.TAU + t * 2)
		for touch in s.touches {
			if !touch.active do continue
			d := fx - touch.pos.x
			pull := math.exp(-d * d * 60) // gaussian falloff around the finger
			y += (touch.pos.y - y) * pull
		}
		p = {fx * fw, y * fh}
	}
	sdl.SetRenderDrawColorFloat(r, 0.45, 0.85, 1, 1)
	sdl.RenderLines(r, raw_data(pts[:]), SAMPLES)

	// A square under each finger.
	size := f32(min(w, h)) * 0.1
	sdl.SetRenderDrawColorFloat(r, 1, 0.55, 0.3, 1)
	for touch in s.touches {
		if !touch.active do continue
		rect := sdl.FRect{touch.pos.x * fw - size / 2, touch.pos.y * fh - size / 2, size, size}
		sdl.RenderFillRect(r, &rect)
	}

	sdl.RenderPresent(r)
}
