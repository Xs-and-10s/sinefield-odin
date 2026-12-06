#!/usr/bin/env bash
# Sets the version numbers in ios/project.yml and regenerates the Xcode project.
#   scripts/bump_build.sh            build number + 1 (do this before each upload)
#   scripts/bump_build.sh 0.2.0      new marketing version, build number back to 1
# App Store Connect refuses a second upload with the same version and build
# number. Xcode's upload dialog can also bump the build for you ("Manage
# Version and Build Number"); this keeps the repo in step instead.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YML="$ROOT/ios/project.yml"

build="$(sed -nE 's/^ *CURRENT_PROJECT_VERSION: *"?([0-9]+)"?.*/\1/p' "$YML")"
version="$(sed -nE 's/^ *MARKETING_VERSION: *"?([0-9.]+)"?.*/\1/p' "$YML")"
[[ -n "$build" && -n "$version" ]] || { echo "error: version settings not found in $YML" >&2; exit 1; }

if [[ $# -ge 1 ]]; then
	[[ "$1" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "error: version must look like 1.2.3" >&2; exit 1; }
	version="$1"; build=1
else
	build=$((build + 1))
fi

# -i.bak works with both BSD (macOS) and GNU sed.
sed -i.bak -E \
	-e "s/^( *CURRENT_PROJECT_VERSION: *).*/\1\"$build\"/" \
	-e "s/^( *MARKETING_VERSION: *).*/\1\"$version\"/" "$YML"
rm -f "$YML.bak"
echo "version $version, build $build"

if command -v xcodegen >/dev/null; then
	(cd "$ROOT/ios" && xcodegen generate --quiet)
else
	echo "xcodegen not found; run: cd ios && xcodegen generate"
fi
