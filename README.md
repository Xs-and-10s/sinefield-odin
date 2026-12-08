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
| `src/game/haptics.odin`      | Which events buzz, and how hard (the game only asks).                   |
| `src/haptics.odin`           | Plays them: UIKit taps and a Core Haptics crash rumble on iOS.          |
| `src/objc_ios.odin`          | The few Objective-C runtime calls used for AVAudioSession and haptics.  |
| `src/game/ghosts.odin`       | Daily Race: recording your path, replaying other players' ghosts.       |
| `src/game/race.odin`         | Live races: race menu, code keypad, lobby, other racers, reports.      |
| `src/game/draw_race.odin`    | Drawing the race pages, other racers and race results.                  |
| `src/daily.odin`             | Daily Race glue: game requests to the network bridge and back.          |
| `src/race.odin`              | Live race glue: lobby requests, progress reports, lobby snapshot.       |
| `src/net/`                   | Odin bindings for the Rust bridge (`sf_*` C functions).                 |
| `bridge/`                    | Rust static library: SpacetimeDB client SDK behind a small C interface. |
| `server/spacetimedb/`        | SpacetimeDB module (Rust): Daily Race, and live lobbies (`lobby.rs`).   |
| `reference/`                 | Mark's earlier Bevy game and tick-based server, kept for reference only. |
| `src/game/drums.odin`        | The procedural taiko-feel drum track that builds with the difficulty.   |
| `tools/audio_preview/`       | Renders a fast-forwarded run's audio to WAV, no device needed.          |
| `tests/sim/`                 | Headless simulation tests: fairness and chain-reaction frequency.       |
| `tests/net_e2e/`             | End-to-end Daily Race test against a real server (`scripts/test_net_local.sh`). |
| `tests/race_e2e/`            | End-to-end live race test, three players at once (same script).        |
| `ios/project.yml`            | XcodeGen spec for the iOS app target.                                   |
| `docs/privacy.html`          | Privacy policy page, served by GitHub Pages (for TestFlight / App Store). |
| `ios/main.c`                 | Three-line C `main` that calls into the Odin library.                   |
| `scripts/run_desktop.sh`     | Build and run on macOS/Linux.                                           |
| `scripts/build_ios_lib.sh`   | Build `libsinefield.a` (and the bridge) for device or simulator. Xcode runs it. |
| `scripts/build_bridge_ios.sh`| Build `libsinefield_bridge.a` for iOS with cargo.                       |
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
| Rust    | 1.85+ (edition 2024); built here with 1.97 | For the Daily Race bridge. iOS targets: `rustup target add aarch64-apple-ios aarch64-apple-ios-sim` |
| SpacetimeDB | 2.17.0 (CLI, `spacetimedb` and `spacetimedb-sdk` crates, pinned together) | Checked: module, bridge and e2e test run against a local 2.17.0 server |

## Desktop (fast iteration)

```sh
scripts/fetch_sdl_ios.sh   # once, macOS: downloads SDL3.xcframework into vendor/
scripts/run_desktop.sh     # debug build + run; Esc quits
```

The script also builds the Rust bridge for the Daily Race, so it needs
`cargo`. Without Rust, `SINEFIELD_NET=0 scripts/run_desktop.sh` leaves the
network out and DAILY RACE just says OFFLINE. To play against a local server
instead of Maincloud: `SINEFIELD_URI=http://localhost:3000 scripts/run_desktop.sh`.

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

The game opens on a start screen with the ball already bobbing and three
buttons: SOLO starts a run (the tap doesn't steer; a finger only steers once
it drags), DAILY RACE races today's ghosts, and RACE opens live races. A
finger anywhere else steers the ball, just to play with it. The sineball navigates
through the minefield: it stays at a fixed x (`BALL_X`) and mines scroll in
from the right. Each mine passed is a point. Touch one and both explode; any
mine the blast reaches explodes too, and each chained mine adds a bonus point.
BOOM gives way to GAME OVER with two buttons, RETRY and MENU (REMATCH and
MENU in a live race). Taps anywhere else do nothing, and the buttons only
appear after `RESTART_DELAY` so the finger that hit the mine can't restart.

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
`TONE_GAIN` sets the tone's level; try another without editing code with
`odin run tools/audio_preview -define:TONE_GAIN=0.006 -- /tmp 105 1`. The
start screen and race pages are silent: a button tap plays the pickup chime,
and when a run starts the tone eases in (`TONE_FADE_IN`) at the ball's next
center-line crossing, with the drums opening on a single don at the same
moment. `odin run tools/audio_preview -- /tmp intro` renders that start.

