/*
Rendering. Everything in the world is drawn with a shake offset; the HUD is
not, so the score stays readable mid-explosion.

Text uses SDL_RenderDebugText (SDL 3.2+): a built-in 8x8 pixel font, scaled
up with SDL_SetRenderScale. Its chunky look matches the square sineball.
*/
package game

import "core:c"
import "core:fmt"
import "core:math"
import sdl "vendor:sdl3"

HUD_TEXT_HEIGHT :: 0.030 // score digit height, as a fraction of screen height
HUD_MARGIN      :: 0.025 // gap from the safe-area edge, as a fraction of the shorter side

// A filled square centred on (x, y), in pixels.
square :: proc(r: ^sdl.Renderer, x, y, half: f32) {
	rect := sdl.FRect{x - half, y - half, half * 2, half * 2}
	sdl.RenderFillRect(r, &rect)
}

CIRCLE_SEGMENTS :: 24

fill_circle :: proc(r: ^sdl.Renderer, cx, cy, radius: f32, col: sdl.FColor) {
	verts: [CIRCLE_SEGMENTS * 3]sdl.Vertex
	for i in 0 ..< CIRCLE_SEGMENTS {
		a0 := f32(i) / CIRCLE_SEGMENTS * math.TAU
		a1 := f32(i + 1) / CIRCLE_SEGMENTS * math.TAU
		verts[i * 3 + 0] = {position = {cx, cy}, color = col}
		verts[i * 3 + 1] = {position = {cx + math.cos(a0) * radius, cy + math.sin(a0) * radius}, color = col}
		verts[i * 3 + 2] = {position = {cx + math.cos(a1) * radius, cy + math.sin(a1) * radius}, color = col}
	}
	sdl.RenderGeometry(r, nil, &verts[0], len(verts), nil, 0)
}

RING_SEGMENTS :: 40

ring :: proc(r: ^sdl.Renderer, cx, cy, inner, outer: f32, col: sdl.FColor) {
	verts: [RING_SEGMENTS * 6]sdl.Vertex
	for i in 0 ..< RING_SEGMENTS {
		a0 := f32(i) / RING_SEGMENTS * math.TAU
		a1 := f32(i + 1) / RING_SEGMENTS * math.TAU
		c0, s0 := math.cos(a0), math.sin(a0)
		c1, s1 := math.cos(a1), math.sin(a1)
		i0 := sdl.FPoint{cx + c0 * inner, cy + s0 * inner}
		o0 := sdl.FPoint{cx + c0 * outer, cy + s0 * outer}
		i1 := sdl.FPoint{cx + c1 * inner, cy + s1 * inner}
		o1 := sdl.FPoint{cx + c1 * outer, cy + s1 * outer}
		v := verts[i * 6:]
		v[0] = {position = i0, color = col}
		v[1] = {position = o0, color = col}
		v[2] = {position = o1, color = col}
		v[3] = {position = i0, color = col}
		v[4] = {position = o1, color = col}
		v[5] = {position = i1, color = col}
	}
	sdl.RenderGeometry(r, nil, &verts[0], len(verts), nil, 0)
}

// Spark colour by remaining life: white-hot, yellow, orange, then dull red.
heat :: proc(life: f32, alpha: f32) -> sdl.FColor {
	t := clamp(life, 0, 1)
	switch {
	case t > 0.75: return {1, 1, 0.85, alpha}
	case t > 0.5:  return {1, 0.85, 0.3, alpha}
	case t > 0.25: return {1, 0.45, 0.1, alpha}
	}
	return {0.75, 0.12, 0.08, alpha}
}

