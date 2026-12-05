/*
How late is the sound? On iOS, AVAudioSession knows: the output route's
latency (tiny on the speaker, ~150 ms or more on Bluetooth headphones) plus
the hardware I/O buffer. The game uses it to line sound up with the picture.

The route changes when headphones connect or disconnect, so the app checks
again every second; it's two property reads.
*/
package sinefield

import "core:log"

import "game"

LATENCY_CHECK_SECONDS :: 1.0

when IS_IOS {
	// The Objective-C runtime is already loaded in every iOS app, but the
	// Xcode project doesn't link libobjc, so Odin's objc intrinsics fail to
	// link. Look the three functions up at runtime with dlsym instead
	// (libSystem is always linked).
	foreign import libsystem "system:System"

	@(default_calling_convention = "c")
	foreign libsystem {
		dlsym :: proc(handle: rawptr, symbol: cstring) -> rawptr ---
	}

	RTLD_DEFAULT :: rawptr(~uintptr(1)) // (void *)-2 on Apple platforms

	Msg_Id  :: #type proc "c" (self: rawptr, sel: rawptr) -> rawptr
	Msg_F64 :: #type proc "c" (self: rawptr, sel: rawptr) -> f64

	// Seconds of output latency (route + I/O buffer), or ok = false if
	// AVAudioSession isn't reachable.
	route_latency :: proc() -> (seconds: f64, ok: bool) {
		@(static) msg_send, look_up_class, register_name: rawptr
		if msg_send == nil {
			msg_send = dlsym(RTLD_DEFAULT, "objc_msgSend")
			look_up_class = dlsym(RTLD_DEFAULT, "objc_lookUpClass")
			register_name = dlsym(RTLD_DEFAULT, "sel_registerName")
		}
		if msg_send == nil || look_up_class == nil || register_name == nil do return 0, false

		lookup := (proc "c" (name: cstring) -> rawptr)(look_up_class)
		sel := (proc "c" (name: cstring) -> rawptr)(register_name)
		send_id := (Msg_Id)(msg_send)
		send_f64 := (Msg_F64)(msg_send) // arm64: doubles come back in d0, no _fpret variant

		class := lookup("AVAudioSession")
		if class == nil do return 0, false
		session := send_id(class, sel("sharedInstance"))
		if session == nil do return 0, false
		output := send_f64(session, sel("outputLatency"))
		io := send_f64(session, sel("IOBufferDuration"))
		return output + io, true
	}
} else {
	route_latency :: proc() -> (seconds: f64, ok: bool) {
		return 0, false
	}
}

update_audio_latency :: proc(app: ^App, now_ns: u64) {
	if now_ns < app.next_latency_check do return
	app.next_latency_check = now_ns + u64(LATENCY_CHECK_SECONDS * 1e9)
	seconds, ok := route_latency()
	if !ok do return
	if abs(seconds - app.last_latency) > 0.005 {
		app.last_latency = seconds
		sync := game.set_audio_latency(seconds)
		log.infof("audio route latency %.0f ms -> audio_sync %.0f ms", seconds * 1000, sync * 1000)
	}
}
