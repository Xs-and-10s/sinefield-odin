/*
Per-platform entry points. Each one ends up in sdl.EnterAppMainCallbacks.

Desktop  Odin's runtime provides C `main`, sets up the runtime, then calls
         `main` below.

iOS      Built with -build-mode:static -no-entry-point. A three-line
         ios/main.c calls `sinefield_main`, which starts the Odin runtime by
         hand and hands control to SDL_RunApp. SDL_RunApp calls
         UIApplicationMain, and once UIKit has launched, SDL calls
         `ios_sdl_main`, which enters the callbacks.
         (This mirrors what SDL_main.h does in C with SDL_MAIN_USE_CALLBACKS.)

Android  Not wired up yet. See README, "Adding Android later".
*/
package sinefield

import "base:runtime"
import "core:c"
import "core:os"
import sdl "vendor:sdl3"

_ :: runtime // used only on iOS; keeps -vet happy on desktop
_ :: c
_ :: os // used only on desktop

main :: proc() {
	when !IS_MOBILE {
		os.exit(int(sdl.EnterAppMainCallbacks(0, nil, app_init, app_iterate, app_event, app_quit)))
	}
}

when IS_IOS {
	@(export, link_name="sinefield_main")
	sinefield_main :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
		context = runtime.default_context()
		// With -no-entry-point nothing else runs Odin's startup (global
		// initializers, @(init) procs). The runtime documents calling this
		// yourself when you own the entry point.
		runtime._startup_runtime()
		// SDL's C header declares the main function as returning int, but some
		// Odin releases' vendor:sdl3 declare sdl.main_func with no return.
		// Both are the same pointer at the C level, so transmute to whatever
		// this compiler's bindings say.
		return sdl.RunApp(argc, argv, transmute(sdl.main_func)rawptr(ios_sdl_main), nil)
	}

	ios_sdl_main :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
		return sdl.EnterAppMainCallbacks(argc, argv, app_init, app_iterate, app_event, app_quit)
	}
}