draw :: proc(s: ^State, r: ^sdl.Renderer) {
	w, h: c.int
	_ = sdl.GetRenderOutputSize(r, &w, &h)
	fw, fh := f32(w), f32(h)
	if w > 0 && h > 0 do s.aspect = fw / fh
	ox, oy := shake_offset(s, fh)

	sdl.SetRenderDrawBlendMode(r, sdl.BLENDMODE_BLEND)
	sdl.SetRenderDrawColorFloat(r, 0.04, 0.05, 0.12, 1)
	sdl.RenderClear(r)

	// Center line.
	when SHOW_CENTER {
		if s.phase == .Playing {
			cy := s.center * fh + oy
			sdl.SetRenderDrawColorFloat(r, 0.9, 0.15, 0.15, 1)
			sdl.RenderLine(r, 0, cy, fw, cy)
		}
	}

	half := ball_half_h(s) * fh

	// Shadows, oldest (smallest, faintest) first so newer ones draw on top.
	// After a hit they fade out with the world.
	trail_alpha: f32 = s.phase == .Playing ? 1 : max(1 - s.dead_time * 2, 0)
	for i := s.trail_len - 1; i >= 0 && trail_alpha > 0; i -= 1 {
		idx := (s.trail_head - 1 - i + SHADOW_COUNT) % SHADOW_COUNT
		sample := s.trail[idx]
		x := BALL_X - (s.distance - sample.distance)
		if x < -0.1 do continue
		step := f32(i + 1)
		alpha := 0.6 * math.pow(SHADOW_FADE, step) * trail_alpha
		sdl.SetRenderDrawColorFloat(r, 1, 1, 1, alpha)
		square(r, x * fw + ox, sample.y * fh + oy, half * math.pow(SHADOW_SHRINK, step))
	}

	draw_mines(s, r, fw, fh, ox, oy)
	draw_explosions(s, r, fw, fh, ox, oy)

	// The sineball.
	if s.phase == .Playing {
		sdl.SetRenderDrawColorFloat(r, 1, 1, 1, 1)
		square(r, BALL_X * fw + ox, ball_y(s) * fh + oy, half)
	}

	// Flash.
	if s.flash > 0 {
		sdl.SetRenderDrawColorFloat(r, 1, 0.95, 0.85, s.flash * 0.7)
		sdl.RenderFillRect(r, nil)
	}

	draw_hud(s, r, fw, fh)
	sdl.RenderPresent(r)
}

draw_mines :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32) {
	rad := mine_r_h(s) * fh
	t := f32(s.fx_time)
	for m in s.mines {
		if !m.alive do continue
		x, y := m.x * fw + ox, m.y * fh + oy
		// Four stubby spikes, then the body, then a blinking core.
		sdl.SetRenderDrawColorFloat(r, 0.55, 0.1, 0.12, 1)
		spike := rad * 0.28
		square(r, x - rad, y, spike)
		square(r, x + rad, y, spike)
		square(r, x, y - rad, spike)
		square(r, x, y + rad, spike)
		fill_circle(r, x, y, rad, {0.55, 0.1, 0.12, 1})
		fill_circle(r, x, y, rad * 0.78, {0.82, 0.2, 0.16, 1})
		pulse := 0.5 + 0.5 * math.sin(t * 6 + m.blink)
		fill_circle(r, x, y, rad * 0.3, {1, 0.55 + 0.4 * pulse, 0.3 + 0.5 * pulse, 1})
	}
}

draw_explosions :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32) {
	// Additive blending: overlapping fire gets brighter, like real light.
	sdl.SetRenderDrawBlendMode(r, sdl.BLENDMODE_ADD)
	defer sdl.SetRenderDrawBlendMode(r, sdl.BLENDMODE_BLEND)

	for e in s.explosions {
		if !e.active || e.age < 0 do continue
		x, y := e.x * fw + ox, e.y * fh + oy
		life := e.age / BLAST_LIFE
		fade := 1 - life

		// Hot core: big and white at first, shrinking.
		core := e.radius * fh * 0.55 * (1 - ease_out(e.age / (BLAST_LIFE * 0.6)))
		if core > 0 {
			fill_circle(r, x, y, core, {1, 0.75, 0.4, 0.6 * fade})
			fill_circle(r, x, y, core * 0.6, {1, 1, 0.9, 0.8 * fade})
		}

		// Shockwave ring: races out to the blast radius, thinning as it goes.
		// It shows exactly how far the blast reaches, so chains read clearly.
		reach := e.radius * fh * ease_out(e.age / BLAST_GROW)
		thick := max(e.radius * fh * 0.18 * fade, 1.5)
		ring(r, x, y, max(reach - thick, 0), reach, {1, 0.6, 0.3, 0.75 * fade})
	}

	for p in s.particles {
		if p.life <= 0 do continue
		t := p.life / p.max
		size := p.size * fh * (0.4 + 0.6 * t)
		if p.white {
			sdl.SetRenderDrawColorFloat(r, 1, 1, 1, t)
		} else {
			col := heat(t, 0.4 + 0.6 * t)
			sdl.SetRenderDrawColorFloat(r, col.r, col.g, col.b, col.a)
		}
		square(r, p.x * fw + ox, p.y * fh + oy, size)
	}
}

