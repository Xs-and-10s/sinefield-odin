#!/usr/bin/env bash
# Makes sure each iOS slice of vendor/SDL3.xcframework has a privacy manifest.
# App Store Connect rejects an upload (ITMS-91053) when a framework calls a
# "required reason" API without declaring why. If the SDL release already
# ships PrivacyInfo.xcprivacy this does nothing. Xcode re-signs the framework
# when it embeds it, so adding a file here is safe.
# build_ios_lib.sh runs this before every build; you can also run it by hand.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XCF="$ROOT/vendor/SDL3.xcframework"
SRC="$ROOT/ios/SDL3-PrivacyInfo.xcprivacy"

[[ -d "$XCF" ]] || { echo "error: $XCF missing; run scripts/fetch_sdl_ios.sh" >&2; exit 1; }

for fw in "$XCF"/ios-*/SDL3.framework; do
	[[ -d "$fw" ]] || continue
	if [[ ! -f "$fw/PrivacyInfo.xcprivacy" ]]; then
		cp "$SRC" "$fw/PrivacyInfo.xcprivacy"
		echo "added privacy manifest to ${fw#$ROOT/}"
	fi
done
