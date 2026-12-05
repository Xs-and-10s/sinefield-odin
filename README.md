# Sinefield

A mobile game in Odin with SDL3. iOS first, Android later. This is the starter:
a full-screen window, an SDL-driven game loop, multi-touch input, and a
the first mechanic: the **sineball** bobs on a sine wave around a red center
line, and touching or dragging pulls the line to your finger's height. Tuning
constants (amplitude, frequency, lerp speed, `SHOW_CENTER`) are at the top of
`src/game/game.odin`.

## Layout

| Path                         | What                                                                    |
|------------------------------|-------------------------------------------------------------------------|
| `src/app.odin`               | SDL3 main callbacks: init, iterate, event, quit. Lifecycle and touch.   |
| `src/entry.odin`             | Entry points: Odin `main` on desktop, exported `sinefield_main` on iOS. |
| `src/game/game.odin`         | Platform-agnostic game state, touch tracking, the per-frame update.     |
| `src/game/minefield.odin`    | Difficulty ramp, fair mine spawning, scoring, collisions.               |
| `src/game/fx.odin`           | Explosions, chain reactions, particles, shake, flash, hit-stop.         |
| `src/game/draw.odin`         | Rendering and the HUD (score, mute button, start and game-over text).   |
| `src/game/pickups.odin`      | +5 bonuses and shields.                                                 |
| `src/game/audio.odin`        | Procedural sound: explosion sample, ball tone, main-thread mixer.       |
| `src/game/drums.odin`        | The procedural taiko-feel drum track that builds with the difficulty.   |
| `tools/audio_preview/`       | Renders a fast-forwarded run's audio to WAV, no device needed.          |
| `tests/sim/`                 | Headless simulation tests: fairness and chain-reaction frequency.       |
| `ios/project.yml`            | XcodeGen spec for the iOS app target.                                   |
| `ios/main.c`                 | Three-line C `main` that calls into the Odin library.                   |
| `scripts/run_desktop.sh`     | Build and run on macOS/Linux.                                           |
| `scripts/build_ios_lib.sh`   | Build `libsinefield.a` for device or simulator. Xcode runs it.          |
| `scripts/fetch_sdl_ios.sh`   | Download `SDL3.xcframework` into `vendor/` (iOS, and macOS desktop).    |

## How it fits together

SDL3's **main callbacks** own the loop (`SDL_AppInit/Iterate/Event/Quit`).
That is the model SDL recommends for iOS and Android, where the OS owns the
run loop, and it runs unchanged on desktop.

- **Desktop:** Odin builds a normal executable. `main` calls
  `sdl.EnterAppMainCallbacks`. Mouse clicks are turned into finger events
  (`SDL_HINT_MOUSE_TOUCH_EVENTS`) so desktop runs the same touch code as the phone.
- **iOS:** Odin builds a static library with `-target:darwin_arm64
  -subtarget:iphone|iphonesimulator -build-mode:static -no-entry-point`.
  Xcode links it with `SDL3.xcframework`. `ios/main.c` calls the exported
  `sinefield_main`, which starts the Odin runtime, then `SDL_RunApp` →
  `UIApplicationMain` → `SDL_EnterAppMainCallbacks`. This is the same chain
  `SDL_main.h` generates in C.

Every SDL callback is `proc "c"`, so `App` stores an Odin `runtime.Context`
and each callback restores it first.

## Requirements

| Tool    | Version used here                         | Status |
|---------|-------------------------------------------|--------|
| Odin    | `dev-2026-12` or newer (released 2026-12-01) | Checked: latest release and the ABI break; do not mix older Odin objects |
| SDL3    | 3.4.20                                    | Checked: matches `vendor/sdl3/sdl3_version.odin` in dev-2026-12, and the `SDL3-3.4.20.dmg` release asset exists |
| Xcode   | 16 or newer                               | Guess |
| XcodeGen| any recent (`brew install xcodegen`)      | Guess |
| iOS min | 17.4                                      | Odin's default iOS minimum (per research thread); lower is untested |
| Mac     | Apple Silicon                             | Assumed: x86_64 simulators are excluded |

