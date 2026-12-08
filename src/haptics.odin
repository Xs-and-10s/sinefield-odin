/*
Plays the game's haptics (game/haptics.odin says what and when).

iOS has two kinds, and the game uses both:

	taps    UIKit feedback generators (UIImpactFeedbackGenerator and
	        friends): one short, crisp bump. Menu buttons, pickups, near
	        misses, mine blasts.
	rumble  Core Haptics (CHHapticEngine): a continuous buzz whose strength
	        follows a curve, for crashes. The ball's death is a hard hit and
	        a long tumbling rumble; a shield break is a shorter one. Phones
	        without Core Haptics get a few heavy taps in a row instead.

Both are called through the Objective-C runtime (objc_ios.odin), so the
Xcode project needs no new frameworks: Core Haptics is dlopen'ed. Both
respect Settings > Sounds & Haptics > System Haptics, and do nothing on
devices without a Taptic Engine (iPads). SDL's haptic API only drives game
controllers on iOS, not the phone itself.

Other platforms: nothing yet. On Android, SDL can open the phone's vibrator
as a haptic device (SDL_OpenHaptic, SDL_PlayHapticRumble); that goes here
when Android does.
*/
package sinefield

import "core:log"

import "game"

// A crash rumble: how long, how hard, and how "sharp" (0 = deep and
// rumbly, 1 = crisp and buzzy). The strength follows RUMBLE_SHAPE.
Rumble :: struct {
	seconds:   f64,
	intensity: f32,
	sharpness: f32,
	hit:       f32, // strength of the sharp transient at the very start
}

DEATH_RUMBLE        :: Rumble{seconds = 0.8, intensity = 1.0, sharpness = 0.12, hit = 1.0}
SHIELD_BREAK_RUMBLE :: Rumble{seconds = 0.3, intensity = 0.7, sharpness = 0.3, hit = 0.8}

// Strength over the rumble, (time 0..1, strength 0..1): an explosion that
// tumbles and dies away, not a smooth fade.
RUMBLE_SHAPE :: [?][2]f32{
	{0.00, 1.00}, {0.08, 0.55}, {0.14, 0.90}, {0.22, 0.45}, {0.30, 0.70},
	{0.42, 0.30}, {0.55, 0.42}, {0.75, 0.12}, {1.00, 0.00},
}

// Without Core Haptics: a heavy tap that echoes out. Offsets in seconds.
FALLBACK_RUMBLE :: [?]Haptic_Step{
	{at = 0.00, style = .Heavy,  intensity = 1.0},
	{at = 0.09, style = .Heavy,  intensity = 0.65},
	{at = 0.22, style = .Medium, intensity = 0.4},
	{at = 0.40, style = .Soft,   intensity = 0.25},
}

// UIImpactFeedbackStyle, in UIKit's order.
Impact_Style :: enum i64 {
	Light,
	Medium,
	Heavy,
	Soft,
	Rigid,
}

Haptic_Step :: struct {
	at:        f64, // seconds from now
	style:     Impact_Style,
	intensity: f32,
}

Pending_Haptic :: struct {
	at_ns:     u64,
	style:     Impact_Style,
	intensity: f32,
}

Haptics :: struct {
	impact:       [Impact_Style]rawptr, // UIImpactFeedbackGenerator, one per style
	notification: rawptr,               // UINotificationFeedbackGenerator
	engine:       rawptr,               // CHHapticEngine, or nil without Core Haptics
	death:        rawptr,               // CHHapticPattern for DEATH_RUMBLE
	shield_break: rawptr,               // CHHapticPattern for SHIELD_BREAK_RUMBLE
	tried:        bool,
	ready:        bool,
	pending:      [8]Pending_Haptic,
	pending_len:  int,
}

