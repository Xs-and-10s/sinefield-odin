/*
Haptics the game asks for, and the silent menus: a chime on a button, then the
tone eases in on the center line once a run starts.
*/
package sim_test

import "core:math"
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
menu_is_silent_then_tone_eases_in :: proc(t: ^testing.T) {
	src := game.Tone_Source{center = 0.5, target = 0.5, alive = true, menu = true}
	for x in 0 ..< 100 {
		_, g := game.tone_at(src, f64(x) * 0.37)
		testing.expect(t, g == 0, "the menus should be silent")
	}

	// A run starts at a few different points in the ball's swing.
	for run_start in ([?]f64{3.0, 3.1, 3.5, 3.9}) {
		tone_in := game.tone_in_time(run_start)
		testing.expectf(t, tone_in >= run_start + game.TONE_IN_GAP, "tone came in on the chime (start %.2f)", run_start)
		testing.expectf(t, tone_in < run_start + game.TONE_IN_GAP + 0.5 / game.FREQUENCY_HZ + 1e-9, "tone waited past the next crossing (start %.2f)", run_start)
		testing.expectf(t, abs(math.sin(f32(tone_in) * game.FREQUENCY_HZ * math.TAU)) < 0.001, "tone should come in on the center line (start %.2f)", run_start)

		src = {center = 0.5, target = 0.5, alive = true, tone_in = tone_in}
		_, before := game.tone_at(src, tone_in - 0.01)
		_, part := game.tone_at(src, tone_in + game.TONE_FADE_IN / 2)
		_, full := game.tone_at(src, tone_in + game.TONE_FADE_IN + 0.3)
		testing.expect(t, before == 0, "no tone before it comes in")
		testing.expect(t, part > 0 && part < full, "the tone should ease in")
	}
}

@(test)
menu_buttons_chime :: proc(t: ^testing.T) {
	s := new(game.State)
	defer free(s)
	s.aspect = 393.0 / 852.0
	game.update(s, DT)
	tap(s, game.menu_button_rect(s, .Solo))
	chimed := false
	for e in s.sfx[:s.sfx_count] do if e.kind == .Chime do chimed = true
	testing.expect(t, chimed, "SOLO should chime")
	testing.expect(t, s.run_start == s.time, "the run should remember when it started")
}
