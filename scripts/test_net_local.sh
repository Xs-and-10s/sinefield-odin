#!/usr/bin/env bash
# End-to-end tests against a local SpacetimeDB server: publishes the module,
# builds the bridge, plays two players through the Daily Race (tests/net_e2e)
# and three at once through a live race (tests/race_e2e: private code,
# voting, countdown, racing, rematch, Quick Race, the 45 s auto start). The
# live race part takes about a minute.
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
"$ODIN" build "$ROOT/tests/race_e2e" -collection:sf="$ROOT/src" -out:"$ROOT/build/race_e2e" \
	-extra-linker-flags:"-L$ROOT/build/bridge/release"

echo "--- player A (first run of the day)"
"$ROOT/build/net_e2e" "$SERVER" "$DB" 0
echo "--- player B (should race A's ghost and place second)"
"$ROOT/build/net_e2e" "$SERVER" "$DB" 1

echo "--- live race: players A, B and C at once"
SCRATCH="$(mktemp -d)"
pids=()
for p in A B C; do
	"$ROOT/build/race_e2e" "$SERVER" "$DB" "$p" "$SCRATCH" &
	pids+=($!)
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
rm -rf "$SCRATCH"
[[ $status == 0 ]] && echo "--- all passed" || { echo "--- live race FAILED"; exit 1; }