// Plays what the game asked for this frame, and any fallback taps that are
// now due. Call once per frame, after game.update.
haptics_pump :: proc(h: ^Haptics, s: ^game.State, now_ns: u64) {
	requests := s.haptics[:s.haptic_count]
	s.haptic_count = 0
	if !haptics_init(h) do return

	for r in requests {
		switch r.kind {
		case .Tap:          impact(h, .Light, r.intensity)
		case .Bonus:        impact(h, .Soft, r.intensity)
		case .Near_Miss:    impact(h, .Rigid, r.intensity)
		case .Mine:         impact(h, .Medium, r.intensity)
		case .Shield_Up:    notify_success(h)
		case .Shield_Break: if !rumble(h, h.shield_break) do impact(h, .Heavy, r.intensity)
		case .Death:        if !rumble(h, h.death) do schedule_fallback(h, now_ns)
		}
	}

	// Due fallback taps fire; the rest wait.
	kept := 0
	for p in h.pending[:h.pending_len] {
		if p.at_ns <= now_ns {
			impact(h, p.style, p.intensity)
		} else {
			h.pending[kept] = p
			kept += 1
		}
	}
	h.pending_len = kept
}

schedule_fallback :: proc(h: ^Haptics, now_ns: u64) {
	for step in FALLBACK_RUMBLE {
		if h.pending_len == len(h.pending) do break
		h.pending[h.pending_len] = {
			at_ns     = now_ns + u64(step.at * 1e9),
			style     = step.style,
			intensity = step.intensity,
		}
		h.pending_len += 1
	}
}

// Drops anything scheduled, e.g. when the app goes to the background.
haptics_clear :: proc(h: ^Haptics) {
	h.pending_len = 0
}

