/*
Haptics: what the game wants the phone to feel like. The game only asks;
the app drains `s.haptics` every frame and plays them on the device
(src/haptics.odin: UIKit feedback generators on iOS, nothing elsewhere yet).

Like sounds, haptics fire when the thing is seen and heard: a mine's buzz
comes when its explosion appears (after its fuse), not when it was lit.
*/
package game

Haptic_Kind :: enum {
	Tap,          // a menu button: a light, crisp tick
	Bonus,        // +5 pickup: a soft bump
	Shield_Up,    // the shield pickup: iOS's "success" double tap
	Near_Miss,    // a mine passed very close: a sharp rigid tick
	Shield_Break, // the shield takes a hit: a thud and a short rumble
	Mine,         // a mine blowing up (chains): medium, bigger mines harder
	Death,        // the ball explodes: a hard hit and a long rumble
}

Haptic :: struct {
	kind:      Haptic_Kind,
	intensity: f32, // 0..1; used by the impact kinds
}

// Mines in a big chain go off a frame or two apart. Buzzing for every one
// turns into a mush (and the Taptic Engine drops some anyway), so mine
// haptics are spaced at least this far apart.
HAPTIC_MINE_GAP :: 0.06 // seconds

play_haptic :: proc(s: ^State, kind: Haptic_Kind, intensity: f32 = 1) {
	if kind == .Mine {
		if s.fx_time < s.next_mine_haptic do return
		s.next_mine_haptic = s.fx_time + HAPTIC_MINE_GAP
	}
	if s.haptic_count < len(s.haptics) {
		s.haptics[s.haptic_count] = {kind = kind, intensity = clamp(intensity, 0, 1)}
		s.haptic_count += 1
	}
}
