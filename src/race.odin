/*
Live race glue: carries the game's lobby requests to the bridge, sends
progress reports, and hands the game the server's view of its lobby every
frame. Called from net_pump.
*/
package sinefield

import "core:c"
import "core:log"

import "game"
import "net"

race_pump :: proc(app: ^App) {
	n := &app.net
	s := &app.game

	if s.race_request != .None {
		switch n.state {
		case .Online:
			req := s.race_request
			s.race_request = .None
			ok: c.int
			switch req {
			case .None:
			case .Quick:   ok = net.quick_race()
			case .Private: ok = net.create_private()
			case .Join:
				code: [game.CODE_LEN + 1]u8
				copy(code[:], s.code_entry[:])
				ok = net.join_code(cstring(raw_data(code[:])))
			case .Leave:   ok = net.leave_lobby()
			case .Vote:    ok = net.set_ready(1)
			case .Unvote:  ok = net.set_ready(0)
			case .Rematch: ok = net.rematch()
			}
			if ok == 0 && req != .Leave do game.race_failed(s, "OFFLINE")
		case .Connecting:
		case .Off:
			if s.race_request == .Leave {
				s.race_request = .None // nothing to leave
			} else {
				net_connect(app)
			}
		}
	}

	if s.report_pending {
		s.report_pending = false
		if n.state == .Online && s.mode == .Race {
			alive: c.int = s.phase == .Playing ? 1 : 0
			y := game.quantize_y(game.ball_y(s))
			net.report(s.race_no, s.run_distance, y, alive, u32(max(game.total_score(s), 0)))
		}
	}

	view: game.Lobby_View
	if n.state == .Online do read_lobby(&view)
	game.set_lobby(s, view)
}

read_lobby :: proc(v: ^game.Lobby_View) {
	l: net.Lobby
	if net.lobby(&l) == 0 do return
	v.joined = true
	copy(v.code[:], l.code[:game.CODE_LEN])
	v.public = l.public != 0
	v.state = game.Lobby_State(l.state)
	v.race, v.seed = l.race, l.seed
	v.countdown, v.auto_start = l.countdown, l.auto_start

	members: [game.MAX_RACERS]net.Member
	count := int(net.members(raw_data(members[:]), len(members)))
	for &m, i in members[:count] {
		r := &v.racers[i]
		r.name_len = copy(r.name[:], net.str(m.name[:]))
		r.color, r.me, r.ready, r.alive = m.color, m.me != 0, m.ready != 0, m.alive != 0
		r.distance, r.score = m.distance, int(m.score)
		r.y = f32(m.y) / 255
	}
	v.count = count
}

race_error :: proc(app: ^App, text: string) {
	log.warnf("net: race: %s", text)
	game.race_failed(&app.game, text)
}
