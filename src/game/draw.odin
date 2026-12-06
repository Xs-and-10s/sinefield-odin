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

	draw_background(s, r, fw, fh, ox, oy, false)

	// Center line.
	when SHOW_CENTER {
		if s.phase != .Dead {
			cy := s.center * fh + oy
			sdl.SetRenderDrawColorFloat(r, 0.9, 0.15, 0.15, 1)
			sdl.RenderLine(r, 0, cy, fw, cy)
		}
	}

	half := ball_half_h(s) * fh

	// Shadows, oldest (smallest, faintest) first so newer ones draw on top.
	// After a hit they fade out with the world.
	trail_alpha: f32 = s.phase != .Dead ? 1 : max(1 - s.dead_time * 2, 0)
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
	draw_pickups(s, r, fw, fh, ox, oy)
	draw_ghosts(s, r, fw, fh, ox, oy)
	draw_racers(s, r, fw, fh, ox, oy)
	draw_explosions(s, r, fw, fh, ox, oy)

	// The sineball, glowing briefly at each peak and trough so you can read
	// the wave even when your steering cancels it out.
	if s.phase != .Dead {
		bx, by := BALL_X * fw + ox, ball_y(s) * fh + oy
		if g := turn_glow(s); g > 0.01 {
			sdl.SetRenderDrawBlendMode(r, sdl.BLENDMODE_ADD)
			for layer in 1 ..= 3 {
				grow := 1 + f32(layer) * 0.7 * (0.5 + 0.5 * g)
				sdl.SetRenderDrawColorFloat(r, 0.55, 0.85, 1, g * 0.22)
				square(r, bx, by, half * grow)
			}
			sdl.SetRenderDrawBlendMode(r, sdl.BLENDMODE_BLEND)
		}
		// Blink while invulnerable after a shield pops.
		blink := s.invulnerable > 0 && math.mod(s.fx_time, 0.12) < 0.06
		if !blink {
			sdl.SetRenderDrawColorFloat(r, 1, 1, 1, 1)
			square(r, bx, by, half)
		}
		if s.shield do draw_shield(s, r, bx, by, half)
	}

	draw_background(s, r, fw, fh, ox, oy, true)

	// Flash.
	if s.flash > 0 {
		sdl.SetRenderDrawColorFloat(r, 1, 0.95, 0.85, s.flash * 0.7)
		sdl.RenderFillRect(r, nil)
	}

	draw_popups(s, r, fw, fh, ox, oy)
	draw_hud(s, r, fw, fh)
	sdl.RenderPresent(r)
}

// 0 most of the time, then a quick rise to 1 and fall back: every mine
// flashes red together.
mine_pulse :: proc(s: ^State) -> f32 {
	u := f32(math.mod(s.fx_time, PULSE_PERIOD) / PULSE_PERIOD)
	start := 1 - f32(PULSE_WIDTH)
	if u < start do return 0
	k := (u - start) / PULSE_WIDTH
	return math.sin(k * math.PI)
}

