#!/bin/bash
# Raises the load on every logical core gradually to 100 %, then holds it there, to watch the
# saver climb from idle through to the alarm state.
#   tools/ramp.sh [seconds of ramp, default 30] [seconds held at 100 %, default 60]
# The workers always run flat out; the ramp comes from pausing and resuming them (SIGSTOP and
# SIGCONT) in 100 ms periods, with a growing share of each period spent running.
# Stops by itself; Ctrl-C stops it early. It only ever signals the workers it started.
set -euo pipefail

RAMP="${1:-30}"
HOLD="${2:-60}"
PERIOD_MS=100
CORES="$(sysctl -n hw.logicalcpu)"
PIDS=()

cleanup() {
  for pid in "${PIDS[@]:-}"; do
    [ -n "$pid" ] || continue
    kill "$pid" 2>/dev/null || true
    kill -CONT "$pid" 2>/dev/null || true  # a paused worker only dies once it is resumed
  done
}
trap cleanup EXIT

signal_all() { kill "-$1" "${PIDS[@]}" 2>/dev/null || true; }
sleep_ms() { sleep "$(printf '%d.%03d' $(($1 / 1000)) $(($1 % 1000)))"; }

for _ in $(seq "$CORES"); do
  yes > /dev/null &
  PIDS+=("$!")
done
signal_all STOP

echo "ramping $CORES cores to 100 % over $RAMP s"
SECONDS=0
while [ "$SECONDS" -lt "$RAMP" ]; do
  on=$((PERIOD_MS * SECONDS / RAMP))
  printf '\r%3d %%' $((100 * SECONDS / RAMP))
  if [ "$on" -gt 0 ]; then
    signal_all CONT
    sleep_ms "$on"
    signal_all STOP
  fi
  sleep_ms $((PERIOD_MS - on))
done
signal_all CONT
printf '\r100 %%\n'

echo "holding 100 % for $HOLD s"
sleep "$HOLD"
echo "done"
