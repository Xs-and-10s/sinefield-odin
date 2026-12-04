#!/usr/bin/env bash
# Build and run on desktop (macOS or Linux) for fast iteration.
#   scripts/run_desktop.sh            debug build, run
#   scripts/run_desktop.sh release    optimized build, run
#
# Needs SDL3 installed where the linker can find it:
#   macOS: brew install sdl3
#   Linux: your distro's SDL3 dev package, or build SDL from source
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ODIN="${ODIN:-odin}"
mkdir -p "$ROOT/build/desktop"

OPT=(-debug)
[[ "${1:-}" == "release" ]] && OPT=(-o:speed)

EXTRA=()
if [[ "$(uname)" == "Darwin" ]] && command -v brew >/dev/null; then
	# Homebrew's lib dir is not on the default linker path on Apple Silicon.
	EXTRA+=(-extra-linker-flags:"-L$(brew --prefix)/lib -Wl,-rpath,$(brew --prefix)/lib")
fi

exec "$ODIN" run "$ROOT/src" "${OPT[@]}" -vet ${EXTRA[@]+"${EXTRA[@]}"} -out:"$ROOT/build/desktop/sinefield"
