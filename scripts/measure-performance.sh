#!/bin/bash
# Measures SkyDock's resource use so optimizations are compared against numbers, not guesses.
#
#   scripts/measure-performance.sh "dist/SkyDock.app" [results.json]
#
# Reports: launch-to-ready time, CPU while idle, with a live countdown, and with the island
# open, physical memory footprint, and the bundle size. Prints a Markdown table, appends it to
# the GitHub job summary when run in Actions, and writes JSON when a path is given.
#
# It launches the app on its own: quit any running SkyDock first. If this Mac has never run
# SkyDock, the welcome tour is marked as done for the run and that setting is removed after.
set -euo pipefail

APP="${1:?usage: measure-performance.sh <SkyDock.app> [results.json]}"
OUT="${2:-}"
BIN="$APP/Contents/MacOS/SkyDock"
CLI="$APP/Contents/Helpers/skydock"
DOMAIN="app.skydock.SkyDock"
KEY="SkyDock.preferences.v1"

now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
# Accumulated CPU time (user + system) of a process, in seconds. ps prints [[hh:]mm:]ss.cc.
cpu_seconds() { ps -o time= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; printf "%.3f\n", s }'; }
# Average CPU % of one core over the given number of seconds.
cpu_percent() {
    local c0 c1
    c0=$(cpu_seconds "$PID"); sleep "$1"; c1=$(cpu_seconds "$PID")
    awk -v a="$c0" -v b="$c1" -v s="$1" 'BEGIN { printf "%.2f", (b - a) / s * 100 }'
}

if "$CLI" ping >/dev/null 2>&1; then
    echo "SkyDock is already running. Quit it first so the measurement starts from a fresh launch." >&2
    exit 1
fi

WROTE_PREFS=0
if ! defaults read "$DOMAIN" "$KEY" >/dev/null 2>&1; then
    defaults write "$DOMAIN" "$KEY" -data "$(printf '{"onboardingCompleted":true}' | xxd -p | tr -d '\n')"
    WROTE_PREFS=1
fi

PID=""
cleanup() {
    if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi
    if [ "$WROTE_PREFS" = 1 ]; then defaults delete "$DOMAIN" "$KEY" 2>/dev/null || true; fi
}
trap cleanup EXIT

T0=$(now)
"$BIN" >/dev/null 2>&1 &
PID=$!
DEADLINE=$(( $(date +%s) + 60 ))
until "$CLI" ping >/dev/null 2>&1; do
    kill -0 "$PID" 2>/dev/null || { echo "SkyDock exited during launch" >&2; exit 1; }
    [ "$(date +%s)" -lt "$DEADLINE" ] || { echo "SkyDock didn't answer within 60 s of launching" >&2; exit 1; }
    sleep 0.02
done
T1=$(now)
LAUNCH=$(awk -v a="$T0" -v b="$T1" 'BEGIN { printf "%.2f", b - a }')

sleep 10                                    # let launch work settle
IDLE=$(cpu_percent 30)

"$CLI" timer 10m "Measure" >/dev/null       # a ticking live activity next to the notch
sleep 3
TIMER=$(cpu_percent 20)
"$CLI" timer stop >/dev/null

"$CLI" open home >/dev/null                 # the island expanded on the Home tab
sleep 2
OPEN=$(cpu_percent 15)
"$CLI" collapse >/dev/null
sleep 2

FOOTPRINT=$(vmmap --summary "$PID" 2>/dev/null | awk -F: '/Physical footprint:/ { gsub(/ /, "", $2); print $2; exit }')
FOOTPRINT=${FOOTPRINT:-n/a}
RSS=$(ps -o rss= -p "$PID" | awk '{ printf "%.1fM", $1 / 1024 }')
SIZE=$(du -sk "$APP" | awk '{ printf "%.1fM", $1 / 1024 }')
ARCH=$(uname -m)

TABLE="### SkyDock performance ($ARCH)

| Measure | Value |
|---|---|
| Launch to ready | ${LAUNCH} s |
| CPU, idle (30 s) | ${IDLE} % |
| CPU, countdown in the notch (20 s) | ${TIMER} % |
| CPU, island open on Home (15 s) | ${OPEN} % |
| Physical memory footprint | ${FOOTPRINT} |
| Resident memory | ${RSS} |
| App bundle size | ${SIZE} |
"
echo "$TABLE"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$TABLE" >> "$GITHUB_STEP_SUMMARY"; fi
if [ -n "$OUT" ]; then
    cat > "$OUT" <<JSON
{"arch":"$ARCH","launchSeconds":$LAUNCH,"cpuIdlePercent":$IDLE,"cpuCountdownPercent":$TIMER,"cpuOpenPercent":$OPEN,"footprint":"$FOOTPRINT","rss":"$RSS","bundleSize":"$SIZE"}
JSON
fi
