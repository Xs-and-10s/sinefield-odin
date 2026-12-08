/*
SDL3 "main callbacks" app. SDL owns the loop and calls these four procs:

	app_init     once, before anything else
	app_iterate  once per frame (vsync-paced here)
	app_event    for every event, including iOS/Android lifecycle events
	app_quit     once, then SDL calls SDL_Quit itself

Callbacks are the model SDL recommends for iOS and Android, where the OS owns
the run loop and a `for { poll; draw }` loop in main would fight it. The
same code runs unchanged on desktop.

Entry points live in entry.odin.
*/
package sinefield

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:log"
import "core:strings"
import sdl "vendor:sdl3"

import "game"
import "net"

IS_IOS     :: ODIN_PLATFORM_SUBTARGET_IOS
IS_ANDROID :: ODIN_PLATFORM_SUBTARGET == .Android
IS_MOBILE  :: IS_IOS || IS_ANDROID

App :: struct {
	// SDL calls us through "c" procs with no Odin context, so keep one here
	// and restore it at the top of every callback.
	ctx:        runtime.Context,
	window:     ^sdl.Window,
	renderer:   ^sdl.Renderer,
	last_ticks: u64,
	paused:     bool,
	audio:      game.Audio, // before `game`: after it, the name means the field
	haptics:    Haptics,
	game:       game.State,
	prefs_path: cstring, // settings file in the app's private folder
	next_latency_check: u64, // ns
	last_latency:       f64, // s
	net:                Net, // Daily Race connection (daily.odin)
}

app_init :: proc "c" (appstate: ^rawptr, argc: c.int, argv: [^]cstring) -> sdl.AppResult {
	context = runtime.default_context()
	context.logger = log.create_console_logger() // stderr: Xcode console on iOS

	app := new(App)
	app.ctx = context
	appstate^ = app

	if !sdl.SetAppMetadata("Sinefield", "0.1.0", "com.xsand10s.sinefield") {
		log.warnf("SDL_SetAppMetadata failed: %s", sdl.GetError()) // cosmetic; keep going
	}

	when !IS_MOBILE {
		// Turn mouse clicks into finger events so desktop exercises the
		// same touch path as the phone.
		sdl.SetHint(sdl.HINT_MOUSE_TOUCH_EVENTS, "1")
	}

	// Respect the ringer switch and mix with the player's music.
	sdl.SetHint(sdl.HINT_AUDIO_CATEGORY, "ambient")
	// Small device buffers so explosions land with the picture.
	sdl.SetHint(sdl.HINT_AUDIO_DEVICE_SAMPLE_FRAMES, game.AUDIO_DEVICE_FRAMES)

	if !sdl.Init({.VIDEO, .AUDIO}) {
		log.errorf("SDL_Init failed: %s", sdl.GetError())
		return .FAILURE
	}

	flags: sdl.WindowFlags = {.HIGH_PIXEL_DENSITY}
	when IS_MOBILE {
		flags += {.FULLSCREEN, .BORDERLESS}
	} else {
		flags += {.RESIZABLE}
	}
	// On iOS the size is ignored and the window fills the screen. On desktop
	// this is roughly an iPhone 15 in points, so layouts look about right.
	app.window = sdl.CreateWindow("Sinefield", 393, 852, flags)
	if app.window == nil {
		log.errorf("SDL_CreateWindow failed: %s", sdl.GetError())
		return .FAILURE
	}

	app.renderer = sdl.CreateRenderer(app.window, nil) // Metal on Apple
	if app.renderer == nil {
		log.errorf("SDL_CreateRenderer failed: %s", sdl.GetError())
		return .FAILURE
	}
	sdl.SetRenderVSync(app.renderer, 1)

	if !game.audio_init(&app.audio) {
		log.warnf("no audio: %s", sdl.GetError()) // play on in silence
	}
	load_settings(app)

	app.last_ticks = sdl.GetTicksNS()
	log.info("Sinefield started")
	return .CONTINUE
}