when IS_IOS {
	// objc_msgSend, cast to each method's signature.
	Msg_Id_I64       :: #type proc "c" (self, sel: rawptr, x: i64) -> rawptr
	Msg_Void_F64     :: #type proc "c" (self, sel: rawptr, x: f64)
	Msg_Bool         :: #type proc "c" (self, sel: rawptr) -> bool
	Msg_Bool_Err     :: #type proc "c" (self, sel: rawptr, err: ^rawptr) -> bool
	Msg_Id_Err       :: #type proc "c" (self, sel: rawptr, err: ^rawptr) -> rawptr
	Msg_Set_Bool     :: #type proc "c" (self, sel: rawptr, x: bool)
	Msg_Id_Id_Err    :: #type proc "c" (self, sel: rawptr, a: rawptr, err: ^rawptr) -> rawptr
	Msg_Bool_F64_Err :: #type proc "c" (self, sel: rawptr, t: f64, err: ^rawptr) -> bool
	Msg_Array        :: #type proc "c" (self, sel: rawptr, objects: [^]rawptr, count: uint) -> rawptr
	Msg_Param        :: #type proc "c" (self, sel: rawptr, id: rawptr, value: f32) -> rawptr
	Msg_Point        :: #type proc "c" (self, sel: rawptr, time: f64, value: f32) -> rawptr
	Msg_Curve        :: #type proc "c" (self, sel: rawptr, id: rawptr, points: rawptr, time: f64) -> rawptr
	Msg_Transient    :: #type proc "c" (self, sel: rawptr, type: rawptr, params: rawptr, time: f64) -> rawptr
	Msg_Continuous   :: #type proc "c" (self, sel: rawptr, type: rawptr, params: rawptr, time, duration: f64) -> rawptr
	Msg_Pattern      :: #type proc "c" (self, sel: rawptr, events: rawptr, curves: rawptr, err: ^rawptr) -> rawptr

	UI_NOTIFICATION_SUCCESS :: 0 // UINotificationFeedbackTypeSuccess

	haptics_init :: proc(h: ^Haptics) -> bool {
		if h.tried do return h.ready
		h.tried = true
		if !objc_load() do return false
		impact_class := objc.lookup_class("UIImpactFeedbackGenerator")
		notify_class := objc.lookup_class("UINotificationFeedbackGenerator")
		if impact_class == nil || notify_class == nil do return false

		for style in Impact_Style {
			g := objc_alloc(impact_class)
			g = (Msg_Id_I64)(objc.msg_send)(g, objc.sel("initWithStyle:"), i64(style))
			objc.send(g, objc.sel("prepare")) // wakes the Taptic Engine so the first buzz isn't late
			h.impact[style] = g // kept for the app's lifetime
		}
		h.notification = objc.send(objc_alloc(notify_class), objc.sel("init"))
		objc.send(h.notification, objc.sel("prepare"))

		core_haptics_init(h)
		h.ready = true
		return true
	}

	objc_alloc :: proc(class: rawptr) -> rawptr {
		return objc.send(class, objc.sel("alloc"))
	}

	// Sets up the rumble engine and patterns; leaves h.engine nil if this
	// phone can't (then crashes use FALLBACK_RUMBLE).
	core_haptics_init :: proc(h: ^Haptics) {
		if dlopen("/System/Library/Frameworks/CoreHaptics.framework/CoreHaptics", RTLD_NOW) == nil do return
		engine_class := objc.lookup_class("CHHapticEngine")
		if engine_class == nil do return
		caps := objc.send(engine_class, objc.sel("capabilitiesForHardware"))
		if caps == nil || !(Msg_Bool)(objc.msg_send)(caps, objc.sel("supportsHaptics")) {
			log.info("haptics: no Core Haptics here, crashes use taps")
			return
		}

		err: rawptr
		engine := (Msg_Id_Err)(objc.msg_send)(objc_alloc(engine_class), objc.sel("initAndReturnError:"), &err)
		if engine == nil do return
		// Haptics only: the game makes its own sound. Let iOS stop the engine
		// while it's idle (saves power); rumble() starts it again.
		// (Swift calls the second one isAutoShutdownEnabled; in Objective-C
		// that's only the getter's name.) Check first: an unknown selector
		// throws and kills the app.
		set_bool_if_known(engine, "setPlaysHapticsOnly:", true)
		set_bool_if_known(engine, "setAutoShutdownEnabled:", true)

		h.death = make_rumble(DEATH_RUMBLE)
		h.shield_break = make_rumble(SHIELD_BREAK_RUMBLE)
		if h.death == nil || h.shield_break == nil {
			log.warn("haptics: couldn't build the rumble patterns; crashes use taps")
			return
		}
		h.engine = engine
		log.info("haptics: Core Haptics rumble ready")
	}

	set_bool_if_known :: proc(obj: rawptr, selector: cstring, value: bool) {
		sel := objc.sel(selector)
		Msg_Responds :: #type proc "c" (self, sel: rawptr, query: rawptr) -> bool
		if !(Msg_Responds)(objc.msg_send)(obj, objc.sel("respondsToSelector:"), sel) {
			log.warnf("haptics: CHHapticEngine has no %s; skipped", selector)
			return
		}
		(Msg_Set_Bool)(objc.msg_send)(obj, sel, value)
	}

	// A string constant exported by Core Haptics, e.g. CHHapticEventTypeHapticContinuous.
	ch_string :: proc(name: cstring) -> rawptr {
		p := (^rawptr)(dlsym(RTLD_DEFAULT, name))
		return p == nil ? nil : p^
	}

	ns_array :: proc(objects: []rawptr) -> rawptr {
		return (Msg_Array)(objc.msg_send)(objc.lookup_class("NSArray"), objc.sel("arrayWithObjects:count:"),
			raw_data(objects), uint(len(objects)))
	}

	ch_param :: proc(class, id: rawptr, value: f32) -> rawptr {
		return (Msg_Param)(objc.msg_send)(objc_alloc(class), objc.sel("initWithParameterID:value:"), id, value)
	}

	// A transient hit at the start, then a continuous rumble whose intensity
	// follows RUMBLE_SHAPE. Built once; kept for the app's lifetime.
	make_rumble :: proc(r: Rumble) -> rawptr {
		continuous  := ch_string("CHHapticEventTypeHapticContinuous")
		transient   := ch_string("CHHapticEventTypeHapticTransient")
		p_intensity := ch_string("CHHapticEventParameterIDHapticIntensity")
		p_sharpness := ch_string("CHHapticEventParameterIDHapticSharpness")
		d_intensity := ch_string("CHHapticDynamicParameterIDHapticIntensityControl")
		if continuous == nil || transient == nil || p_intensity == nil || p_sharpness == nil || d_intensity == nil do return nil

		param_class   := objc.lookup_class("CHHapticEventParameter")
		event_class   := objc.lookup_class("CHHapticEvent")
		point_class   := objc.lookup_class("CHHapticParameterCurveControlPoint")
		curve_class   := objc.lookup_class("CHHapticParameterCurve")
		pattern_class := objc.lookup_class("CHHapticPattern")
		if param_class == nil || event_class == nil || point_class == nil || curve_class == nil || pattern_class == nil do return nil

		hit_params := []rawptr{ch_param(param_class, p_intensity, r.hit), ch_param(param_class, p_sharpness, 0.7)}
		hit := (Msg_Transient)(objc.msg_send)(objc_alloc(event_class), objc.sel("initWithEventType:parameters:relativeTime:"),
			transient, ns_array(hit_params), 0)

		body_params := []rawptr{ch_param(param_class, p_intensity, r.intensity), ch_param(param_class, p_sharpness, r.sharpness)}
		body := (Msg_Continuous)(objc.msg_send)(objc_alloc(event_class), objc.sel("initWithEventType:parameters:relativeTime:duration:"),
			continuous, ns_array(body_params), 0, r.seconds)

		shape := RUMBLE_SHAPE
		points: [len(RUMBLE_SHAPE)]rawptr
		for pt, i in shape {
			points[i] = (Msg_Point)(objc.msg_send)(objc_alloc(point_class), objc.sel("initWithRelativeTime:value:"),
				f64(pt[0]) * r.seconds, pt[1])
		}
		curve := (Msg_Curve)(objc.msg_send)(objc_alloc(curve_class), objc.sel("initWithParameterID:controlPoints:relativeTime:"),
			d_intensity, ns_array(points[:]), 0)
		if hit == nil || body == nil || curve == nil do return nil

		events := []rawptr{hit, body}
		curves := []rawptr{curve}
		err: rawptr
		return (Msg_Pattern)(objc.msg_send)(objc_alloc(pattern_class), objc.sel("initWithEvents:parameterCurves:error:"),
			ns_array(events), ns_array(curves), &err)
	}

	// Plays a rumble pattern now. False if there's no Core Haptics or it
	// failed, so the caller can fall back to taps.
	rumble :: proc(h: ^Haptics, pattern: rawptr) -> bool {
		if h.engine == nil || pattern == nil do return false
		err: rawptr
		// The engine stops in the background and when idle; starting a
		// running engine is harmless.
		if !(Msg_Bool_Err)(objc.msg_send)(h.engine, objc.sel("startAndReturnError:"), &err) do return false
		player := (Msg_Id_Id_Err)(objc.msg_send)(h.engine, objc.sel("createPlayerWithPattern:error:"), pattern, &err)
		if player == nil do return false
		return (Msg_Bool_F64_Err)(objc.msg_send)(player, objc.sel("startAtTime:error:"), 0, &err) // 0 = CHHapticTimeImmediate
	}

	impact :: proc(h: ^Haptics, style: Impact_Style, intensity: f32) {
		g := h.impact[style]
		if g == nil do return
		(Msg_Void_F64)(objc.msg_send)(g, objc.sel("impactOccurredWithIntensity:"), f64(intensity))
		objc.send(g, objc.sel("prepare")) // likely another one soon
	}

	notify_success :: proc(h: ^Haptics) {
		if h.notification == nil do return
		(Msg_Id_I64)(objc.msg_send)(h.notification, objc.sel("notificationOccurred:"), UI_NOTIFICATION_SUCCESS)
		objc.send(h.notification, objc.sel("prepare"))
	}
} else {
	haptics_init :: proc(h: ^Haptics) -> bool { return false }
	rumble :: proc(h: ^Haptics, pattern: rawptr) -> bool { return false }
	impact :: proc(h: ^Haptics, style: Impact_Style, intensity: f32) {}
	notify_success :: proc(h: ^Haptics) {}
}
