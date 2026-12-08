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
	ghosts.odin     Daily Race: recording your path, replaying other players'
	race.odin       live races: lobby screens, other racers, progress reports
	minefield.odin  difficulty ramp, fair mine spawning, scoring, collisions
	fx.odin         explosions, chain reactions, particles, shake, hit-stop
	pickups.odin    +5 bonuses and shields
	background.odin parallax stars, dust, far mines, and a faint foreground
	audio.odin      procedural sound: explosion, ball tone, mixing
	haptics.odin    what each event should feel like (the app plays them)
	draw.odin       rendering and the HUD

Positions are normalized: x in screen widths and y in screen heights (0..1,
like SDL touch coordinates). Sizes and distances that must look round or be
compared across axes (collisions, blast radii) are in "height units", where
x is first multiplied by the aspect ratio (width / height).
*/
package game

import "core:math"
import "core:math/rand"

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
SHOW_CENTER     :: false // the red center line (a tuning aid); true to show it
GLOW_SHARPNESS  :: 12.0  // higher = the peak/trough glow is a shorter blip

// A finger on screen, normalized to 0..1.
Touch :: struct {
	id:      u64,
	pos:     [2]f32,
	down:    [2]f32, // where it landed
	active:  bool,
	passive: bool, // a tap that started or restarted the game: doesn't steer until it drags
	ui:      bool, // landed on a button: never steers
	order:   u64,  // when it went down; the newest finger steers
}

// How far a start/retry tap must drag before it steers, in screen heights.
PASSIVE_SLOP :: 0.03

Trail_Sample :: struct {
	distance: f32, // how far the world had scrolled when this was recorded
	y:        f32,
}

Mode :: enum {
	Solo,
	Daily, // today's shared seed, racing other players' ghosts
	Race,  // a live lobby (race.odin)
}

// What the game wants from the network. The app reads this each frame, acts,
// and sets it back to .None. The game never talks to the network itself.
Net_Request :: enum {
	None,
	Start_Daily, // get today's seed and ghosts, then call begin_daily
	Submit_Run,  // send this run: daily_day, run_distance, total_score, recorded_path
}

Submit_State :: enum {
	None,
	Sending,
	Saved,
	Failed,
}

NET_TIMEOUT :: 8.0 // seconds to wait for the server before saying OFFLINE
MAX_BOARD   :: 5

// A line of today's standings, for the results card.
Board_Entry :: struct {
	name:     [GHOST_NAME]u8,
	name_len: int,
	distance: f32,
	color:    u8,
	me:       bool,
}

Phase :: enum {
	Ready,   // the ball bobs, "tap to start"; no mines yet
	Playing,
	Dead,    // BOOM, then the game-over card and "tap to retry"
}

// Kept across runs and saved to disk by the app.
Settings :: struct {
	best:  int,
	muted: bool,
}

State :: struct {
	time:       f64, // game time; stops during hit-stop
	fx_time:    f64, // real time; drives screen shake and blinking
	touches:    [MAX_TOUCHES]Touch,
	next_order: u64,
	aspect:     f32, // width / height, refreshed every draw

	settings:       Settings,
	settings_dirty: bool, // the app saves and clears this
	mute_button:    [4]f32, // x0, y0, x1, y1 in 0..1, set by draw

	mode:         Mode,
	net_request:  Net_Request,
	daily_day:    u32, // days since 1970 (UTC) of the race being played
	daily_wait:   f32, // > 0 while waiting for the server: seconds waited
	offline:      f32, // 1 right after the network failed, fading to 0
	submit_state: Submit_State,
	board:        [MAX_BOARD]Board_Entry,
	board_count:  int,
	board_rank:   int, // your place today, 1 = first; 0 if unknown
	board_total:  int, // runs today

	center:        f32, // current center line height, 0..1
	center_target: f32, // where it is heading
	initialized:   bool,

	trail:       [SHADOW_COUNT]Trail_Sample, // ring buffer of past ball heights
	trail_head:  int,
	trail_len:   int,
	next_shadow: f64, // time the next shadow is recorded

	phase:     Phase,
	run_time:  f32, // seconds alive this run; drives difficulty
	run_start: f64, // game time the run started (the tone and drums come in after it)
	dead_time: f32, // seconds since the ball exploded
	distance:  f32, // how far the world has scrolled, in screen widths
	speed:     f32, // scroll speed, screen widths per second
	score:     int, // mines passed
	near_misses:   int, // mines passed very close this run (the drums react)
	shield_breaks: int, // hits a shield took this run
	chain:     int, // mines destroyed by chain reaction after the hit
	prev_best: int, // best before this run, to spot a new record

	sfx:       [16]Sfx, // sounds requested this frame; the audio mixer drains them
	sfx_count: int,
	haptics:          [8]Haptic, // buzzes requested this frame; the app drains them
	haptic_count:     int,
	next_mine_haptic: f64, // fx_time; see HAPTIC_MINE_GAP

	using field:   Minefield,
	using fx:      Fx,
	using pickups: Pickups,
	using background: Background,
	using daily:   Daily,
	using race:    Race,
}

