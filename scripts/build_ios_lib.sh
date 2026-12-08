#!/usr/bin/env bash
# Builds src/ into a static library for iOS: build/ios/<platform>/libsinefield.a
#
# Xcode runs this as a pre-build script and passes PLATFORM_NAME, ARCHS,
# CONFIGURATION and IPHONEOS_DEPLOYMENT_TARGET. You can also run it by hand:
#   scripts/build_ios_lib.sh iphonesimulator
#   scripts/build_ios_lib.sh iphoneos
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Xcode does not inherit your shell PATH. If odin isn't found below, put
#   ODIN=/path/to/odin
# in ios/local.env (git-ignored).
[[ -f "$ROOT/ios/local.env" ]] && source "$ROOT/ios/local.env"
ODIN="${ODIN:-}"
if [[ -z "$ODIN" ]]; then
	for cand in "$(command -v odin || true)" "$HOME/odin/odin" "$HOME/Odin/odin" "$HOME/dev/odin/odin" "$HOME/dev/Odin/odin" "/opt/homebrew/bin/odin" "/usr/local/bin/odin"; do
		if [[ -n "$cand" && -x "$cand" ]]; then ODIN="$cand"; break; fi
	done
fi
[[ -x "$ODIN" ]] || { echo "error: odin not found. Put ODIN=/path/to/odin in ios/local.env" >&2; exit 1; }
source "$ROOT/scripts/odin_version_check.sh"
odin_version_check "$ODIN"

PLATFORM="${PLATFORM_NAME:-${1:-iphonesimulator}}"
case "$PLATFORM" in
	iphoneos)        SUBTARGET=iphone ;;
	iphonesimulator) SUBTARGET=iphonesimulator ;;
	*) echo "error: unsupported platform '$PLATFORM'" >&2; exit 1 ;;
esac

# One arch per build. Device is always arm64. The project excludes x86_64
# simulators, so Apple Silicon Macs only (see README).
ARCH="${ARCHS:-arm64}"; ARCH="${ARCH%% *}"
case "$ARCH" in
	arm64)  TARGET=darwin_arm64 ;;
	x86_64) TARGET=darwin_amd64 ;;
	*) echo "error: unsupported arch '$ARCH'" >&2; exit 1 ;;
esac

MIN_OS="${IPHONEOS_DEPLOYMENT_TARGET:-17.4}"

# SDL3.framework needs a privacy manifest for App Store Connect uploads.
"$ROOT/scripts/sdl_privacy_manifest.sh"

if [[ "${CONFIGURATION:-Debug}" == "Release" ]]; then
	OPT=(-o:speed)
else
	OPT=(-debug -o:none)
fi

OUT_DIR="$ROOT/build/ios/$PLATFORM"
mkdir -p "$OUT_DIR"

LIB="$OUT_DIR/libsinefield.a"
before="$( [[ -f "$LIB" ]] && shasum "$LIB" || true )"
bridge_before="$( [[ -f "$OUT_DIR/libsinefield_bridge.a" ]] && shasum "$OUT_DIR/libsinefield_bridge.a" || true )"
# Odin makes the library with `ar rcs`, which adds to an existing archive and
# never removes members. Object names change between builds, so old copies of
# the game would pile up and the linker could pick a stale one. Start fresh.
rm -f "$LIB"

set -x
"$ODIN" build "$ROOT/src" \
	-target:"$TARGET" \
	-subtarget:"$SUBTARGET" \
	-minimum-os-version:"$MIN_OS" \
	-build-mode:static \
	-no-entry-point \
	"${OPT[@]}" \
	-out:"$OUT_DIR/libsinefield.a"
{ set +x; } 2>/dev/null

# The Daily Race's network bridge (Rust). Cargo skips the work when nothing
# changed, so this is quick after the first build.
"$ROOT/scripts/build_bridge_ios.sh" "$PLATFORM"
bridge_after="$(shasum "$OUT_DIR/libsinefield_bridge.a")"

# Xcode links libsinefield.a through OTHER_LDFLAGS, so it doesn't know the
# app depends on it: when only Odin code changed, it would skip the link
# and run the old game. Touching main.c (mtime only; git ignores it) makes
# Xcode recompile it and relink the app.
after="$(shasum "$LIB")"
if [[ "$before" != "$after" || "$bridge_before" != "$bridge_after" ]]; then
	touch "$ROOT/ios/main.c"
	echo "a library changed; touched ios/main.c so Xcode relinks"
fi
