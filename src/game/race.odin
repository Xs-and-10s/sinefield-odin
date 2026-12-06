/*
Live races: 2 to 6 players on the same minefield at the same time.

The game never talks to the network. It asks for things with race_request,
the app answers by calling set_lobby every frame with what the server says,
and the game reacts here: start the run when the lobby starts racing, report
progress every REPORT_INTERVAL (report_pending), and go back to the lobby
screen when someone asks for a rematch.

Everyone alive is at the same distance (same start, same speed curve), so the
other balls are drawn at BALL_X at the height they last reported. Once one
explodes it is left where it blew up, scrolling away.
*/
package game

import "core:math"

MAX_RACERS      :: 6
REPORT_INTERVAL :: 0.25 // seconds between progress reports while racing
CODE_LEN        :: 4
CODE_LETTERS    :: "ABCDEFGHJKLMNPQRSTUVWXYZ" // no I or O, as on the server
KEY_COUNT       :: len(CODE_LETTERS) + 1     // the letters, then DEL
RACE_ERROR_TIME :: 3.0
Y_FOLLOW        :: 14.0 // how fast another racer's shown height chases its reports (1/s)

// Which page of the start screen is showing (only while phase == .Ready).
Screen :: enum {
	Main,
	Race_Menu,  // QUICK RACE / PRIVATE RACE / JOIN WITH CODE
	Code_Entry, // the letter keypad
	Lobby,
}

Lobby_State :: enum {
	Waiting,
	Countdown,
	Racing,
	Finished,
}

Racer :: struct {
	name:     [GHOST_NAME]u8,
	name_len: int,
	color:    u8,
	me:       bool,
	ready:    bool,
	alive:    bool,
	distance: f32,
	y:        f32, // last reported ball height, 0..1
	score:    int,
	shown_y:  f32, // smoothed y, for drawing
	popped:   f32, // seconds since we saw it explode, or 0
}

// The lobby as the server last described it.
Lobby_View :: struct {
	joined:     bool, // false until the app has our lobby, and after leaving
	code:       [CODE_LEN]u8,
	public:     bool,
	state:      Lobby_State,
	race:       u32, // goes up each race
	seed:       u64,
	countdown:  f32, // seconds left, or < 0
	auto_start: f32, // seconds left, or < 0
	racers:     [MAX_RACERS]Racer,
	count:      int,
}

Race_Request :: enum {
	None,
	Quick,
	Private,
	Join,    // code_entry holds the code
	Leave,
	Vote,
	Unvote,
	Rematch,
}

Race :: struct {
	screen:         Screen,
	race_request:   Race_Request,
	code_entry:     [CODE_LEN]u8,
	code_len:       int,
	lobby:          Lobby_View,
	race_wait:      f32, // > 0 while waiting to get into a lobby: seconds waited
	race_no:        u32, // the race we're playing (or last played)
	report_pending: bool, // the app sends a progress report and clears this
	report_due:     f32,
	death_reported: bool,
	race_error:     [40]u8,
	race_error_len: int,
	race_error_t:   f32, // > 0 while the error shows
}

// Asks the app to do something in a lobby.
race_ask :: proc(s: ^State, req: Race_Request) {
	s.race_request = req
	#partial switch req {
	case .Quick, .Private, .Join:
		s.mode = .Race
		s.screen = .Lobby
		s.race_wait = 0.001
		s.lobby = {}
		s.race_error_t = 0
	case .Leave:
		s.mode = .Solo
		s.lobby = {}
		s.race_wait = 0
	}
}

// The server said no (or there is no server): say why, back to the race menu.
race_failed :: proc(s: ^State, why: string) {
	s.race_wait = 0
	s.race_request = .None
	s.race_error_len = copy(s.race_error[:], why)
	for &ch in s.race_error[:s.race_error_len] do if ch >= 'a' && ch <= 'z' do ch -= 'a' - 'A'
	s.race_error_t = RACE_ERROR_TIME
	if s.phase == .Ready && s.screen == .Lobby && !s.lobby.joined {
		s.screen = .Race_Menu
		s.mode = .Solo
	}
}

// Called by the app every frame with the server's view of our lobby.
set_lobby :: proc(s: ^State, v: Lobby_View) {
	old := s.lobby
	s.lobby = v
	for &r in s.lobby.racers[:s.lobby.count] {
		r.shown_y = r.y
		for &o in old.racers[:old.count] {
			if string(o.name[:o.name_len]) != string(r.name[:r.name_len]) do continue
			r.shown_y = o.shown_y
			r.popped = o.popped
			if o.alive && !r.alive && old.race == v.race && s.phase != .Ready && r.popped == 0 {
				r.popped = 0.001
			}
			if r.alive do r.popped = 0
			break
		}
	}
	if v.joined do s.race_wait = 0
}

my_racer :: proc(s: ^State) -> ^Racer {
	for &r in s.lobby.racers[:s.lobby.count] do if r.me do return &r
	return nil
}

// Whether a racer is still going. For ourselves we know before the server does.
still_racing :: proc(s: ^State, r: ^Racer) -> bool {
	return s.phase == .Playing if r.me else r.alive
}

racers_alive :: proc(s: ^State) -> int {
	n := 0
	for &r in s.lobby.racers[:s.lobby.count] do if still_racing(s, &r) do n += 1
	return n
}