draw_mines :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32) {
	p := mine_pulse(s)
	sdl.SetRenderDrawColorFloat(r, 1, 1 - 0.88 * p, 1 - 0.88 * p, 1)
	for m in s.mines {
		if !m.alive do continue
		square(r, m.x * fw + ox, m.y * fh + oy, m.half * fh)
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

RED      :: [3]f32{1, 0.22, 0.2}
SKY_BLUE :: [3]f32{0.45, 0.8, 1}
WHITE    :: [3]f32{1, 1, 1}

centered :: proc(r: ^sdl.Renderer, cx, y, want_scale: f32, str: string, col: [3]f32, alpha: f32 = 1) {
	scale := fit(str, want_scale, cx * 2)
	text(r, cx - text_width(str, scale) / 2, y, scale, str, col, alpha)
}

// The biggest whole-pixel scale, up to `scale`, at which str fits in 88% of
// the screen width.
fit :: proc(str: string, scale, fw: f32) -> f32 {
	most := math.floor(fw * 0.88 / text_width(str, 1))
	return max(min(scale, most), 1)
}

draw_hud :: proc(s: ^State, r: ^sdl.Renderer, fw, fh: f32) {
	sx, sy, sw, _ := safe_area(r, fw, fh)
	margin := HUD_MARGIN * min(fw, fh)
	base := font_scale(fh, HUD_TEXT_HEIGHT)
	line := f32(sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE)

	// Mute toggle, top-right: the same height as the score.
	icon := base * line * 1.4
	ix, iy := sx + sw - margin - icon, sy + margin - icon * 0.2
	draw_speaker(r, ix, iy, icon, s.settings.muted)
	pad := icon * 0.5 // a generous hit area; fingertips are big
	s.mute_button = {(ix - pad) / fw, (iy - pad) / fh, (ix + icon + pad) / fw, (iy + icon + pad) / fh}

	big := font_scale(fh, 0.05)
	mid := font_scale(fh, 0.028)
	small := font_scale(fh, 0.02)
	cx := fw / 2

	switch s.phase {
	case .Ready:
		if s.settings.best > 0 && s.screen == .Main {
			text(r, sx + margin, sy + margin, small, fmt.tprintf("BEST %d", s.settings.best), SKY_BLUE)
		}
		switch s.screen {
		case .Main: draw_menu(s, r, fw, fh, mid, small, line)
		case .Race_Menu, .Code_Entry, .Lobby: draw_race_pages(s, r, fw, fh, big, mid, small, line)
		}

	case .Playing:
		// Score, top-left: the right thumb steers, so the left side stays
		// visible. It bumps up for a moment on every point.
		scale := math.round(base * (1 + 0.3 * s.score_pop))
		text(r, sx + margin, sy + margin, scale, fmt.tprintf("%d", total_score(s)), WHITE)
		if s.mode == .Daily && s.ghost_count > 0 {
			place, field := daily_place(s)
			text(r, sx + margin, sy + margin + base * line * 1.6, small,
				fmt.tprintf("%s OF %d", ordinal(place), field), SKY_BLUE)
		}
		if s.mode == .Race && s.lobby.count > 0 {
			text(r, sx + margin, sy + margin + base * line * 1.6, small,
				fmt.tprintf("%d OF %d LEFT", racers_alive(s), s.lobby.count), SKY_BLUE)
		}

	case .Dead:
		text(r, sx + margin, sy + margin, base, fmt.tprintf("%d", total_score(s)), WHITE)
		draw_game_over(s, r, fw, fh, cx, big, mid, small, line)
	}
}

// The Daily Race results: your distance, your place today, and the top runs.
draw_daily_results :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, cx, y0, mid, small, line, appear: f32) {
	y := y0
	centered(r, cx, y, mid, fmt.tprintf("%d M", meters(s.run_distance)), WHITE, appear)
	y += mid * line * 1.6
	centered(r, cx, y, small, fmt.tprintf("SCORE %d", total_score(s)), SKY_BLUE, appear * 0.8)
	y += small * line * 2

	switch s.submit_state {
	case .None, .Sending:
		centered(r, cx, y, small, "SAVING...", SKY_BLUE, appear * (0.5 + 0.5 * math.sin(f32(s.fx_time) * 8)))
	case .Failed:
		centered(r, cx, y, small, "OFFLINE: NOT SAVED", RED, appear)
	case .Saved:
		if s.board_rank > 0 {
			centered(r, cx, y, small, fmt.tprintf("%s OF %d TODAY", ordinal(s.board_rank), s.board_total), SKY_BLUE, appear)
		}
		y += small * line * 2
		for &e, i in s.board[:s.board_count] {
			name := string(e.name[:e.name_len])
			row := fmt.tprintf("%d %-14s %5d M", i + 1, name, meters(e.distance))
			col := e.me ? WHITE : GHOST_COLORS[e.color % len(GHOST_COLORS)]
			centered(r, cx, y, small, row, col, appear * (e.me ? 1 : 0.8))
			y += small * line * 1.5
		}
	}

	draw_end_buttons(s, r, fw, fh, mid, line, appear, "RETRY")
}

// RETRY (or REMATCH) and MENU, once a tap can't be a stray one from the hit.
draw_end_buttons :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, mid, line, appear: f32, retry: string) {
	if s.dead_time < RESTART_DELAY do return
	border := max(math.round(min(fw, fh) * 0.005), 2)
	shown := shown_buttons(s)
	if .Retry in shown {
		breathe := 0.5 + 0.5 * math.sin(f32(s.fx_time) * 3)
		b := menu_button_rect(s, .Retry)
		draw_button(r, b, fw, fh, border, WHITE, (0.06 + 0.06 * breathe) * appear, (0.75 + 0.25 * breathe) * appear, 0)
		button_label(r, b, fw, fh, mid, line, retry, WHITE, appear, 0)
	}
	b := menu_button_rect(s, .Back)
	draw_button(r, b, fw, fh, border, WHITE, 0.04 * appear, 0.5 * appear, 0)
	button_label(r, b, fw, fh, mid, line, "MENU", WHITE, 0.8 * appear, 0)
}