app_iterate :: proc "c" (appstate: rawptr) -> sdl.AppResult {
	app := (^App)(appstate)
	context = app.ctx

	now := sdl.GetTicksNS()
	dt := min(f64(now - app.last_ticks) / 1e9, 0.1) // clamp big gaps (debugger, background)
	app.last_ticks = now

	// iOS kills apps that render with Metal in the background.
	if app.paused do return .CONTINUE

	game.update(&app.game, dt)
	net_pump(app)
	game.draw(&app.game, app.renderer)
	update_audio_latency(app, now)
	game.audio_pump(&app.audio, &app.game)
	haptics_pump(&app.haptics, &app.game, now)
	if app.game.settings_dirty do save_settings(app)
	free_all(context.temp_allocator) // HUD text is formatted into temp memory
	return .CONTINUE
}

app_event :: proc "c" (appstate: rawptr, event: ^sdl.Event) -> sdl.AppResult {
	app := (^App)(appstate)
	context = app.ctx

	#partial switch event.type {
	case .QUIT:
		return .SUCCESS

	case .KEY_DOWN:
		// Escape on desktop, Back on Android.
		if event.key.key == sdl.K_ESCAPE || event.key.key == sdl.K_AC_BACK {
			return .SUCCESS
		}

	case .FINGER_DOWN:
		f := event.tfinger
		game.touch_down(&app.game, u64(f.fingerID), f.x, f.y)
	case .FINGER_MOTION:
		f := event.tfinger
		game.touch_move(&app.game, u64(f.fingerID), f.x, f.y)
	case .FINGER_UP, .FINGER_CANCELED:
		game.touch_up(&app.game, u64(event.tfinger.fingerID))

	// Lifecycle. With main callbacks SDL delivers these here right away, so
	// no SDL_AddEventWatch is needed.
	case .WINDOW_FOCUS_LOST:
		// A finger or mouse button released while we weren't looking would
		// otherwise stay "down" forever.
		game.clear_touches(&app.game)

	case .WILL_ENTER_BACKGROUND:
		app.paused = true
		game.clear_touches(&app.game)
		game.audio_pause(&app.audio, true)
		haptics_clear(&app.haptics)
		log.info("background")
	case .DID_ENTER_FOREGROUND:
		app.paused = false
		app.last_ticks = sdl.GetTicksNS()
		game.audio_pause(&app.audio, false)
		log.info("foreground")
	case .LOW_MEMORY:
		log.warn("low memory")
	}
	return .CONTINUE
}

app_quit :: proc "c" (appstate: rawptr, result: sdl.AppResult) {
	app := (^App)(appstate)
	if app == nil do return
	context = app.ctx

	net.disconnect()
	game.audio_quit(&app.audio)
	if app.renderer != nil do sdl.DestroyRenderer(app.renderer)
	if app.window != nil do sdl.DestroyWindow(app.window)
	log.infof("Sinefield quit: %v", result)
	free(app)
	// SDL calls SDL_Quit after this returns.
}

// Settings live in a tiny binary file: best score, then muted.
Saved_Settings :: struct #packed {
	version: u8,
	muted:   u8,
	best:    i32le,
}
SETTINGS_VERSION :: 1

load_settings :: proc(app: ^App) {
	dir := sdl.GetPrefPath("xsand10s", "sinefield")
	if dir == nil {
		log.warnf("no prefs folder: %s", sdl.GetError())
		return
	}
	defer sdl.free(dir)
	app.prefs_path = strings.clone_to_cstring(fmt.tprintf("%ssettings.bin", cstring(dir)))

	size: uint
	data := sdl.LoadFile(app.prefs_path, &size)
	if data == nil do return // first launch
	defer sdl.free(data)
	if size != size_of(Saved_Settings) do return
	saved := (^Saved_Settings)(data)^
	if saved.version != SETTINGS_VERSION do return
	app.game.settings = {best = int(saved.best), muted = saved.muted != 0}
}

save_settings :: proc(app: ^App) {
	app.game.settings_dirty = false
	if app.prefs_path == nil do return
	saved := Saved_Settings{
		version = SETTINGS_VERSION,
		muted   = app.game.settings.muted ? 1 : 0,
		best    = i32le(app.game.settings.best),
	}
	if !sdl.SaveFile(app.prefs_path, &saved, size_of(saved)) {
		log.warnf("couldn't save settings: %s", sdl.GetError())
	}
}