## Desktop (fast iteration)

```sh
scripts/fetch_sdl_ios.sh   # once, macOS: downloads SDL3.xcframework into vendor/
scripts/run_desktop.sh     # debug build + run; Esc quits
```

`vendor:sdl3` links with `-lSDL3`, so the linker has to be told where SDL3
is. `run_desktop.sh` looks in this order and says which one it used:

1. **`vendor/SDL3.xcframework`** (macOS). The same pinned SDL 3.4.20 the iOS
   build uses, so desktop and phone run identical SDL. The script links its
   macOS slice and sets the rpath, so nothing gets installed system-wide.
2. **Homebrew** (macOS): `brew install sdl3`. Homebrew's lib folder isn't on
   the default linker path, which is what causes `ld: library 'SDL3' not
   found`; the script passes it for you. Homebrew's SDL may be a slightly
   newer 3.x than the bindings, which is fine for development.
3. **Linux:** `pkg-config sdl3` from your distro's SDL3 dev package, or SDL
   built from source.

If none is found it stops with a message saying what to install.

## Gameplay and tuning

The game opens on a start screen with the ball already bobbing and two
buttons: SOLO starts a run (the tap doesn't steer; a finger only steers once
it drags), and RACE is dimmed with "COMING SOON" for now. A finger anywhere
else steers the ball, just to play with it. The sineball navigates
through the minefield: it stays at a fixed x (`BALL_X`) and mines scroll in
from the right. Each mine passed is a point. Touch one and both explode; any
mine the blast reaches explodes too, and each chained mine adds a bonus point.
BOOM gives way to GAME OVER; tap to retry.

Many mines are aimed at the ball's current height (when the lane allows), so
standing still doesn't work. The ball glows at each peak and trough of its
swing. Sound is all synthesized: a tone that rises as the ball goes up, and
explosions. During a solo run a procedural, taiko-feel drum track
(`drums.odin`) alternates rhythm with heartbeat-only silence from the first
bar, the rhythm growing and the silences shrinking as the run intensifies:
rim clicks and stick patterns as the mines crowd in, then full drums, fills
and double time, and a tremolo and ambient drone at top speed. It stays out of the tone's 330-990 Hz band and dips
when the tone swells. `DRUM_GAIN` sets its level and `DRUMS_ENABLED` turns it
off. Render a preview with `odin run tools/audio_preview -- /tmp` (fast-forwarded), or a real-time run with `odin run tools/audio_preview -- /tmp 105 1`.
The speaker button (top right) mutes everything; the best score and mute
setting are saved in SDL's pref folder.

Difficulty ramps in two stages by time survived: mines get denser
(`GAP_START` to `GAP_MIN` over `DENSITY_RAMP_SECONDS`, front-loaded), then the
scroll speeds up (`SPEED_START` to `SPEED_MAX` over `SPEED_RAMP_SECONDS`).
Mines range from 1x to 4x size (big ones rarer, and only later). Blast radius
grows with intensity squared, so chains are rare early and common late.

Pickups (`pickups.odin`), sky blue: a +5 placed right beside a mine (risk for
reward), and a shield that absorbs one hit. Shields don't stack.

Fairness: the spawner walks a hidden lane tall enough for the ball's whole
swing and never places a mine in it. See the comment at the top of
`minefield.odin`. All tuning constants sit at the top of each file.

Seeds (for the coming Race mode): each run has a seed, and each spawn draws
from its own generator made from (seed, spawn index) at a fixed run distance,
with difficulty taken from the ramp time at that distance. So one seed gives
the same mines and lane at any frame rate. Aimed mines and pickups stay
personal (they follow your ball and your shield). Solo picks a random seed.

### Tests

```sh
odin test tests/sim
```

A bot that does nothing must die quickly (median under 12 s). A bot that follows the hidden lane plays four minutes on 40 seeds in
portrait, landscape and iPad shapes and must never die. A second test dies on
purpose at different times and prints how often chains happen. Others check
that a seed makes the identical field at a steady 60 Hz and at a ragged
30-120 Hz with hitches, and that SOLO starts while RACE doesn't. The drum
tests check that a rewind replays identical samples, that the drums are
silent outside a run, leave the shared random generator alone, duck, and stay
at least 30 dB down in the tone's band. SDL3 has to be
installed for it to link (no window opens).

