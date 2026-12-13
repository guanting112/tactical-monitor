#!/bin/bash
# Loads every logical core for a while, to watch the saver go from idle to the alarm state.
#   tools/stress.sh [seconds of load, default 60] [seconds to wait first, default 0]
# Stops by itself; Ctrl-C stops it early. It only ever kills the workers it started.
set -euo pipefail

SECONDS_ON="${1:-60}"
DELAY="${2:-0}"
CORES="$(sysctl -n hw.logicalcpu)"
PIDS=()

cleanup() {
  for pid in "${PIDS[@]:-}"; do
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
}
trap cleanup EXIT

if [ "$DELAY" -gt 0 ]; then
  echo "waiting $DELAY s"
  sleep "$DELAY"
fi
echo "loading $CORES cores for $SECONDS_ON s"
for _ in $(seq "$CORES"); do
  yes > /dev/null &
  PIDS+=("$!")
done
sleep "$SECONDS_ON"
echo "done"