// The lobby just started racing: go.
begin_race :: proc(s: ^State) {
	restart(s)
	s.mode = .Race
	s.race_no = s.lobby.race
	s.report_due = 0
	s.death_reported = false
	start_run(s, s.lobby.seed)
}

race_update :: proc(s: ^State, dt: f32) {
	s.race_error_t = max(s.race_error_t - dt, 0)
	for &r in s.lobby.racers[:s.lobby.count] {
		r.shown_y += (r.y - r.shown_y) * (1 - math.exp(-Y_FOLLOW * dt))
		if r.popped > 0 do r.popped += dt
	}
	if s.mode != .Race do return

	L := &s.lobby
	if s.race_wait > 0 {
		s.race_wait += dt
		if s.race_wait > NET_TIMEOUT do race_failed(s, "OFFLINE")
	}
	me := my_racer(s)
	new_race := L.joined && L.state == .Racing && L.race != s.race_no && me != nil && me.alive

	switch s.phase {
	case .Ready:
		if new_race {
			begin_race(s)
		} else if s.screen == .Lobby && !L.joined && s.race_wait == 0 && s.race_request == .None {
			// Dropped from the lobby (connection lost, or the lobby is gone).
			s.screen = .Race_Menu
			s.mode = .Solo
		}
	case .Playing:
		s.report_due -= dt
		if s.report_due <= 0 {
			s.report_pending = true
			s.report_due = REPORT_INTERVAL
		}
	case .Dead:
		if !s.death_reported {
			s.death_reported = true
			s.report_pending = true
		}
		if s.dead_time >= RESTART_DELAY {
			if new_race {
				begin_race(s)
			} else if L.joined && (L.state == .Waiting || L.state == .Countdown) {
				// Someone asked for a rematch: everyone back to the lobby.
				restart(s)
				s.mode = .Race
				s.screen = .Lobby
			}
		}
	}
}

// Your place among the racers: everyone who went farther than you, plus one.
// Racers still alive count as farther once you're out.
race_place :: proc(s: ^State) -> (place, field: int) {
	place, field = 1, s.lobby.count
	mine := s.run_distance
	for r in s.lobby.racers[:s.lobby.count] {
		if r.me do continue
		if r.alive && s.phase == .Dead do place += 1
		else if !r.alive && r.distance > mine do place += 1
	}
	return
}

// The racers ordered for the results: farthest first, those still going on top.
race_standings :: proc(s: ^State) -> (order: [MAX_RACERS]int, n: int) {
	n = s.lobby.count
	for i in 0 ..< n do order[i] = i
	key :: proc(s: ^State, i: int) -> f32 {
		r := &s.lobby.racers[i]
		if still_racing(s, r) do return 1e9 + r.distance
		if r.me do return s.run_distance
		return r.distance
	}
	for i in 1 ..< n {
		for j := i; j > 0 && key(s, order[j]) > key(s, order[j - 1]); j -= 1 {
			order[j], order[j - 1] = order[j - 1], order[j]
		}
	}
	return
}

// Rect of keypad key i (a letter, or DEL for the last), x0 y0 x1 y1 in 0..1.
KEY_COLS :: 5
key_rect :: proc(s: ^State, i: int) -> [4]f32 {
	portrait := s.aspect < 1
	size_h: f32 = portrait ? min(0.15 * s.aspect, 0.075) : 0.085 // key side, height units
	gap := size_h * 0.18
	top: f32 = portrait ? 0.33 : 0.28
	col, row := i % KEY_COLS, i / KEY_COLS
	w := f32(KEY_COLS) * size_h + f32(KEY_COLS - 1) * gap
	x0 := 0.5 * s.aspect - w / 2 + f32(col) * (size_h + gap)
	y0 := top + f32(row) * (size_h + gap)
	return {x0 / s.aspect, y0, (x0 + size_h) / s.aspect, y0 + size_h}
}

key_at :: proc(s: ^State, x, y: f32) -> int {
	for i in 0 ..< KEY_COUNT {
		r := key_rect(s, i)
		if x >= r[0] && x <= r[2] && y >= r[1] && y <= r[3] do return i
	}
	return -1
}

press_key :: proc(s: ^State, i: int) {
	if i == KEY_COUNT - 1 {
		s.code_len = max(s.code_len - 1, 0)
		return
	}
	if s.code_len >= CODE_LEN do return
	letters := CODE_LETTERS
	s.code_entry[s.code_len] = letters[i]
	s.code_len += 1
	if s.code_len == CODE_LEN do race_ask(s, .Join)
}

// Taps on the start screen's race pages. Returns true if a button took it.
race_touch :: proc(s: ^State, x, y: f32) -> bool {
	#partial switch s.screen {
	case .Code_Entry:
		if k := key_at(s, x, y); k >= 0 {
			press_key(s, k)
			return true
		}
	}
	#partial switch menu_button_at(s, x, y) {
	case .Quick:     race_ask(s, .Quick)
	case .Private:   race_ask(s, .Private)
	case .Join_Code:
		s.screen = .Code_Entry
		s.code_len = 0
	case .Race_Back:
		s.screen = s.screen == .Code_Entry ? .Race_Menu : .Main
	case .Vote:
		me := my_racer(s)
		if me != nil do race_ask(s, me.ready ? .Unvote : .Vote)
	case .Leave:
		race_ask(s, .Leave)
		s.screen = .Race_Menu
	case:
		return false
	}
	return true
}