// The start screen: SOLO breathes gently to invite a tap; DAILY RACE says
// when it's connecting or offline; RACE opens the race pages (draw_race.odin).
draw_menu :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, mid, small, line: f32) {
	border := max(math.round(min(fw, fh) * 0.006), 2)
	breathe := 0.5 + 0.5 * math.sin(f32(s.fx_time) * 3)

	solo := menu_button_rect(s, .Solo)
	draw_button(r, solo, fw, fh, border, WHITE, 0.06 + 0.06 * breathe, 0.75 + 0.25 * breathe, 0)
	button_label(r, solo, fw, fh, mid, line, "SOLO", WHITE, 1, 0)

	daily := menu_button_rect(s, .Daily)
	label := "DAILY RACE"
	alpha: f32 = 1
	switch {
	case s.daily_wait > 0:
		label = "CONNECTING"
		alpha = 0.5 + 0.5 * math.sin(f32(s.fx_time) * 8)
	case s.offline > 0:
		label = "OFFLINE"
	}
	col := s.offline > 0 && s.daily_wait == 0 ? RED : SKY_BLUE
	draw_button(r, daily, fw, fh, border, col, 0.06, 0.8, 0)
	button_label(r, daily, fw, fh, mid, line, label, col, alpha, 0)

	race := menu_button_rect(s, .Race)
	draw_button(r, race, fw, fh, border, SKY_BLUE, 0.06, 0.8, 0)
	button_label(r, race, fw, fh, mid, line, "RACE", SKY_BLUE, 1, 0)

	centered(r, fw / 2, race[3] * fh + small * line * 1.2, small, "DRAG TO STEER", WHITE, 0.4)
}

// Other players' runs: translucent balls at your x, at the height they were
// when they had come this far. A ring marks where each one blew up.
draw_ghosts :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32) {
	if s.phase == .Ready do return
	half := ball_half_h(s) * fh
	fade: f32 = s.phase == .Dead ? max(1 - s.dead_time * 1.5, 0) : 1
	x := BALL_X * fw + ox
	for &g in s.ghosts[:s.ghost_count] {
		c := GHOST_COLORS[g.color]
		if g.popped == 0 {
			if fade <= 0 do continue
			y := ghost_y(&g, s.run_distance) * fh + oy
			sdl.SetRenderDrawColorFloat(r, c.r, c.g, c.b, 0.3 * fade)
			square(r, x, y, half)
			square_outline(r, x, y, half, max(half * 0.25, 2), {c.r, c.g, c.b, 0.9 * fade})
		} else if g.popped < GHOST_POP_TIME {
			t := g.popped / GHOST_POP_TIME
			y := ghost_y(&g, g.distance) * fh + oy
			// The ghost is left behind where it blew up, scrolling away.
			gx := x - (s.run_distance - g.distance) * fw
			radius := half * (1.5 + 4 * t)
			ring(r, gx, y, radius * 0.8, radius, {c.r, c.g, c.b, 0.7 * (1 - t)})
		}
	}
}

