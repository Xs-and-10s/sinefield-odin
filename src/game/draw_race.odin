package game

import "core:fmt"
import "core:math"
import sdl "vendor:sdl3"

racer_color :: proc(r: ^Racer) -> [3]f32 {
	return r.me ? WHITE : GHOST_COLORS[r.color % len(GHOST_COLORS)]
}

// The race pages of the start screen: the race menu, the code keypad, and the lobby.
draw_race_pages :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, big, mid, small, line: f32) {
	border := max(math.round(min(fw, fh) * 0.006), 2)
	cx := fw / 2
	shown := shown_buttons(s)
	button :: proc(s: ^State, r: ^sdl.Renderer, b: Menu_Button, label: string, col: [3]f32, fw, fh, border, mid, line: f32, fill: f32 = 0.06) {
		rect := menu_button_rect(s, b)
		draw_button(r, rect, fw, fh, border, col, fill, 0.8, 0)
		button_label(r, rect, fw, fh, mid, line, label, col, 1, 0)
	}

	switch s.screen {
	case .Main:
	case .Race_Menu:
		top := menu_button_rect(s, .Quick)[1] * fh
		centered(r, cx, top - big * line * 2.2, big, "RACE", SKY_BLUE)
		centered(r, cx, top - small * line * 2.2, small, "2 TO 6 PLAYERS, SAME MINEFIELD", WHITE, 0.6)
		button(s, r, .Quick, "QUICK RACE", WHITE, fw, fh, border, mid, line)
		button(s, r, .Private, "PRIVATE RACE", SKY_BLUE, fw, fh, border, mid, line)
		button(s, r, .Join_Code, "JOIN WITH CODE", SKY_BLUE, fw, fh, border, mid, line)
		if s.race_error_t > 0 {
			y := menu_button_rect(s, .Join_Code)[3] * fh + small * line * 1.2
			centered(r, cx, y, small, string(s.race_error[:s.race_error_len]), RED, min(s.race_error_t, 1))
		}
		button(s, r, .Race_Back, "BACK", WHITE, fw, fh, border, mid, line, 0.04)

	case .Code_Entry:
		top := key_rect(s, 0)[1] * fh
		centered(r, cx, top - mid * line * 5, mid, "ENTER A FRIEND'S CODE", WHITE, 0.8)
		slots: [CODE_LEN * 2]u8
		for i in 0 ..< CODE_LEN {
			slots[i * 2] = i < s.code_len ? s.code_entry[i] : '_'
			slots[i * 2 + 1] = ' '
		}
		centered(r, cx, top - big * line * 2, big, string(slots[:CODE_LEN * 2 - 1]), SKY_BLUE)
		for i in 0 ..< KEY_COUNT {
			k := key_rect(s, i)
			letters := CODE_LETTERS
			label := i == KEY_COUNT - 1 ? "DEL" : letters[i:i + 1]
			col := i == KEY_COUNT - 1 ? RED : WHITE
			draw_button(r, k, fw, fh, border, col, 0.06, 0.6, 0)
			button_label(r, k, fw, fh, mid, line, label, col, 1, 0)
		}
		button(s, r, .Race_Back, "BACK", WHITE, fw, fh, border, mid, line, 0.04)

	case .Lobby:
		L := &s.lobby
		if !L.joined {
			blink := 0.5 + 0.5 * math.sin(f32(s.fx_time) * 8)
			msg := s.race_request == .Join || s.code_len == CODE_LEN ? "JOINING..." : "FINDING A RACE..."
			centered(r, cx, fh * 0.3, mid, msg, SKY_BLUE, blink)
			button(s, r, .Leave, "CANCEL", WHITE, fw, fh, border, mid, line, 0.04)
			return
		}
		y := fh * 0.12
		centered(r, cx, y, small, L.public ? "QUICK RACE  CODE" : "PRIVATE RACE  CODE", WHITE, 0.6)
		y += small * line * 1.8
		centered(r, cx, y, big, string(L.code[:]), SKY_BLUE)
		y += big * line * 2

		// Who's here, and who has voted to start.
		dot := small * line * 0.45
		for &m in L.racers[:L.count] {
			col := racer_color(&m)
			name := string(m.name[:m.name_len])
			row := fmt.tprintf("%-14s %s", m.me ? fmt.tprintf("%s *", name) : name, m.ready ? "READY" : "     ")
			w := text_width(row, small)
			x := cx - w / 2
			sdl.SetRenderDrawColorFloat(r, col.r, col.g, col.b, 0.9)
			square(r, x - dot * 3, y + small * line / 2, dot)
			text(r, x, y, small, row, col, m.ready ? 1 : 0.7)
			y += small * line * 1.7
		}
		for _ in L.count ..< MAX_RACERS {
			centered(r, cx, y, small, "-", WHITE, 0.2)
			y += small * line * 1.7
		}

		// What happens next.
		ready := 0
		for m in L.racers[:L.count] do if m.ready do ready += 1
		status: string
		col := WHITE
		switch {
		case L.state == .Countdown && L.countdown >= 0:
			status = fmt.tprintf("STARTING IN %d", int(math.ceil(L.countdown)))
			col = SKY_BLUE
		case L.state == .Racing:
			status = "RACE IN PROGRESS"
		case L.count < 2:
			status = "WAITING FOR PLAYERS"
		case:
			need := L.count / 2 + 1
			status = fmt.tprintf("%d OF %d VOTES TO START", ready, need)
			if L.auto_start >= 0 do status = fmt.tprintf("%s, OR %d S", status, int(math.ceil(L.auto_start)))
		}
		y += small * line * 0.6
		centered(r, cx, y, small, status, col)

		if .Vote in shown {
			me := my_racer(s)
			voted := me != nil && me.ready
			button(s, r, .Vote, voted ? "CANCEL VOTE" : "VOTE TO START", voted ? WHITE : SKY_BLUE,
				fw, fh, border, mid, line, voted ? 0.04 : 0.12)
		}
		button(s, r, .Leave, "LEAVE", WHITE, fw, fh, border, mid, line, 0.04)
	}
}

