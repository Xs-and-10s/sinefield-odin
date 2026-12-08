/*
Haptics the game asks for, and the menu tone: one swing, then quiet until a
run starts.
*/
package sim_test

import "core:testing"

import game "../../src/game"

has_haptic :: proc(s: ^game.State, kind: game.Haptic_Kind) -> bool {
	for h in s.haptics[:s.haptic_count] do if h.kind == kind do return true
	return false
}

@(test)
buttons_tap_and_empty_space_doesnt :: proc(t: ^testing.T) {
	s := new(game.State)
	defer free(s)
	s.aspect = 393.0 / 852.0
	game.update(s, DT)

	game.touch_down(s, 2, 0.5, 0.2) // empty space
	game.touch_up(s, 2)
	testing.expect(t, s.haptic_count == 0, "steering on the start screen shouldn't buzz")

	tap(s, game.menu_button_rect(s, .Race))
	testing.expect(t, has_haptic(s, .Tap), "RACE should tap")
	s.haptic_count = 0
	tap(s, game.menu_button_rect(s, .Race_Back))
	testing.expect(t, has_haptic(s, .Tap), "BACK should tap")
	s.haptic_count = 0
	tap(s, game.menu_button_rect(s, .Solo))
	testing.expect(t, s.phase == .Playing && has_haptic(s, .Tap), "SOLO should start the game and tap")
}

@(test)
death_rumbles_once_when_seen :: proc(t: ^testing.T) {
	s := new_state(393.0 / 852.0, 7)
	defer free(s)
	s.next_shield = 1e9
	deaths := 0
	for _ in 0 ..< 60 * 60 {
		game.update(s, DT)
		for h in s.haptics[:s.haptic_count] {
			if h.kind == .Death {
				deaths += 1
				testing.expect(t, s.phase == .Dead, "the death rumble should come with the blast, not before")
			}
		}
		s.haptic_count = 0 // the app drains them every frame
		if s.phase == .Dead && s.dead_time > 2 do break
	}
	testing.expectf(t, deaths == 1, "expected one death rumble, got %d", deaths)
}

@(test)
mine_haptics_are_spaced :: proc(t: ^testing.T) {
	s := new(game.State)
	defer free(s)
	for _ in 0 ..< 10 do game.play_haptic(s, .Mine, 0.5)
	testing.expect(t, s.haptic_count == 1, "a chain in one instant should buzz once")
	s.fx_time += game.HAPTIC_MINE_GAP
	game.play_haptic(s, .Mine, 0.5)
	testing.expect(t, s.haptic_count == 2, "the next mine after the gap should buzz")
}

@(test)
menu_tone_plays_one_swing :: proc(t: ^testing.T) {
	src := game.Tone_Source{center = 0.5, target = 0.5, alive = true, menu = true}
	_, start := game.tone_at(src, 0.2)
	testing.expect(t, start > 0, "the tone should sound during the first swing")
	_, after := game.tone_at(src, game.MENU_TONE_SECONDS + 0.01)
	testing.expect(t, after == 0, "the tone should be silent after the first swing")
	_, later := game.tone_at(src, 30)
	testing.expect(t, later == 0, "the tone should stay silent on the menu")

	src.menu = false // a run has started
	_, playing := game.tone_at(src, 30)
	testing.expect(t, playing > 0, "the tone should come back once a run starts")
}