// Your place among the ghosts still racing, counting yourself: 1 = in front.
daily_place :: proc(s: ^State) -> (place, field: int) {
	place = 1
	for &g in s.ghosts[:s.ghost_count] {
		if g.distance > s.run_distance do place += 1
	}
	return place, s.ghost_count + 1
}

ordinal :: proc(n: int) -> string {
	suffix := "TH"
	if n % 100 < 11 || n % 100 > 13 {
		switch n % 10 {
		case 1: suffix = "ST"
		case 2: suffix = "ND"
		case 3: suffix = "RD"
		}
	}
	return fmt.tprintf("%d%s", n, suffix)
}

// Distance in "meters" for people: one screen width is 10 m.
meters :: proc(d: f32) -> int { return int(math.round(d * 10)) }

draw_button :: proc(r: ^sdl.Renderer, rect: [4]f32, fw, fh, border: f32, col: [3]f32, fill, edge, dx: f32) {
	x, y := rect[0] * fw + dx, rect[1] * fh
	w, h := (rect[2] - rect[0]) * fw, (rect[3] - rect[1]) * fh
	sdl.SetRenderDrawColorFloat(r, col.r, col.g, col.b, fill)
	inner := sdl.FRect{x, y, w, h}
	sdl.RenderFillRect(r, &inner)
	sdl.SetRenderDrawColorFloat(r, col.r, col.g, col.b, edge)
	sides := [4]sdl.FRect{
		{x, y, w, border},
		{x, y + h - border, w, border},
		{x, y + border, border, h - 2 * border},
		{x + w - border, y + border, border, h - 2 * border},
	}
	sdl.RenderFillRects(r, raw_data(sides[:]), len(sides))
}

button_label :: proc(r: ^sdl.Renderer, rect: [4]f32, fw, fh, want, line: f32, str: string, col: [3]f32, alpha, dx: f32) {
	w := (rect[2] - rect[0]) * fw
	scale := max(min(want, math.floor(w * 0.7 / text_width(str, 1))), 1)
	cx := (rect[0] + rect[2]) / 2 * fw + dx
	cy := (rect[1] + rect[3]) / 2 * fh
	text(r, cx - text_width(str, scale) / 2, cy - scale * line / 2, scale, str, col, alpha)
}

