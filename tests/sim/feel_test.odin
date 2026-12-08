/*
Haptics the game asks for, and the menu tone: three swings ending on a peak,
then quiet until a run starts.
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
menu_tone_plays_its_swings :: proc(t: ^testing.T) {
	src := game.Tone_Source{center = 0.5, target = 0.5, alive = true, menu = true, menu_start = -1}
	_, waiting := game.tone_at(src, 0.2)
	testing.expect(t, waiting == 0, "the tone should wait until sound is really playing")

	src.menu_start = 2.0
	cycles := f64(game.MENU_TONE_CYCLES) / game.FREQUENCY_HZ
	end := game.menu_tone_end(src.menu_start)
	testing.expect(t, end >= 2.0 + cycles && end < 2.0 + cycles + 1 / game.FREQUENCY_HZ, "at least the full swings, then the next peak")
	testing.expectf(t, math.sin(f32(end) * game.FREQUENCY_HZ * math.TAU) < -0.999, "should end at the top of a swing (end %.3f)", end)
	_, before := game.tone_at(src, 1.9)
	_, early := game.tone_at(src, 2.0 + 0.3)
	_, late := game.tone_at(src, end - 0.1)
	_, after := game.tone_at(src, end + 0.001)
	_, later := game.tone_at(src, 30)
	testing.expect(t, before == 0, "no tone before it starts")
	testing.expect(t, early > 0 && late > 0, "the tone should sound through every swing")
	testing.expect(t, after == 0 && later == 0, "the tone should stay silent on the menu afterwards")

	src.menu = false // a run has started
	_, playing := game.tone_at(src, 30)
	testing.expect(t, playing > 0, "the tone should come back once a run starts")
}
