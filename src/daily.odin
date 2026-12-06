/*
Daily Race glue: carries the game's network requests to the bridge and the
bridge's events back into the game, once a frame from app_iterate.

The game connects only when someone taps DAILY RACE or picks a live race, so
solo players never touch the network. Live races are in race.odin. The identity token is saved in the prefs folder, so a
phone stays the same player (and keeps its generated name) across launches.

Point it at a local server with
	-define:SINEFIELD_URI=http://localhost:3000 -define:SINEFIELD_DB=sinefield
*/
package sinefield

import "core:c"
import "core:log"
import "core:strings"
import sdl "vendor:sdl3"

import "game"
import "net"

NET_URI :: #config(SINEFIELD_URI, "https://maincloud.spacetimedb.com")
NET_DB  :: #config(SINEFIELD_DB, "sinefield")

Net_State :: enum {
	Off,
	Connecting,
	Online,
}

Net :: struct {
	state:      Net_State,
	want_daily: bool, // start the daily race once connected
	token_path: cstring,
}

net_pump :: proc(app: ^App) {
	n := &app.net
	s := &app.game

	switch s.net_request {
	case .None:
	case .Start_Daily:
		s.net_request = .None
		switch n.state {
		case .Online:
			if net.start_daily() == 0 do game.daily_failed(s)
		case .Connecting:
			n.want_daily = true
		case .Off:
			n.want_daily = true
			net_connect(app)
		}
	case .Submit_Run:
		s.net_request = .None
		path := game.recorded_path(s)
		ok := n.state == .Online && net.submit_run(
			s.daily_day, s.run_distance, u32(max(game.total_score(s), 0)),
			raw_data(path), c.size_t(len(path))) != 0
		if !ok do s.submit_state = .Failed
	}

	e: net.Event
	for net.poll(&e) != 0 {
		text := net.str(e.text[:])
		switch e.kind {
		case .None:
		case .Connected:
			n.state = .Online
			save_token(app)
			if n.want_daily {
				n.want_daily = false
				if net.start_daily() == 0 do game.daily_failed(s)
			}
		case .Connect_Error, .Disconnected:
			log.warnf("net: %v %s", e.kind, text)
			n.state = .Off
			n.want_daily = false
			if s.daily_wait > 0 do game.daily_failed(s)
			if s.submit_state == .Sending do s.submit_state = .Failed
			if s.race_wait > 0 do game.race_failed(s, "OFFLINE")
		case .Daily_Ready:
			load_ghosts(s, e.day)
			if s.daily_wait > 0 do game.begin_daily(s, e.day, e.seed)
		case .Daily_Error:
			log.warnf("net: daily: %s", text)
			game.daily_failed(s)
		case .Run_Saved:
			load_board(s)
			s.submit_state = .Saved
		case .Run_Rejected:
			log.warnf("net: run rejected: %s", text)
			s.submit_state = .Failed
		case .Lobby_Error:
			race_error(app, text)
		}
	}

	race_pump(app)
}

net_connect :: proc(app: ^App) {
	app.net.state = .Connecting
	token := load_token(app)
	defer delete(token)
	ctoken := strings.clone_to_cstring(token, context.temp_allocator)
	if net.connect(NET_URI, NET_DB, ctoken) == 0 {
		app.net.state = .Off // sf_poll will report why
	}
}

load_ghosts :: proc(s: ^game.State, day: u32) {
	game.clear_ghosts(s)
	count := int(net.pick_ghosts(day))
	buf := make([]u8, game.MAX_PATH, context.temp_allocator)
	for i in 0 ..< min(count, game.MAX_GHOSTS) {
		info: net.Run
		if net.ghost(c.size_t(i), &info, raw_data(buf), c.size_t(len(buf))) == 0 do break
		game.set_ghost(s, i, net.str(info.name[:]), info.color, info.distance, buf[:info.path_len])
	}
}

load_board :: proc(s: ^game.State) {
	runs: [game.MAX_BOARD]net.Run
	rank, total: u32
	count := int(net.board(s.daily_day, raw_data(runs[:]), len(runs), &rank, &total))
	entries: [game.MAX_BOARD]game.Board_Entry
	for &r, i in runs[:count] {
		e := &entries[i]
		e.name_len = copy(e.name[:], net.str(r.name[:]))
		e.distance, e.color, e.me = r.distance, r.color, r.me != 0
	}
	game.set_board(s, entries[:count], int(rank), int(total))
}

// The token lives next to settings.bin. On iOS that folder is the app's own
// Library/Application Support; moving it to the Keychain is a later step.
token_path :: proc(app: ^App) -> cstring {
	if app.net.token_path == nil {
		dir := sdl.GetPrefPath("xsand10s", "sinefield")
		if dir == nil do return nil
		defer sdl.free(dir)
		app.net.token_path = strings.clone_to_cstring(strings.concatenate({string(cstring(dir)), "stdb_token.txt"}, context.temp_allocator))
	}
	return app.net.token_path
}

load_token :: proc(app: ^App) -> string {
	path := token_path(app)
	if path == nil do return ""
	size: uint
	data := sdl.LoadFile(path, &size)
	if data == nil do return ""
	defer sdl.free(data)
	return strings.clone(string(([^]u8)(data)[:size]))
}

save_token :: proc(app: ^App) {
	path := token_path(app)
	if path == nil do return
	buf: [4096]u8
	n := net.token(raw_data(buf[:]), len(buf))
	if n == 0 do return
	if !sdl.SaveFile(path, raw_data(buf[:]), uint(n)) {
		log.warnf("couldn't save the server token: %s", sdl.GetError())
	}
}
