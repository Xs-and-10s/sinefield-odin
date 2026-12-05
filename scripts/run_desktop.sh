#!/usr/bin/env bash
# Build and run on desktop (macOS or Linux) for fast iteration.
#   scripts/run_desktop.sh            debug build, run
#   scripts/run_desktop.sh release    optimized build, run
#
# Where SDL3 comes from, first match wins:
#   macOS 1. vendor/SDL3.xcframework (scripts/fetch_sdl_ios.sh): same pinned
#            SDL as the iOS build. Recommended.
#         2. Homebrew: brew install sdl3
#   Linux    pkg-config sdl3, or anything already on the linker path.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ODIN="${ODIN:-odin}"
source "$ROOT/scripts/odin_version_check.sh"
odin_version_check "$ODIN"
OUT_DIR="$ROOT/build/desktop"
mkdir -p "$OUT_DIR"

OPT=(-debug)
[[ "${1:-}" == "release" ]] && OPT=(-o:speed)

die() { echo "error: $*" >&2; exit 1; }

LIB_DIR=""   # directory holding libSDL3.dylib / libSDL3.so
RPATH=""     # where the binary finds SDL3 at run time

if [[ "$(uname)" == "Darwin" ]]; then
	XCF="$ROOT/vendor/SDL3.xcframework"
	if [[ -d "$XCF" ]]; then
		# vendor:sdl3 links with -lSDL3, so expose the framework binary under
		# that name. Its install name is @rpath/SDL3.framework/SDL3, so the
		# rpath is the slice directory that holds SDL3.framework.
		SLICE="$(find "$XCF" -maxdepth 1 -type d -name 'macos-*' | head -n1)"
		[[ -n "$SLICE" && -e "$SLICE/SDL3.framework/SDL3" ]] || die "no macOS slice in $XCF"
		LIB_DIR="$OUT_DIR/lib"
		mkdir -p "$LIB_DIR"
		ln -sf "$SLICE/SDL3.framework/SDL3" "$LIB_DIR/libSDL3.dylib"
		RPATH="$SLICE"
		echo "Using SDL3 from $XCF"
	elif command -v brew >/dev/null && [[ -e "$(brew --prefix)/lib/libSDL3.dylib" ]]; then
		LIB_DIR="$(brew --prefix)/lib"
		RPATH="$LIB_DIR"
		echo "Using SDL3 from Homebrew ($LIB_DIR)"
	else
		die "SDL3 not found. Either run scripts/fetch_sdl_ios.sh (recommended: same SDL as iOS) or: brew install sdl3"
	fi
else
	if command -v pkg-config >/dev/null && pkg-config --exists sdl3; then
		LIB_DIR="$(pkg-config --variable=libdir sdl3)"
		RPATH="$LIB_DIR"
		echo "Using SDL3 from pkg-config ($LIB_DIR)"
	else
		echo "warning: pkg-config can't find sdl3; relying on the default linker path" >&2
	fi
fi

LDFLAGS=""
if [[ -n "$LIB_DIR" ]]; then
	LDFLAGS="-L$LIB_DIR -Wl,-rpath,$RPATH"
fi

# The Daily Race needs the Rust bridge (bridge/). SINEFIELD_NET=0 leaves it
# out: no Rust needed, and the Daily Race button just says OFFLINE.
DEFINES=()
if [[ "${SINEFIELD_NET:-1}" == "0" ]]; then
	DEFINES+=(-define:SINEFIELD_NET=false)
else
	command -v cargo >/dev/null || die "cargo not found (install Rust from rustup.rs), or run with SINEFIELD_NET=0"
	cargo build --release --manifest-path "$ROOT/bridge/Cargo.toml" --target-dir "$ROOT/build/bridge"
	LDFLAGS="$LDFLAGS -L$ROOT/build/bridge/release"
fi
# A local server instead of Maincloud: SINEFIELD_URI=http://localhost:3000
[[ -n "${SINEFIELD_URI:-}" ]] && DEFINES+=(-define:SINEFIELD_URI="$SINEFIELD_URI")
[[ -n "${SINEFIELD_DB:-}" ]] && DEFINES+=(-define:SINEFIELD_DB="$SINEFIELD_DB")

EXTRA=()
[[ -n "$LDFLAGS" ]] && EXTRA+=(-extra-linker-flags:"$LDFLAGS")

exec "$ODIN" run "$ROOT/src" "${OPT[@]}" -vet ${DEFINES[@]+"${DEFINES[@]}"} ${EXTRA[@]+"${EXTRA[@]}"} -out:"$OUT_DIR/sinefield"