// The safe area in pixels: the part of the screen not under the notch,
// Dynamic Island, rounded corners, or home indicator.
safe_area :: proc(r: ^sdl.Renderer, fw, fh: f32) -> (x, y, w, h: f32) {
	x, y, w, h = 0, 0, fw, fh
	win := sdl.GetRenderWindow(r)
	if win == nil do return
	ww, wh: c.int
	rect: sdl.Rect
	if !sdl.GetWindowSize(win, &ww, &wh) || ww <= 0 || wh <= 0 do return
	if !sdl.GetWindowSafeArea(win, &rect) do return
	// The safe area is in window points; the renderer draws in pixels.
	sx, sy := fw / f32(ww), fh / f32(wh)
	return f32(rect.x) * sx, f32(rect.y) * sy, f32(rect.w) * sx, f32(rect.h) * sy
}

// Draws text at pixel (x, y) with the debug font scaled to `scale` pixels per
// font pixel, with a drop shadow. Returns the width drawn.
text :: proc(r: ^sdl.Renderer, x, y, scale: f32, str: string, col: [3]f32, alpha: f32 = 1) -> f32 {
	cstr := fmt.ctprint(str) // temp allocator; freed every frame in app_iterate
	sdl.SetRenderScale(r, scale, scale)
	shadow := max(1, scale * 0.25) / scale
	sdl.SetRenderDrawColorFloat(r, 0, 0, 0, 0.6 * alpha)
	sdl.RenderDebugText(r, x / scale + shadow, y / scale + shadow, cstr)
	sdl.SetRenderDrawColorFloat(r, col.r, col.g, col.b, alpha)
	sdl.RenderDebugText(r, x / scale, y / scale, cstr)
	sdl.SetRenderScale(r, 1, 1)
	return f32(len(str)) * sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE * scale
}

text_width :: proc(str: string, scale: f32) -> f32 {
	return f32(len(str)) * sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE * scale
}

// Scale that makes the font `height_frac` of the screen tall, snapped to whole
// pixels so the font stays crisp.
font_scale :: proc(fh, height_frac: f32) -> f32 {
	return max(math.round(fh * height_frac / sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE), 1)
}

draw_hud :: proc(s: ^State, r: ^sdl.Renderer, fw, fh: f32) {
	sx, sy, _, _ := safe_area(r, fw, fh)
	margin := HUD_MARGIN * min(fw, fh)

	// Score, top-left: the right thumb steers, so the left side stays visible.
	// It bumps up for a moment on every point.
	base := font_scale(fh, HUD_TEXT_HEIGHT)
	scale := math.round(base * (1 + 0.3 * s.score_pop))
	label := fmt.tprintf("%d", s.score + s.chain)
	text(r, sx + margin, sy + margin, scale, label, {1, 1, 1})

	if s.phase != .Dead do return

	// Game over card, centered, fading in once the blast has had its moment.
	appear := clamp((s.dead_time - 0.5) / 0.3, 0, 1)
	if appear <= 0 do return

	sdl.SetRenderDrawColorFloat(r, 0.02, 0.02, 0.06, 0.55 * appear)
	sdl.RenderFillRect(r, nil)

	big := font_scale(fh, 0.05)
	mid := font_scale(fh, 0.028)
	small := font_scale(fh, 0.02)
	line := f32(sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE)

	cx := fw / 2
	y := fh * 0.36
	centered :: proc(r: ^sdl.Renderer, cx, y, scale: f32, str: string, col: [3]f32, alpha: f32) {
		text(r, cx - text_width(str, scale) / 2, y, scale, str, col, alpha)
	}

	centered(r, cx, y, big, "BOOM", {1, 0.55, 0.25}, appear)
	y += big * line * 1.8

	centered(r, cx, y, mid, fmt.tprintf("SCORE %d", s.score + s.chain), {1, 1, 1}, appear)
	y += mid * line * 1.6
	if s.chain > 0 {
		centered(r, cx, y, small, fmt.tprintf("%d PASSED  +%d CHAIN", s.score, s.chain), {1, 0.8, 0.4}, appear)
		y += small * line * 1.8
	}
	if s.prev_best > 0 && s.best > s.prev_best {
		centered(r, cx, y, small, "NEW BEST", {1, 0.9, 0.3}, appear)
	} else {
		centered(r, cx, y, small, fmt.tprintf("BEST %d", s.best), {0.7, 0.75, 0.9}, appear)
	}

	if s.dead_time >= RESTART_DELAY {
		blink := 0.55 + 0.45 * math.sin(f32(s.fx_time) * 5)
		centered(r, cx, fh * 0.64, mid, "TAP TO RETRY", {1, 1, 1}, blink * appear)
	}
}
