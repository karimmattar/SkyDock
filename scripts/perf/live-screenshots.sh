#!/bin/bash
# Screenshots of SkyDock as it really runs (not the offscreen snapshots): the welcome tour on
# first launch, then the island idle, with a countdown, showing a banner, and expanded on
# every tab. Real compositing, so translucency and blur look as they do for people.
#
#   scripts/perf/live-screenshots.sh "dist/SkyDock.app" <output folder>
#
# Quit any running SkyDock first. SkyDock's preferences are removed before and after the run.
# Taking screenshots needs Screen Recording permission for this shell (granted on CI runners).
set -euo pipefail

APP="${1:?usage: live-screenshots.sh <SkyDock.app> <output folder>}"
OUT="${2:?usage: live-screenshots.sh <SkyDock.app> <output folder>}"
BIN="$APP/Contents/MacOS/SkyDock"
CLI="$APP/Contents/Helpers/skydock"
DOMAIN="app.skydock.SkyDock"
KEY="SkyDock.preferences.v1"
TABS="home shelf clipboard dev agents timer system actions notes"
mkdir -p "$OUT"

PID=""
launch() {
    "$BIN" >/dev/null 2>&1 &
    PID=$!
    for _ in $(seq 1 100); do "$CLI" ping >/dev/null 2>&1 && return; sleep 0.1; done
    echo "SkyDock did not start" >&2
    exit 1
}
quit() {
    if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi
    PID=""
}
trap 'quit; defaults delete "$DOMAIN" 2>/dev/null || true' EXIT
shot() { sleep "${2:-1.2}"; screencapture -x "$OUT/$1.png"; }
press_return() { osascript -e 'tell application "System Events" to key code 36' >/dev/null 2>&1; }

# The welcome tour, as on first launch. Later pages need System Events (Accessibility).
defaults delete "$DOMAIN" 2>/dev/null || true
launch
shot tour-1 2.5
if press_return; then
    shot tour-2 1.2
    press_return && shot tour-3 1.2
fi
quit

# The island, with the tour done.
defaults write "$DOMAIN" "$KEY" -data "$(printf '{"onboardingCompleted":true}' | xxd -p | tr -d '\n')"
launch
shot idle 1.5
"$CLI" timer 25m "Focus" >/dev/null
shot compact-timer
"$CLI" notify "Build finished" --body "web-dashboard · 2m 14s" --style success >/dev/null
shot banner 1.0
sleep 4
for tab in $TABS; do
    "$CLI" open "$tab" >/dev/null
    shot "expanded-$tab" 1.0
done
"$CLI" timer stop >/dev/null
"$CLI" collapse >/dev/null
quit
ls "$OUT"