Menu_Button :: enum {
	None,
	Solo,
	Daily,
	Race,
	Back,  // the game-over card's MENU button
	Retry, // the game-over card's RETRY (REMATCH in a live race)
	// The race pages (race.odin).
	Quick,
	Private,
	Join_Code,
	Race_Back,
	Vote,
	Leave,
}

// A start-screen button's rectangle, x0, y0, x1, y1 in 0..1. Computed from
// the screen shape alone, so input and drawing agree without a draw first.
menu_button_rect :: proc(s: ^State, b: Menu_Button) -> [4]f32 {
	if b == .None do return {}
	portrait := s.aspect < 1
	w_h: f32 = portrait ? 0.62 * s.aspect : 0.45 // width in height units
	h: f32 = portrait ? 0.07 : 0.11
	cy: f32 = portrait ? 0.60 : 0.47
	if b == .Quick || b == .Private || b == .Join_Code do cy = portrait ? 0.50 : 0.40 // clear of BACK
	#partial switch b {
	case .Daily, .Private:   cy += h * 1.3
	case .Race, .Join_Code:  cy += h * 2.6
	case .Back, .Race_Back, .Leave:
		w_h *= 0.6
		cy = portrait ? 0.80 : 0.86
	case .Retry, .Vote:
		cy = portrait ? 0.70 : 0.72
	}
	w := w_h / s.aspect
	return {0.5 - w / 2, cy - h / 2, 0.5 + w / 2, cy + h / 2}
}

// The buttons on screen right now.
shown_buttons :: proc(s: ^State) -> (shown: bit_set[Menu_Button]) {
	switch s.phase {
	case .Ready:
		switch s.screen {
		case .Main:       shown = {.Solo, .Daily, .Race}
		case .Race_Menu:  shown = {.Quick, .Private, .Join_Code, .Race_Back}
		case .Code_Entry: shown = {.Race_Back}
		case .Lobby:
			shown = {.Leave}
			if s.lobby.joined && (s.lobby.state == .Waiting || s.lobby.state == .Countdown) do shown += {.Vote}
		}
	case .Dead:
		if s.dead_time < RESTART_DELAY do break // a stray tap right after the hit does nothing
		shown = {.Back}
		if s.mode != .Race || s.lobby.state == .Finished do shown += {.Retry}
	case .Playing: shown = {}
	}
	return
}

// The button under (x, y) among those on screen.
menu_button_at :: proc(s: ^State, x, y: f32) -> Menu_Button {
	shown := shown_buttons(s)
	for b in shown {
		r := menu_button_rect(s, b)
		if r[2] > r[0] && x >= r[0] && x <= r[2] && y >= r[1] && y <= r[3] do return b
	}
	return .None
}

on_mute_button :: proc(s: ^State, x, y: f32) -> bool {
	b := s.mute_button
	return b[2] > b[0] && x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3]
}