// BOOM slams in on impact, shaking with the screen. Then it gives way to the
// GAME OVER card.
draw_game_over :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, cx, big, mid, small, line: f32) {
	t := s.dead_time
	BOOM_IN   :: 0.12
	SWAP_AT   :: 0.9 // BOOM starts fading, the card starts appearing
	SWAP_TIME :: 0.3

	title_y := fh * 0.34
	if t < SWAP_AT + SWAP_TIME {
		punch := 1 + 0.8 * (1 - ease_out(t / BOOM_IN)) // starts big, slams down
		alpha := 1 - clamp((t - SWAP_AT) / SWAP_TIME, 0, 1)
		scale := math.round(fit("BOOM", big * 1.6, fw) * punch)
		ox, oy := shake_offset(s, fh)
		// Centered on the line where GAME OVER will appear, so one replaces the other.
		y := title_y + fit("GAME OVER", big, fw) * line / 2 - scale * line / 2 + oy
		text(r, cx - text_width("BOOM", scale) / 2 + ox, y, scale, "BOOM", RED, alpha)
	}

	appear := clamp((t - SWAP_AT) / SWAP_TIME, 0, 1)
	if appear <= 0 do return

	sdl.SetRenderDrawColorFloat(r, 0.02, 0.02, 0.06, 0.55 * appear)
	sdl.RenderFillRect(r, nil)

	y := title_y
	if s.mode == .Race {
		draw_race_results(s, r, fw, fh, cx, y, big, mid, small, line, appear)
		return
	}
	centered(r, cx, y, big, "GAME OVER", RED, appear)
	y += fit("GAME OVER", big, fw) * line * 1.8
	if s.mode == .Daily {
		draw_daily_results(s, r, fw, fh, cx, y, mid, small, line, appear)
		return
	}
	centered(r, cx, y, mid, fmt.tprintf("SCORE %d", total_score(s)), WHITE, appear)
	y += mid * line * 1.6
	if s.chain > 0 || s.bonus > 0 {
		centered(r, cx, y, small, fmt.tprintf("%d PASSED", s.score), SKY_BLUE, appear)
		y += small * line * 1.5
		if s.chain > 0 {
			centered(r, cx, y, small, fmt.tprintf("+%d CHAIN", s.chain), SKY_BLUE, appear)
			y += small * line * 1.5
		}
		if s.bonus > 0 {
			centered(r, cx, y, small, fmt.tprintf("+%d BONUS", s.bonus), SKY_BLUE, appear)
			y += small * line * 1.5
		}
		y += small * line * 0.3
	}
	if s.prev_best > 0 && s.settings.best > s.prev_best {
		centered(r, cx, y, small, "NEW BEST", SKY_BLUE, appear)
	} else {
		centered(r, cx, y, small, fmt.tprintf("BEST %d", s.settings.best), SKY_BLUE, appear * 0.8)
	}

	draw_end_buttons(s, r, fw, fh, mid, line, appear, "RETRY")
}

quad :: proc(r: ^sdl.Renderer, p0, p1, p2, p3: [2]f32, col: sdl.FColor) {
	v := [6]sdl.Vertex{
		{position = sdl.FPoint(p0), color = col}, {position = sdl.FPoint(p1), color = col}, {position = sdl.FPoint(p2), color = col},
		{position = sdl.FPoint(p0), color = col}, {position = sdl.FPoint(p2), color = col}, {position = sdl.FPoint(p3), color = col},
	}
	sdl.RenderGeometry(r, nil, &v[0], len(v), nil, 0)
}

thick_line :: proc(r: ^sdl.Renderer, a, b: [2]f32, width: f32, col: sdl.FColor) {
	d := b - a
	n := [2]f32{-d.y, d.x} * (width / 2 / max(math.sqrt(d.x * d.x + d.y * d.y), 0.001))
	quad(r, a + n, b + n, b - n, a - n, col)
}

arc :: proc(r: ^sdl.Renderer, c: [2]f32, radius, width, from, to: f32, col: sdl.FColor) {
	SEG :: 10
	for i in 0 ..< SEG {
		a0 := math.lerp(from, to, f32(i) / SEG)
		a1 := math.lerp(from, to, f32(i + 1) / SEG)
		ri, ro := radius - width / 2, radius + width / 2
		quad(r,
			c + {math.cos(a0), math.sin(a0)} * ri, c + {math.cos(a0), math.sin(a0)} * ro,
			c + {math.cos(a1), math.sin(a1)} * ro, c + {math.cos(a1), math.sin(a1)} * ri, col)
	}
}

