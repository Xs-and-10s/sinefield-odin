/*
Pickups: risk for reward.

	+5      worth BONUS_POINTS. Always placed right beside a mine, close
	        enough that grabbing it means threading past that mine.
	shield  absorbs the next mine you hit: the mine blows instead of you,
	        and you get SHIELD_GRACE seconds to get clear. Shields don't
	        stack (none spawn while you hold one), so it's a second chance,
	        not a way to bulldoze the field.

Both ride along with the minefield. Neither is needed to survive: the
guaranteed lane ignores them.
*/
package game

import "core:math"
import "core:math/rand"

MAX_PICKUPS  :: 8
MAX_POPUPS   :: 8

PICKUP_R     :: 0.032 // radius, fraction of the shorter screen side
PICKUP_GRAB  :: 1.25  // how generous the grab is, relative to the drawn size
PICKUP_GAP   :: 0.35  // space between mine and pickup, in ball sizes; smaller is riskier

BONUS_POINTS :: 5
BONUS_FIRST  :: 4.0  // seconds into a run before the first +5
BONUS_EVERY  :: [2]f32{5, 9}  // seconds between them (random in range)

SHIELD_FIRST :: 20.0 // seconds into a run: lands as the density ramp bites
SHIELD_EVERY :: [2]f32{25, 35} // seconds until the next one, counted from when
                                // one spawns (if missed) or breaks (if used)
SHIELD_GRACE :: 0.8  // seconds of invulnerability after a shield pops

POPUP_LIFE   :: 0.8

Pickup_Kind :: enum {
	Bonus,
	Shield,
}

Pickup :: struct {
	kind:  Pickup_Kind,
	x, y:  f32,
	alive: bool,
}

Popup :: struct {
	text:  string,
	x, y:  f32,
	age:   f32,
	alive: bool,
}

Pickups :: struct {
	items:        [MAX_PICKUPS]Pickup,
	popups:       [MAX_POPUPS]Popup,
	next_bonus:   f32, // run time of the next +5
	next_shield:  f32,
	shield:       bool,
	invulnerable: f32, // seconds left
	bonus:        int, // points from +5s
}

pickups_init :: proc(s: ^State) {
	s.next_bonus = BONUS_FIRST
	s.next_shield = SHIELD_FIRST
}

schedule_shield :: proc(s: ^State) {
	s.next_shield = s.run_time + rand.float32_range(SHIELD_EVERY[0], SHIELD_EVERY[1])
}

pickup_r_h :: proc(s: ^State) -> f32 { return PICKUP_R * shorter(s) }

// Called right after a mine spawns, t seconds into the run's ramp: maybe put a
// pickup beside it. Uses the spawn's generator, after the field's own draws.
maybe_spawn_pickup :: proc(s: ^State, m: ^Mine, t: f32) {
	kind: Pickup_Kind
	switch {
	case !s.shield && t >= s.next_shield:
		kind = .Shield
		s.next_shield = t + rand.float32_range(SHIELD_EVERY[0], SHIELD_EVERY[1])
	case t >= s.next_bonus:
		kind = .Bonus
		s.next_bonus = t + rand.float32_range(BONUS_EVERY[0], BONUS_EVERY[1])
	case:
		return
	}

	r := pickup_r_h(s)
	off := m.half + r + PICKUP_GAP * 2 * ball_half_h(s)
	side: f32 = rand.float32() < 0.5 ? -1 : 1
	y := m.y + side * off
	if y < r || y > 1 - r do y = m.y - side * off
	if y < r || y > 1 - r do return

	for &p in s.items {
		if p.alive do continue
		p = {kind = kind, x = m.x, y = y, alive = true}
		return
	}
}

pickups_update :: proc(s: ^State, wdt: f32) {
	s.invulnerable = max(s.invulnerable - wdt, 0)

	bx, by := BALL_X * s.aspect, ball_y(s)
	reach := ball_half_h(s) + pickup_r_h(s) * PICKUP_GRAB
	for &p in s.items {
		if !p.alive do continue
		p.x -= s.speed * wdt
		if p.x < -0.1 {
			p.alive = false
			continue
		}
		if s.phase != .Playing do continue
		if abs(p.x * s.aspect - bx) < reach && abs(p.y - by) < reach {
			p.alive = false
			collect(s, p)
		}
	}

	for &pop in s.popups {
		if !pop.alive do continue
		pop.age += wdt
		pop.x -= s.speed * wdt
		if pop.age > POPUP_LIFE do pop.alive = false
	}
}

collect :: proc(s: ^State, p: Pickup) {
	switch p.kind {
	case .Bonus:
		s.bonus += BONUS_POINTS
		s.score_pop = 1
		play_sfx(s, .Chime, 0.45)
		play_haptic(s, .Bonus, 0.6)
		popup(s, "+5", p.x, p.y)
	case .Shield:
		s.shield = true
		play_sfx(s, .Shield_Up, 0.6)
		play_haptic(s, .Shield_Up)
		popup(s, "SHIELD", p.x, p.y)
	}
}

popup :: proc(s: ^State, text: string, x, y: f32) {
	oldest, oldest_age := 0, f32(-1)
	for pop, i in s.popups {
		if !pop.alive { oldest = i; break }
		if pop.age > oldest_age { oldest_age = pop.age; oldest = i }
	}
	s.popups[oldest] = {text = text, x = x, y = y, alive = true}
}

// 0..1 pulse for pickup and shield visuals.
pickup_pulse :: proc(s: ^State) -> f32 {
	return 0.5 + 0.5 * math.sin(f32(s.fx_time) * 7)
}