touch_down :: proc(s: ^State, id: u64, x, y: f32) {
	ui, passive := false, false
	if on_mute_button(s, x, y) {
		s.settings.muted = !s.settings.muted
		s.settings_dirty = true
		ui = true
	} else if s.phase == .Ready && s.screen != .Main {
		ui = race_touch(s, x, y)
	} else if s.phase == .Ready {
		// The start screen: SOLO starts, DAILY RACE and RACE ask the server,
		// and a finger anywhere else steers the bobbing ball, just to play with it.
		#partial switch menu_button_at(s, x, y) {
		case .Solo:
			if s.daily_wait == 0 {
				s.mode = .Solo
				start_solo(s)
				passive = true
			}
		case .Daily:
			request_daily(s)
			ui = true
		case .Race:
			if s.daily_wait == 0 do s.screen = .Race_Menu
			ui = true
		}
	} else if s.phase == .Dead {
		// Only the buttons: RETRY (or REMATCH) and MENU.
		#partial switch menu_button_at(s, x, y) {
		case .Back:
			if s.mode == .Race do race_ask(s, .Leave)
			back_to_menu(s)
			ui = true
		case .Retry:
			switch s.mode {
			case .Race:
				race_ask(s, .Rematch) // the lobby comes back; race_update follows it
				ui = true
			case .Daily:
				restart(s)
				request_daily(s)
				ui = true
			case .Solo:
				restart(s)
				start_solo(s)
				passive = true
			}
		}
	}
	if ui || passive {
		// A button took the tap. The menus are silent, so this chime is the
		// first sound; the tone and drums follow once a run starts.
		play_haptic(s, .Tap, 0.8)
		if !on_mute_button(s, x, y) do play_sfx(s, .Chime, 0.45)
	}
	for &t in s.touches {
		if !t.active {
			s.next_order += 1
			t = {id = id, pos = {x, y}, down = {x, y}, active = true, passive = passive, ui = ui, order = s.next_order}
			return
		}
	}
}

