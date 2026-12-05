#!/usr/bin/env bash
# End-to-end test of the Daily Race against a local SpacetimeDB server:
# publishes the module, builds the bridge, and plays two players through
# tests/net_e2e (connect, start, submit, rejections, board, ghosts).
#
# First, in another terminal:   spacetime start
# Then:                         scripts/test_net_local.sh
#
# It wipes the local "sinefield-test" database each time. It never touches
# Maincloud.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ODIN="${ODIN:-odin}"
SERVER="${SERVER:-http://127.0.0.1:3000}"
DB=sinefield-test

spacetime publish --server "$SERVER" -p "$ROOT/server/spacetimedb" --delete-data -y "$DB"
cargo build --release --manifest-path "$ROOT/bridge/Cargo.toml" --target-dir "$ROOT/build/bridge"
"$ODIN" build "$ROOT/tests/net_e2e" -collection:sf="$ROOT/src" -out:"$ROOT/build/net_e2e" \
	-extra-linker-flags:"-L$ROOT/build/bridge/release"

echo "--- player A (first run of the day)"
"$ROOT/build/net_e2e" "$SERVER" "$DB" 0
echo "--- player B (should race A's ghost and place second)"
"$ROOT/build/net_e2e" "$SERVER" "$DB" 1
