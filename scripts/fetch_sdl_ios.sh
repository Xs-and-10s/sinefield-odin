#!/usr/bin/env bash
# Downloads the official SDL3 Apple release and copies SDL3.xcframework into
# vendor/. Run once on macOS before generating the Xcode project.
#
# Keep SDL_VERSION in step with the SDL version Odin's vendor:sdl3 bindings
# were generated from (vendor/sdl3/sdl3_version.odin in your Odin install).
set -euo pipefail

SDL_VERSION="${SDL_VERSION:-3.4.20}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/vendor/SDL3.xcframework"
URL="https://github.com/libsdl-org/SDL/releases/download/release-$SDL_VERSION/SDL3-$SDL_VERSION.dmg"

if [[ -d "$DEST" ]]; then
	echo "$DEST already exists; delete it to re-fetch."
	exit 0
fi

TMP="$(mktemp -d)"
trap 'hdiutil detach "$TMP/mnt" -quiet 2>/dev/null || true; rm -rf "$TMP"' EXIT

echo "Downloading $URL"
curl -fL --retry 3 -o "$TMP/SDL3.dmg" "$URL"
hdiutil attach "$TMP/SDL3.dmg" -mountpoint "$TMP/mnt" -nobrowse -quiet

SRC="$(find "$TMP/mnt" -maxdepth 3 -name 'SDL3.xcframework' -type d | head -n1)"
[[ -n "$SRC" ]] || { echo "error: SDL3.xcframework not found in the dmg" >&2; exit 1; }

mkdir -p "$ROOT/vendor"
cp -R "$SRC" "$DEST"
echo "Installed $DEST"
ls "$DEST"
