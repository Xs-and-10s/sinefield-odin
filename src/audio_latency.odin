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
	// Seconds of output latency (route + I/O buffer), or ok = false if
	// AVAudioSession isn't reachable.
	route_latency :: proc() -> (seconds: f64, ok: bool) {
		if !objc_load() do return 0, false
		send_f64 := (Msg_F64)(objc.msg_send) // arm64: doubles come back in d0, no _fpret variant

		class := objc.lookup_class("AVAudioSession")
		if class == nil do return 0, false
		session := objc.send(class, objc.sel("sharedInstance"))
		if session == nil do return 0, false
		output := send_f64(session, objc.sel("outputLatency"))
		io := send_f64(session, objc.sel("IOBufferDuration"))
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
