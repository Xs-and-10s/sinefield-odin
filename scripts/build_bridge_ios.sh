#!/usr/bin/env bash
# Builds the Rust bridge (bridge/) for iOS: build/ios/<platform>/libsinefield_bridge.a
#
# Called by build_ios_lib.sh, so Xcode's pre-build step makes both libraries.
# Needs Rust (rustup.rs) with the iOS targets:
#   rustup target add aarch64-apple-ios aarch64-apple-ios-sim
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${1:-${PLATFORM_NAME:-iphonesimulator}}"
case "$PLATFORM" in
	iphoneos)        TRIPLE=aarch64-apple-ios ;;
	iphonesimulator) TRIPLE=aarch64-apple-ios-sim ;;
	*) echo "error: unsupported platform '$PLATFORM'" >&2; exit 1 ;;
esac

# Xcode doesn't load your shell profile; rustup puts cargo here.
[[ -f "$ROOT/ios/local.env" ]] && source "$ROOT/ios/local.env"
CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"
[[ -x "$CARGO" ]] || { echo "error: cargo not found. Install Rust from rustup.rs, or put CARGO=/path/to/cargo in ios/local.env" >&2; exit 1; }

OUT_DIR="$ROOT/build/ios/$PLATFORM"
mkdir -p "$OUT_DIR"

# Xcode exports SDKROOT, LIBRARY_PATH and friends for the iOS SDK. Cargo also
# builds host tools (build scripts) for macOS, which those would break, so run
# it with a clean environment and let the cc crate find the SDK with xcrun.
env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$CARGO")" \
	IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.4}" \
	"$CARGO" build --release \
		--manifest-path "$ROOT/bridge/Cargo.toml" \
		--target "$TRIPLE" \
		--target-dir "$ROOT/build/bridge"

cp "$ROOT/build/bridge/$TRIPLE/release/libsinefield_bridge.a" "$OUT_DIR/"
echo "built $OUT_DIR/libsinefield_bridge.a"