## iOS

Needs an Apple Silicon Mac, Xcode, and XcodeGen (`brew install xcodegen`).

Odin must be `dev-2026-12` or newer, the release with the new ABI. Homebrew's
`odin` can lag behind, so check `odin version`. The build scripts print a
warning when it's older.

`scripts/build_ios_lib.sh` takes `iphonesimulator` (the default) or
`iphoneos`. You rarely need to run it by hand: Xcode runs it before every
build and picks the right one for the destination you selected.

**Simulator**

```sh
scripts/fetch_sdl_ios.sh                     # once: vendor/SDL3.xcframework
scripts/build_ios_lib.sh iphonesimulator     # optional: check the Odin side alone
cd ios && xcodegen generate && open Sinefield.xcodeproj
```

In Xcode pick any iPhone simulator and press Run. In the Simulator, click and
drag to touch.

**iPhone**

1. Edit `ios/project.yml`: set `DEVELOPMENT_TEAM` to your team id (Xcode →
   Settings → Accounts shows it; a free Apple ID works) and change
   `PRODUCT_BUNDLE_IDENTIFIER` to something unique to you.
2. `cd ios && xcodegen generate`, then open the project.
3. Plug in the phone, trust the Mac, and turn on Developer Mode
   (Settings → Privacy & Security) if it asks.
4. Pick the phone as the run destination and press Run. With a free Apple ID,
   the first launch needs Settings → General → VPN & Device Management →
   trust your developer certificate.

Re-run `xcodegen generate` after editing `project.yml`; it overwrites
changes made in Xcode's project settings.

The Xcode pre-build phase runs `scripts/build_ios_lib.sh`, which picks
`iphone` or `iphonesimulator` from Xcode's `PLATFORM_NAME`. Xcode doesn't see
your shell `PATH`. If the build says odin isn't found, create
`ios/local.env` (git-ignored) containing `ODIN=/path/to/odin`.

## Verified so far

- 2026-12-05: builds and runs on an iPhone from Xcode.
- The game logic compiles with `odin check src -vet -strict-style` and for
  `-target:darwin_arm64 -subtarget:iphone`, and `tests/sim` passes on Linux
  (Odin dev-2026-12, SDL 3.4.20).
- Explosions, HUD and game-over were rendered headless with SDL's software
  renderer. The safe-area inset (notch / Dynamic Island) has only been read
  from the SDL API docs; check the score sits below the island on device.

## Odin "new ABI"

Odin dev-2026-12 is itself the ABI break: never mix Odin objects built before
and after it. It has no `-abi`-style switch (its help text lists none). What
landed recently is ABI conformance work: PR #8547 "ABI: Match MSVC and
clang" in dev-2026-12, and the ABI conformance harness in dev-2026-09. For
this project the relevant part is arm64: 16-byte, 16-aligned aggregates now
pass as clang does, which matters when passing structs by value to SDL. The
starter uses only `"c"` procs at the SDL boundary, so it follows whatever the
compiler does. Confirm with the research thread if "new ABI" means something
more specific.

## Adding Android later

The code is already split so Android needs new build glue, not new game code:

- `IS_ANDROID` and the `K_AC_BACK` (Back button) handling are already in `app.odin`.
- SDL3 on Android runs through its Java `SDLActivity`, which loads
  `libmain.so` and calls `SDL_main`. Odin would build
  `-target:linux_arm64 -subtarget:android -build-mode:shared` and export
  `SDL_main` (calling `sdl.EnterAppMainCallbacks`), mirroring `ios_sdl_main`.
- Odin's own `odin bundle android` and `examples/android` use NativeActivity,
  not SDL. They are a useful reference for NDK setup (`ODIN_ANDROID_NDK`,
  `ODIN_ANDROID_SDK`, `-minimum-os-version:29` as the floor), but the SDL
  route likely means a Gradle project from SDL's `android-project` template.