// The other balls in a live race.
draw_racers :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, ox, oy: f32) {
	if s.mode != .Race || s.phase == .Ready do return
	half := ball_half_h(s) * fh
	for &m in s.lobby.racers[:s.lobby.count] {
		if m.me do continue
		c := GHOST_COLORS[m.color % len(GHOST_COLORS)]
		if m.alive {
			// Alive racers are at our distance; once we're out, they pull away.
			x: f32 = BALL_X
			if s.phase == .Dead do x += max(m.distance - s.run_distance, 0)
			if x > 1.1 do continue
			px, py := x * fw + ox, m.shown_y * fh + oy
			sdl.SetRenderDrawColorFloat(r, c.r, c.g, c.b, 0.35)
			square(r, px, py, half)
			square_outline(r, px, py, half, max(half * 0.25, 2), {c.r, c.g, c.b, 0.95})
		} else if m.popped > 0 && m.popped < GHOST_POP_TIME * 2 {
			t := m.popped / (GHOST_POP_TIME * 2)
			x := BALL_X - (s.run_distance - m.distance)
			radius := half * (1.5 + 5 * t)
			ring(r, x * fw + ox, m.y * fh + oy, radius * 0.8, radius, {c.r, c.g, c.b, 0.8 * (1 - t)})
		}
	}
}

// The game-over card of a live race: live standings, then the result.
draw_race_results :: proc(s: ^State, r: ^sdl.Renderer, fw, fh, cx, y0, big, mid, small, line, appear: f32) {
	L := &s.lobby
	place, _ := race_place(s)
	finished := L.state == .Finished || !L.joined
	title, col := "GAME OVER", RED
	if finished && place == 1 && L.count > 1 do title, col = "YOU WIN", SKY_BLUE
	y := y0
	centered(r, cx, y, big, title, col, appear)
	y += fit(title, big, fw) * line * 1.8
	centered(r, cx, y, mid, fmt.tprintf("%d M", meters(s.run_distance)), WHITE, appear)
	y += mid * line * 1.6
	if L.count > 1 {
		what := finished ? fmt.tprintf("%s OF %d", ordinal(place), L.count) : fmt.tprintf("%d STILL RACING", racers_alive(s))
		centered(r, cx, y, small, what, SKY_BLUE, appear)
	}
	y += small * line * 2

	order, n := race_standings(s)
	for i in 0 ..< n {
		m := &L.racers[order[i]]
		dist := m.me ? s.run_distance : m.distance
		racing := still_racing(s, m)
		right := racing ? "RACING" : fmt.tprintf("%d M", meters(dist))
		row := fmt.tprintf("%d %-14s %7s", i + 1, string(m.name[:m.name_len]), right)
		pulse: f32 = racing ? 0.6 + 0.4 * math.sin(f32(s.fx_time) * 6) : 1
		centered(r, cx, y, small, row, racer_color(m), appear * (m.me ? 1 : 0.85) * pulse)
		y += small * line * 1.5
	}
	if !finished && s.dead_time >= RESTART_DELAY {
		centered(r, cx, menu_button_rect(s, .Retry)[1] * fh, small, "WAITING FOR THE OTHERS", WHITE, 0.6 * appear)
	}
	draw_end_buttons(s, r, fw, fh, mid, line, appear, "REMATCH")
}
