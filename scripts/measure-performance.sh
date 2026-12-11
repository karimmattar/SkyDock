#!/bin/bash
# Measures SkyDock's resource use so optimizations are compared against numbers, not guesses.
#
#   scripts/measure-performance.sh "dist/SkyDock.app" [results.json]
#
# Reports launch-to-ready time; CPU while idle, with a live countdown, with the island open,
# with the island open on a tab that updates every second, while opening and closing the
# island, while switching tabs and while the pointer moves across the screen; and memory
# (physical footprint before and after using the island, and its peak), resident memory and
# the bundle size. Prints a Markdown table, appends it to the GitHub job summary when run in
# Actions, and writes JSON when a path is given. scripts/perf/compare.py compares two runs.
#
# It launches the app on its own: quit any running SkyDock first. If this Mac has never run
# SkyDock, the welcome tour is marked as done for the run and that setting is removed after.
# The pointer measurement posts mouse-moved events; where this shell may not do that
# (Accessibility), it is reported as n/a. The clipboard measurement copies four large pictures
# (made from a screenshot) to the clipboard, so SkyDock's clipboard history keeps them.
#
# With PROFILE_DIR set, it also records call-stack samples (`sample`) while switching tabs and
# with the island open on a countdown, after the measurements, into that folder.
set -euo pipefail

APP="${1:?usage: measure-performance.sh <SkyDock.app> [results.json]}"
OUT="${2:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$APP/Contents/MacOS/SkyDock"
CLI="$APP/Contents/Helpers/skydock"
DOMAIN="app.skydock.SkyDock"
KEY="SkyDock.preferences.v1"
TABS="home shelf clipboard dev agents timer system actions notes"

now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
# Accumulated CPU time (user + system) of a process, in seconds. ps prints [[hh:]mm:]ss.cc.
cpu_seconds() { ps -o time= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; printf "%.3f\n", s }'; }
# Average CPU % of one core over the given number of seconds.
cpu_percent() {
    local c0 c1
    c0=$(cpu_seconds "$PID"); sleep "$1"; c1=$(cpu_seconds "$PID")
    awk -v a="$c0" -v b="$c1" -v s="$1" 'BEGIN { printf "%.2f", (b - a) / s * 100 }'
}
# Average CPU % while a command runs (for measurements that drive the app).
cpu_percent_during() {
    local c0 c1 t0 t1
    c0=$(cpu_seconds "$PID"); t0=$(now)
    "$@"
    c1=$(cpu_seconds "$PID"); t1=$(now)
    awk -v a="$c0" -v b="$c1" -v s0="$t0" -v s1="$t1" 'BEGIN { printf "%.2f", (b - a) / (s1 - s0) * 100 }'
}
# A vmmap summary value ("Physical footprint:" or "Physical footprint (peak):") in MB.
footprint_mb() {
    vmmap --summary "$PID" 2>/dev/null | awk -v key="$1" '
        index($0, key) == 1 {
            v = substr($0, length(key) + 1); gsub(/ /, "", v)
            unit = substr(v, length(v)); n = substr(v, 1, length(v) - 1) + 0
            if (unit == "K") n /= 1024; else if (unit == "G") n *= 1024; else if (unit != "M") n = v / 1048576
            printf "%.1f", n; exit
        }'
}

if "$CLI" ping >/dev/null 2>&1; then
    echo "SkyDock is already running. Quit it first so the measurement starts from a fresh launch." >&2
    exit 1
fi
VERSION=$("$BIN" --version 2>/dev/null || echo "SkyDock")

WROTE_PREFS=0
if ! defaults read "$DOMAIN" "$KEY" >/dev/null 2>&1; then
    defaults write "$DOMAIN" "$KEY" -data "$(printf '{"onboardingCompleted":true}' | xxd -p | tr -d '\n')"
    WROTE_PREFS=1
fi