Haptics (iOS): menu buttons tick, +5 bumps softly, a shield pickup gives a
double tap, a near miss a sharp tick, and each mine blast a thump (spaced so
a big chain doesn't turn to mush). Crashes rumble: Core Haptics plays a hard
hit and a tumbling, fading rumble when the ball dies, and a shorter one when
a shield breaks. They follow the phone's System Haptics setting.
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
30-120 Hz with hitches, that the menu and game-over buttons do what they say
and never overlap, and that a live race flows from code entry through
voting, racing, results and a rematch. The drum
tests check that a rewind replays identical samples, that the drums are
silent outside a run, leave the shared random generator alone, duck, and stay
at least 30 dB down in the tone's band. SDL3 has to be
installed for it to link (no window opens).

## Daily Race (SpacetimeDB)

Everyone gets the same minefield each UTC day. You race the ghosts of up to
five other players' best runs (the ones just ahead of your best), and your
own best is saved with its ghost for others to race. Farthest distance wins;
score is shown alongside. Names are generated ("Teal Comet"), never typed.

How the pieces talk: the game sets `State.net_request`; `src/daily.odin`
calls the bridge (`src/net`, the `sf_*` functions in `bridge/src/lib.rs`);
the bridge runs the SpacetimeDB SDK on its own thread and queues events,
which `daily.odin` drains each frame. Nothing calls back into Odin.

The module (`server/spacetimedb`) has no scheduled reducers, so it uses no
credit while nobody plays. A run costs two reducer calls (`start_daily`,
`submit_run`). It checks that a run isn't faster than top speed allows since
`start_daily`, and keeps 7 days of runs.

## Live races

RACE opens three choices: QUICK RACE (joins the fullest open lobby, or opens
one), PRIVATE RACE (a lobby only its four-letter code reaches) and JOIN WITH
CODE (an on-screen keypad; codes skip I and O). Every lobby shows its code,
so friends can join a Quick Race too. 2 to 6 players.

Starting, with no host: tap VOTE TO START. More than half the lobby voting
starts a 5 s countdown; everyone voting makes it 3 s; losing the majority
cancels it. Once two players are in, a 45 s clock runs, and when it ends the
race starts on a 3 s countdown whoever voted.

Racing: everyone plays the same seed on their own phone and reports
distance, height, alive and score 4 times a second (`REPORT_INTERVAL`).
Everyone alive is at the same distance, so the others are drawn at the
ball's x at the height they last reported, in their colors; one that
explodes is left behind as a ring. The HUD shows how many are left. When
everyone is out the race is over: farthest wins, and REMATCH puts the whole
lobby back to voting.

Cost: the only timers are one-shot rows (countdown, 45 s auto start, a 20
minute race timeout) that exist while a lobby has two or more players; each
fires once and checks it is still wanted. Empty lobbies are deleted at once,
so nothing runs while nobody plays. The main cost is reports: a 6-player,
90-second race is about 2,200 reducer calls, so Maincloud Free's ~3M a month
covers roughly 1,400 such races.

**Test locally** (no Maincloud involved):

```sh
spacetime start                 # in another terminal
scripts/test_net_local.sh       # publishes locally; two Daily Race players, then three live racers (~1 min)
```

**Publish to Maincloud** (from your Mac, signed in with your new account):

```sh
spacetime login                                  # opens the browser; sign in with GitHub
cd server && spacetime publish sinefield         # spacetime.json points at maincloud
```

Database names are global on Maincloud. If `sinefield` is taken, publish
under another name and set `NET_DB` in `src/daily.odin` to match.

After changing tables or reducers, regenerate the bridge's bindings:
`spacetime generate --lang rust --out-dir bridge/src/module_bindings --module-path server/spacetimedb`.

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

### TestFlight

The repo side is ready for App Store Connect:

- **Icon:** `ios/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png`, one
  1024 px opaque PNG (Xcode makes the other sizes). Redraw it with
  `python3 tools/icon/make_icon.py ios/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` (needs Pillow).
- **Version and build:** `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in
  `ios/project.yml`. Every upload needs a higher build number:
  `scripts/bump_build.sh` adds one and regenerates the project;
  `scripts/bump_build.sh 0.2.0` starts a new version at build 1.
- **Export compliance:** `ITSAppUsesNonExemptEncryption = NO`. The only
  encryption is TLS from Apple's Security framework (the bridge uses
  native-tls; no rustls, ring or OpenSSL is built for iOS).
- **Privacy manifests:** `ios/PrivacyInfo.xcprivacy` for the app, and
  `scripts/sdl_privacy_manifest.sh` (run by the pre-build script) adds
  `ios/SDL3-PrivacyInfo.xcprivacy` to SDL3.framework if the SDL release lacks
  one. Without them the upload fails with ITMS-91053.
- **Privacy policy:** `docs/privacy.html`, served by GitHub Pages
  (Settings → Pages → Deploy from a branch → `main`, `/docs`) at
  <https://xs-and-10s.github.io/sinefield-odin/privacy.html>.

To ship a build: `scripts/bump_build.sh`, then in Xcode choose
**Any iOS Device (arm64)**, **Product → Archive**, and in the Organizer
**Distribute App → TestFlight & App Store**. The full walkthrough, from
creating the app in App Store Connect to inviting friends with a public link,
is in [testflight.md](testflight.md).

## Verified so far

- Daily Race: runs on an iPhone against Maincloud (2026-12-05).
- Live races: the module, the bridge and the Odin bindings ran end to end
  against a local SpacetimeDB 2.17.0 server on Linux with three players at
  once. Not yet played on phones.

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
