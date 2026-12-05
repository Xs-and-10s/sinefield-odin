/*
Odin side of the SpacetimeDB bridge (bridge/, a Rust static library).

Everything here is called from the main thread. The bridge talks to the
server on its own thread and queues what happens as Events; drain them once a
frame with poll. See bridge/src/lib.rs for what each call does.

Linking: on desktop, scripts/run_desktop.sh builds the bridge into
build/bridge/ and adds it to the linker path. On iOS, Xcode links
libsinefield_bridge.a next to the Odin library (ios/project.yml). Build with
-define:SINEFIELD_NET=false to leave the network out entirely: every call
then fails and the Daily Race says OFFLINE.
*/
package net

import "core:c"

ENABLED :: #config(SINEFIELD_NET, true)

Event_Kind :: enum i32 {
	None          = 0,
	Connected     = 1,
	Disconnected  = 2,
	Connect_Error = 3,
	Daily_Ready   = 4,
	Daily_Error   = 5,
	Run_Saved     = 6,
	Run_Rejected  = 7,
}

TEXT :: 128
NAME :: 24

// Mirrors SfEvent.
Event :: struct {
	kind: Event_Kind,
	day:  u32,
	seed: u64,
	text: [TEXT]u8,
}

// Mirrors SfRun.
Run :: struct {
	name:     [NAME]u8,
	distance: f32,
	score:    u32,
	color:    u8,
	me:       u8,
	path_len: u32,
}

#assert(size_of(Event) == 144)
#assert(size_of(Run) == 40)

// A NUL-terminated byte array as a string.
str :: proc(b: []u8) -> string {
	for ch, i in b do if ch == 0 do return string(b[:i])
	return string(b)
}

when ENABLED {
	when ODIN_OS == .Linux {
		foreign import bridge {"system:sinefield_bridge", "system:ssl", "system:crypto"}
	} else when ODIN_OS == .Darwin {
		foreign import bridge {
			"system:sinefield_bridge",
			"system:Security.framework",
			"system:CoreFoundation.framework",
			"system:SystemConfiguration.framework",
		}
	} else {
		foreign import bridge "system:sinefield_bridge"
	}

	@(default_calling_convention = "c", link_prefix = "sf_")
	foreign bridge {
		connect      :: proc(uri, database, token: cstring) -> c.int ---
		disconnect   :: proc() ---
		poll         :: proc(out: ^Event) -> c.int ---
		token        :: proc(buf: [^]u8, cap: c.size_t) -> c.size_t ---
		start_daily  :: proc() -> c.int ---
		submit_run   :: proc(day: u32, distance: f32, score: u32, path: [^]u8, path_len: c.size_t) -> c.int ---
		board        :: proc(day: u32, out: [^]Run, max: c.size_t, rank, total: ^u32) -> c.size_t ---
		pick_ghosts  :: proc(day: u32) -> c.size_t ---
		ghost        :: proc(i: c.size_t, info: ^Run, path: [^]u8, cap: c.size_t) -> c.int ---
	}
} else {
	connect     :: proc(uri, database, token: cstring) -> c.int { return 0 }
	disconnect  :: proc() {}
	poll        :: proc(out: ^Event) -> c.int { return 0 }
	token       :: proc(buf: [^]u8, cap: c.size_t) -> c.size_t { return 0 }
	start_daily :: proc() -> c.int { return 0 }
	submit_run  :: proc(day: u32, distance: f32, score: u32, path: [^]u8, path_len: c.size_t) -> c.int { return 0 }
	board       :: proc(day: u32, out: [^]Run, max: c.size_t, rank, total: ^u32) -> c.size_t { return 0 }
	pick_ghosts :: proc(day: u32) -> c.size_t { return 0 }
	ghost       :: proc(i: c.size_t, info: ^Run, path: [^]u8, cap: c.size_t) -> c.int { return 0 }
}
