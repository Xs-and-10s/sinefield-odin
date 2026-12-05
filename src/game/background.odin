/*
Parallax space. Layers scroll at a fraction of the minefield's speed, so the
eye reads depth from how fast each moves:

	stars      0.04x  tiny, twinkling
	stardust   0.15x  small and faint
	far mines  0.40x  mine-shaped squares, dim, pulsing red with the real ones
	foreground 1.70x  a few huge, barely-there squares sweeping past

Everything behind the field is dimmer and smaller than a real mine, so it
never reads as a threat. The foreground layer is very faint on purpose:
anything in front of the ball must not hide a mine. FOREGROUND turns it off.

The layers are generated once from their own random sequence, so they don't
change the minefield's randomness, and they wrap around horizontally.
*/
package game

import "core:math"
import sdl "vendor:sdl3"

FOREGROUND :: true

Layer :: enum {
	Stars,
	Dust,
	Far_Mines,
	Foreground,
}

Layer_Spec :: struct {
	count:     int,
	parallax:  f32,    // fraction of the field's scroll speed
	size:      [2]f32, // half size range, fraction of the shorter screen side
	alpha:     [2]f32,
	shake:     f32,    // how much screen shake reaches this layer
}

LAYERS := [Layer]Layer_Spec{
	.Stars      = {count = 70, parallax = 0.04, size = {0.0015, 0.004}, alpha = {0.25, 0.8},  shake = 0.1},
	.Dust       = {count = 45, parallax = 0.15, size = {0.002, 0.005},  alpha = {0.08, 0.22}, shake = 0.3},
	.Far_Mines  = {count = 10, parallax = 0.40, size = {0.006, 0.016},  alpha = {0.10, 0.20}, shake = 0.6},
	.Foreground = {count = 3,  parallax = 1.70, size = {0.10, 0.22},    alpha = {0.025, 0.05}, shake = 1.4},
}

MAX_BG :: 70 + 45 + 10 + 3

Bg_Item :: struct {
	layer: Layer,
	x, y:  f32, // x is the start position before scrolling, 0..1 plus margin
	half:  f32,
	alpha: f32,
	phase: f32, // for twinkling
}

Background :: struct {
	bg:       [MAX_BG]Bg_Item,
	bg_count: int,
}

// Small deterministic generator, separate from the game's.
@(private = "file")
next_rand :: proc(state: ^u32) -> f32 {
	x := state^
	x ~= x << 13
	x ~= x >> 17
	x ~= x << 5
	state^ = x
	return f32(x >> 8) / f32(1 << 24)
}

background_init :: proc(s: ^State) {
	seed: u32 = 0x5EED_F1E1
	s.bg_count = 0
	for layer in Layer {
		spec := LAYERS[layer]
		if layer == .Foreground && !FOREGROUND do continue
		for _ in 0 ..< spec.count {
			if s.bg_count >= MAX_BG do return
			s.bg[s.bg_count] = {
				layer = layer,
				x     = next_rand(&seed),
				y     = next_rand(&seed),
				half  = math.lerp(spec.size[0], spec.size[1], next_rand(&seed) * next_rand(&seed)),
				alpha = math.lerp(spec.alpha[0], spec.alpha[1], next_rand(&seed)),
				phase = next_rand(&seed) * math.TAU,
			}
			s.bg_count += 1
		}
	}
}

// Where an item is now: it scrolls left with the world and wraps. The wrap
// span includes room for the item to fully leave one side before entering
// the other.
bg_x :: proc(s: ^State, it: Bg_Item) -> f32 {
	margin := it.half * shorter(s) / s.aspect * 2 + 0.02
	span := 1 + 2 * margin
	x := it.x * span - s.distance * LAYERS[it.layer].parallax
	x = f32(math.mod(f64(x), f64(span)))
	if x < 0 do x += span
	return x - margin
}

draw_background :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32, front: bool) {
	short := min(fw, fh)
	p := mine_pulse(s)
	t := f32(s.fx_time)
	for it in s.bg[:s.bg_count] {
		if (it.layer == .Foreground) != front do continue
		spec := LAYERS[it.layer]
		x := bg_x(s, it) * fw + ox * spec.shake
		y := it.y * fh + oy * spec.shake
		half := it.half * short
		alpha := it.alpha
		switch it.layer {
		case .Stars:
			alpha *= 0.75 + 0.25 * math.sin(t * 2.3 + it.phase)
			sdl.SetRenderDrawColorFloat(r, 0.85, 0.9, 1, alpha)
		case .Dust:
			sdl.SetRenderDrawColorFloat(r, 0.7, 0.8, 1, alpha)
		case .Far_Mines:
			// Pulse red with the real mines, but dim.
			sdl.SetRenderDrawColorFloat(r, 1, 1 - 0.8 * p, 1 - 0.8 * p, alpha)
		case .Foreground:
			sdl.SetRenderDrawColorFloat(r, 0.8, 0.9, 1, alpha)
		}
		square(r, x, y, max(half, 1))
	}
}
