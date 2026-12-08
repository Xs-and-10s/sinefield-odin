/*
Just enough of the Objective-C runtime to call a few UIKit, AVFoundation and
Core Haptics methods from Odin on iOS (audio_latency.odin, haptics.odin).

The runtime is already loaded in every iOS app, but the Xcode project doesn't
link libobjc, so Odin's objc intrinsics fail to link. Look the three
functions up at runtime with dlsym instead (libSystem is always linked).
*/
package sinefield

when IS_IOS {
	foreign import libsystem "system:System"

	@(default_calling_convention = "c")
	foreign libsystem {
		dlsym  :: proc(handle: rawptr, symbol: cstring) -> rawptr ---
		dlopen :: proc(path: cstring, mode: i32) -> rawptr ---
	}

	RTLD_DEFAULT :: rawptr(~uintptr(1)) // (void *)-2 on Apple platforms
	RTLD_NOW     :: 0x2

	// objc_msgSend, cast to the signature of the method being called. On
	// arm64 there are no _stret/_fpret variants to worry about.
	Msg_Id  :: #type proc "c" (self: rawptr, sel: rawptr) -> rawptr
	Msg_F64 :: #type proc "c" (self: rawptr, sel: rawptr) -> f64

	Objc :: struct {
		msg_send:     rawptr,
		send:         Msg_Id,
		lookup_class: proc "c" (name: cstring) -> rawptr,
		sel:          proc "c" (name: cstring) -> rawptr,
	}

	objc: Objc

	// Fills `objc` the first time; false if the runtime can't be found.
	objc_load :: proc() -> bool {
		if objc.msg_send != nil do return true
		msg_send := dlsym(RTLD_DEFAULT, "objc_msgSend")
		look_up_class := dlsym(RTLD_DEFAULT, "objc_lookUpClass")
		register_name := dlsym(RTLD_DEFAULT, "sel_registerName")
		if msg_send == nil || look_up_class == nil || register_name == nil do return false
		objc = {
			msg_send     = msg_send,
			send         = (Msg_Id)(msg_send),
			lookup_class = (proc "c" (name: cstring) -> rawptr)(look_up_class),
			sel          = (proc "c" (name: cstring) -> rawptr)(register_name),
		}
		return true
	}
}