// A blocky speaker in a size x size box: sound waves when on, an X when muted.
draw_speaker :: proc(r: ^sdl.Renderer, x, y, size: f32, muted: bool) {
	col := sdl.FColor{1, 1, 1, 0.85}
	cy := y + size / 2
	sdl.SetRenderDrawColorFloat(r, col.r, col.g, col.b, col.a)
	body := sdl.FRect{x + size * 0.08, cy - size * 0.16, size * 0.2, size * 0.32}
	sdl.RenderFillRect(r, &body)
	quad(r, {x + size * 0.28, cy - size * 0.16}, {x + size * 0.5, cy - size * 0.38},
		{x + size * 0.5, cy + size * 0.38}, {x + size * 0.28, cy + size * 0.16}, col)
	w := size * 0.08
	if muted {
		thick_line(r, {x + size * 0.62, cy - size * 0.18}, {x + size * 0.94, cy + size * 0.18}, w, col)
		thick_line(r, {x + size * 0.62, cy + size * 0.18}, {x + size * 0.94, cy - size * 0.18}, w, col)
	} else {
		c := [2]f32{x + size * 0.48, cy}
		arc(r, c, size * 0.22, w, -0.8, 0.8, col)
		arc(r, c, size * 0.4, w, -0.8, 0.8, col)
	}
}

// A square outline of thickness w, centred on (x, y).
square_outline :: proc(r: ^sdl.Renderer, x, y, half, w: f32, col: sdl.FColor) {
	thick_line(r, {x - half, y - half}, {x + half, y - half}, w, col)
	thick_line(r, {x + half, y - half}, {x + half, y + half}, w, col)
	thick_line(r, {x + half, y + half}, {x - half, y + half}, w, col)
	thick_line(r, {x - half, y + half}, {x - half, y - half}, w, col)
}

diamond :: proc(r: ^sdl.Renderer, x, y, half: f32, col: sdl.FColor) {
	quad(r, {x, y - half}, {x + half, y}, {x, y + half}, {x - half, y}, col)
}

draw_shield :: proc(s: ^State, r: ^sdl.Renderer, bx, by, half: f32) {
	p := pickup_pulse(s)
	grow := half * (2.0 + 0.25 * p)
	square_outline(r, bx, by, grow, max(half * 0.3, 1.5), {SKY_BLUE.r, SKY_BLUE.g, SKY_BLUE.b, 0.65 + 0.3 * p})
}

// Pickups are sky blue and drawn as outlines or text, never filled white
// squares, so they can't be mistaken for mines.
draw_pickups :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32) {
	rad := pickup_r_h(s) * fh
	p := pickup_pulse(s)
	line := f32(sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE)
	sky := sdl.FColor{SKY_BLUE.r, SKY_BLUE.g, SKY_BLUE.b, 1}
	for pk in s.items {
		if !pk.alive do continue
		x, y := pk.x * fw + ox, pk.y * fh + oy
		size := rad * (1 + 0.1 * p)

		// A soft glow so it reads as "good thing".
		sdl.SetRenderDrawBlendMode(r, sdl.BLENDMODE_ADD)
		sdl.SetRenderDrawColorFloat(r, sky.r, sky.g, sky.b, 0.10 + 0.08 * p)
		square(r, x, y, size * 1.5)
		sdl.SetRenderDrawBlendMode(r, sdl.BLENDMODE_BLEND)

		switch pk.kind {
		case .Bonus:
			// "+5" itself, as big as the pickup.
			label := "+5"
			scale := max(math.floor(size * 2 / text_width(label, 1)), 1)
			text(r, x - text_width(label, scale) / 2, y - scale * line / 2, scale, label, SKY_BLUE)
		case .Shield:
			// The same outline the ball wears once it has a shield.
			square_outline(r, x, y, size * 0.9, max(size * 0.18, 1.5), sky)
			sdl.SetRenderDrawColorFloat(r, sky.r, sky.g, sky.b, 1)
			square(r, x, y, size * 0.35)
		}
	}
}

draw_popups :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32) {
	scale := font_scale(fh, 0.024)
	line := f32(sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE)
	for pop in s.popups {
		if !pop.alive do continue
		t := pop.age / POPUP_LIFE
		x := pop.x * fw + ox
		y := pop.y * fh + oy - ease_out(t) * fh * 0.05 // drifts up
		text(r, x - text_width(pop.text, scale) / 2, y - scale * line / 2, scale, pop.text, SKY_BLUE, 1 - t * t)
	}
}