PID=""
WORK=$(mktemp -d)
cleanup() {
    if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi
    if [ "$WROTE_PREFS" = 1 ]; then defaults delete "$DOMAIN" "$KEY" 2>/dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

# Built before launch so compiling it doesn't run during a measurement.
SWEEP=""
if swiftc -O "$ROOT/scripts/perf/pointer-sweep.swift" -o "$WORK/pointer-sweep" >/dev/null 2>&1; then
    SWEEP="$WORK/pointer-sweep"
fi

# Four different large pictures (12 megapixels, like an iPhone photo) for the clipboard.
PICTURES=""
if screencapture -x "$WORK/screen.png" 2>/dev/null && [ -s "$WORK/screen.png" ]; then
    PICTURES="$WORK/photo1.png $WORK/photo2.png $WORK/photo3.png $WORK/photo4.png"
    sips -z 3024 4032 "$WORK/screen.png" --out "$WORK/photo1.png" >/dev/null
    sips --flip horizontal "$WORK/photo1.png" --out "$WORK/photo2.png" >/dev/null
    sips --flip vertical "$WORK/photo1.png" --out "$WORK/photo3.png" >/dev/null
    sips --rotate 180 "$WORK/photo2.png" --out "$WORK/photo4.png" >/dev/null || PICTURES=""
fi

T0=$(now)
"$BIN" >/dev/null 2>&1 &
PID=$!
until "$CLI" ping >/dev/null 2>&1; do
    kill -0 "$PID" 2>/dev/null || { echo "SkyDock exited during launch" >&2; exit 1; }
    sleep 0.02
done
T1=$(now)
LAUNCH=$(awk -v a="$T0" -v b="$T1" 'BEGIN { printf "%.2f", b - a }')

sleep 10                                    # let launch work settle
IDLE=$(cpu_percent 30)
FOOTPRINT_IDLE=$(footprint_mb "Physical footprint:")

"$CLI" timer 10m "Measure" >/dev/null       # a ticking live activity next to the notch
sleep 3
TIMER=$(cpu_percent 20)
"$CLI" timer stop >/dev/null

"$CLI" open home >/dev/null                 # the island expanded on the Home tab
sleep 2
OPEN=$(cpu_percent 15)

"$CLI" timer 10m "Measure" >/dev/null       # the island open on a tab that changes every second
"$CLI" open timer >/dev/null
sleep 2
OPEN_LIVE=$(cpu_percent 15)
"$CLI" timer stop >/dev/null
"$CLI" collapse >/dev/null
sleep 2

open_close() {                              # the island's open and close animations
    for _ in 1 2 3 4 5 6 7 8; do
        "$CLI" open home >/dev/null; sleep 0.6
        "$CLI" collapse >/dev/null; sleep 0.6
    done
}
ANIMATE=$(cpu_percent_during open_close)
sleep 2

tab_tour() {                                # every tab (except the camera), three times
    for _ in 1 2 3; do
        for tab in $TABS; do "$CLI" open "$tab" >/dev/null; sleep 0.7; done
    done
}
TABSWITCH=$(cpu_percent_during tab_tour)
"$CLI" collapse >/dev/null
sleep 3

POINTER="n/a"
if [ -n "$SWEEP" ]; then
    c0=$(cpu_seconds "$PID")
    if RESULT=$("$SWEEP" 10) && [ "$RESULT" = "moved" ]; then
        c1=$(cpu_seconds "$PID")
        POINTER=$(awk -v a="$c0" -v b="$c1" 'BEGIN { printf "%.2f", (b - a) / 10 * 100 }')
    fi
fi
sleep 2

FOOTPRINT=$(footprint_mb "Physical footprint:")
PEAK=$(footprint_mb "Physical footprint (peak):")
FOOTPRINT_IDLE=${FOOTPRINT_IDLE:-n/a}; FOOTPRINT=${FOOTPRINT:-n/a}; PEAK=${PEAK:-n/a}

CLIPBOARD="n/a"                             # large pictures in the clipboard history, shown
if [ -n "$PICTURES" ]; then
    for picture in $PICTURES; do
        osascript -e "set the clipboard to (read (POSIX file \"$picture\") as «class PNGf»)" >/dev/null 2>&1 || true
        sleep 1.5
    done
    "$CLI" open clipboard >/dev/null
    sleep 3
    "$CLI" collapse >/dev/null
    sleep 2
    CLIPBOARD=$(footprint_mb "Physical footprint:")
    CLIPBOARD=${CLIPBOARD:-n/a}
fi

if [ -n "${PROFILE_DIR:-}" ]; then
    mkdir -p "$PROFILE_DIR"
    SAMPLE=(sample)
    if sudo -n true 2>/dev/null; then SAMPLE=(sudo -n sample); fi
    profile() {                             # profile <name> <seconds> <command...>
        local name=$1 seconds=$2; shift 2
        "${SAMPLE[@]}" "$PID" "$seconds" -mayDie -file "$PROFILE_DIR/$name.txt" >/dev/null 2>&1 &
        local sampler=$!
        sleep 0.5
        "$@"
        wait "$sampler" || echo "sample failed for $name" >&2
    }
    tabs_once() { for tab in $TABS; do "$CLI" open "$tab" >/dev/null; sleep 0.7; done; }
    profile tabs 8 tabs_once
    "$CLI" timer 10m "Profile" >/dev/null
    "$CLI" open timer >/dev/null
    sleep 1
    profile timer 10 sleep 10
    "$CLI" timer stop >/dev/null
    "$CLI" collapse >/dev/null
fi
RSS=$(ps -o rss= -p "$PID" | awk '{ printf "%.1f", $1 / 1024 }')
SIZE=$(du -sk "$APP" | awk '{ printf "%.1f", $1 / 1024 }')
ARCH=$(uname -m)
POINTER_CELL=$([ "$POINTER" = "n/a" ] && echo "n/a (can't post events here)" || echo "$POINTER %")

TABLE="### $VERSION performance ($ARCH)

| Measure | Value |
|---|---|
| Launch to ready | ${LAUNCH} s |
| CPU, idle (30 s) | ${IDLE} % |
| CPU, countdown in the notch (20 s) | ${TIMER} % |
| CPU, island open on Home (15 s) | ${OPEN} % |
| CPU, island open on Timer with a countdown (15 s) | ${OPEN_LIVE} % |
| CPU, opening and closing the island (8 times) | ${ANIMATE} % |
| CPU, switching tabs (27 switches) | ${TABSWITCH} % |
| CPU, pointer moving across the screen (10 s) | ${POINTER_CELL} |
| Physical memory footprint, idle after launch | ${FOOTPRINT_IDLE} MB |
| Physical memory footprint, after using the island | ${FOOTPRINT} MB |
| Physical memory footprint, peak | ${PEAK} MB |
| Physical memory footprint, 4 large pictures in the clipboard | $([ "$CLIPBOARD" = "n/a" ] && echo "n/a" || echo "$CLIPBOARD MB") |
| Resident memory | ${RSS} MB |
| App bundle size | ${SIZE} MB |
"
echo "$TABLE"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$TABLE" >> "$GITHUB_STEP_SUMMARY"; fi
num() { [ "$1" = "n/a" ] && echo null || echo "$1"; }
if [ -n "$OUT" ]; then
    cat > "$OUT" <<JSON
{"version":"$VERSION","arch":"$ARCH","launchSeconds":$LAUNCH,"cpuIdlePercent":$IDLE,"cpuCountdownPercent":$TIMER,"cpuOpenPercent":$OPEN,"cpuOpenLivePercent":$OPEN_LIVE,"cpuOpenClosePercent":$ANIMATE,"cpuTabSwitchPercent":$TABSWITCH,"cpuPointerPercent":$(num "$POINTER"),"footprintIdleMB":$(num "$FOOTPRINT_IDLE"),"footprintMB":$(num "$FOOTPRINT"),"footprintPeakMB":$(num "$PEAK"),"footprintClipboardMB":$(num "$CLIPBOARD"),"rssMB":$RSS,"bundleSizeMB":$SIZE}
JSON
fi