touch_move :: proc(s: ^State, id: u64, x, y: f32) {
	for &t in s.touches {
		if t.active && t.id == id {
			t.pos = {x, y}
			if t.passive {
				d := (t.pos - t.down) * {s.aspect, 1}
				if d.x * d.x + d.y * d.y > PASSIVE_SLOP * PASSIVE_SLOP do t.passive = false
			}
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

// The newest finger that is down and steering, if any.
steering_touch :: proc(s: ^State) -> (pos: [2]f32, ok: bool) {
	best: u64
	for t in s.touches {
		if t.active && !t.passive && !t.ui && t.order > best {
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

wave :: proc(s: ^State) -> f32 {
	return math.sin(f32(s.time) * FREQUENCY_HZ * math.TAU)
}

ball_y :: proc(s: ^State) -> f32 {
	return s.center + AMPLITUDE * wave(s)
}

// 0 mid-swing, 1 right at a peak or trough: when the ball is about to turn.
turn_glow :: proc(s: ^State) -> f32 {
	return math.pow(abs(wave(s)), GLOW_SHARPNESS)
}

// The shorter screen side, in height units. Sprite sizes scale with it so the
// ball and mines look the same in portrait and landscape.
shorter :: proc(s: ^State) -> f32 { return min(s.aspect, 1) }

ball_half_h :: proc(s: ^State) -> f32 { return BALL_HALF * shorter(s) }

// Reset for a new run, keeping fingers, settings, and the screen shape.
restart :: proc(s: ^State) {
	keep := s^
	s^ = {}
	s.touches, s.next_order = keep.touches, keep.next_order
	s.settings, s.settings_dirty = keep.settings, keep.settings_dirty
	s.aspect, s.mute_button = keep.aspect, keep.mute_button
	s.fx_time = keep.fx_time
	// Daily Race: keep the ghosts and standings for the retry.
	s.mode, s.daily_day = keep.mode, keep.daily_day
	s.ghosts, s.ghost_count = keep.ghosts, keep.ghost_count
	s.board, s.board_count = keep.board, keep.board_count
	s.board_rank, s.board_total = keep.board_rank, keep.board_total
	// Live race: keep the lobby, and whatever we were asking for.
	s.race = keep.race
	init(s)
}

// A Daily Race run just ended: ask the app to send it.
hand_in_run :: proc(s: ^State) {
	if s.mode == .Daily && s.phase == .Dead && s.submit_state == .None {
		s.submit_state = .Sending
		s.net_request = .Submit_Run
	}
}

// Leaves a game over for the start screen.
back_to_menu :: proc(s: ^State) {
	clear_ghosts(s)
	restart(s)
	s.mode = .Solo
	s.screen = .Main
	s.board_count, s.board_rank, s.board_total = 0, 0, 0
}

// Asks the app for today's race; begin_daily or daily_failed answers.
request_daily :: proc(s: ^State) {
	if s.daily_wait > 0 do return
	s.net_request = .Start_Daily
	s.daily_wait = 0.001
}

// The app has today's seed (and has set the ghosts): go.
begin_daily :: proc(s: ^State, day: u32, seed: u64) {
	s.daily_wait = 0
	s.mode = .Daily
	s.daily_day = day
	s.submit_state = .None
	for &g in s.ghosts do g.popped = 0
	start_run(s, seed)
}

// No server: say so and stay on the start screen.
daily_failed :: proc(s: ^State) {
	s.daily_wait = 0
	s.net_request = .None
	s.offline = 1
}

// Today's standings, after a run was saved (or whenever they change).
set_board :: proc(s: ^State, entries: []Board_Entry, rank, total: int) {
	s.board_count = copy(s.board[:], entries)
	s.board_rank, s.board_total = rank, total
}

init :: proc(s: ^State) {
	s.center, s.center_target = 0.5, 0.5
	if s.aspect == 0 do s.aspect = 393.0 / 852.0 // until the first draw tells us
	minefield_init(s)
	pickups_init(s)
	background_init(s)
	s.initialized = true
}

// Mines start coming, on the field for this seed. The ball carries on exactly
// as it was. Solo picks a fresh seed; a race will use the one everybody shares.
start_run :: proc(s: ^State, seed: u64) {
	if !s.initialized do init(s)
	s.phase = .Playing
	s.run_time = 0
	s.run_start = s.time
	s.path_len = 0
	minefield_start(s, seed)
}

start_solo :: proc(s: ^State) {
	start_run(s, rand.uint64())
}

play_sfx :: proc(s: ^State, kind: Sfx_Kind, gain: f32 = 1, rate: f32 = 1) {
	if s.sfx_count < len(s.sfx) {
		s.sfx[s.sfx_count] = {kind = kind, gain = gain, rate = rate}
		s.sfx_count += 1
	}
}

update :: proc(s: ^State, dt: f64) {
	if !s.initialized do init(s)
	s.fx_time += dt
	s.offline = max(s.offline - f32(dt) * 0.5, 0)
	if s.daily_wait > 0 {
		s.daily_wait += f32(dt)
		if s.daily_wait > NET_TIMEOUT do daily_failed(s)
	}
	fx_update_realtime(s, f32(dt))

	hand_in_run(s) // the ball can explode in fx_update_realtime, mid hit-stop
	race_update(s, f32(dt))

	// Hit-stop: the whole world freezes for a few frames on impact.
	if s.hitstop > 0 {
		s.hitstop -= f32(dt)
		return
	}
	wdt := f32(dt) * time_scale(s) // world dt, slowed briefly after impact
	s.time += f64(wdt)

	if s.phase != .Dead {
		if pos, ok := steering_touch(s); ok {
			s.center_target = clamp(pos.y, center_min(), center_max())
		}
	}

	// Frame-rate independent exponential lerp: the same feel at 60 or 120 Hz.
	k := 1 - math.exp(-CENTER_LERP * wdt)
	s.center += (s.center_target - s.center) * k

	switch s.phase {
	case .Ready:
	case .Playing:
		s.run_time += wdt
		difficulty_update(s)
	case .Dead:
		s.dead_time += f32(dt)
		s.speed *= math.exp(-DEATH_BRAKE * wdt) // the world coasts to a stop
	}
	s.distance += s.speed * wdt
	if s.phase == .Playing {
		s.run_distance += s.speed * wdt
		record_path(s)
	}

	minefield_update(s, wdt)
	pickups_update(s, wdt)
	fx_update(s, wdt)
	ghosts_update(s, wdt)

	hand_in_run(s)

	// Drop a shadow at fixed time steps, so spacing doesn't depend on frame rate.
	if s.phase != .Dead && s.time >= s.next_shadow {
		s.trail[s.trail_head] = {distance = s.distance, y = ball_y(s)}
		s.trail_head = (s.trail_head + 1) % SHADOW_COUNT
		s.trail_len = min(s.trail_len + 1, SHADOW_COUNT)
		s.next_shadow = s.time + SHADOW_INTERVAL
	}
}
