#!/bin/bash
# Plays a ~30-second tour of the real SkyDock (live activities, banners and tabs) so you can
# screen-record it. The README's demo video is made from SkyDock's own renders
# (scripts/docs/make-media.py); use this when you want a true capture instead.
#
#   1. Open SkyDock. Install the command line tool (Settings → General) or let this script
#      use the copy inside /Applications/SkyDock.app.
#   2. Press ⌘⇧5 → "Record Selected Portion", select the top of the screen around the notch,
#      and click Record.
#   3. Run:  scripts/record-demo.sh      (Ctrl-C stops it and tidies up)
#   4. Stop the recording from the menu bar.
#
# Heads-up before you publish a recording: the tabs show your real data (clipboard history,
# calendar, shelf, ports). This script replaces a running timer and turns Keep Awake off at
# the end.
set -euo pipefail

CLI="${SKYDOCK_CLI:-$(command -v skydock || echo /Applications/SkyDock.app/Contents/Helpers/skydock)}"
if [[ ! -x "$CLI" ]]; then
    echo "Can't find the skydock command. Install it from SkyDock → Settings → General," >&2
    echo "or set SKYDOCK_CLI to its path." >&2
    exit 1
fi
if ! "$CLI" status >/dev/null 2>&1; then
    echo "SkyDock isn't running. Open it first." >&2
    exit 69
fi

PROJECT="/tmp/web-dashboard"   # only its name ("web-dashboard") appears on screen

# Sends one coding-agent event, exactly as the Claude Code hook would.
agent() {
    printf '{"hook_event_name":"%s","session_id":"skydock-demo","cwd":"%s"%s}' "$1" "$PROJECT" "${2:-}" \
        | "$CLI" agent-hook claude
}

tidy_up() {
    "$CLI" timer stop >/dev/null 2>&1 || true
    "$CLI" awake off >/dev/null 2>&1 || true
    agent SessionEnd >/dev/null 2>&1 || true
    "$CLI" collapse >/dev/null 2>&1 || true
}
trap tidy_up EXIT

for n in 3 2 1; do printf '\rStarting in %s…' "$n"; sleep 1; done
printf '\rRecording the tour (about 30 seconds)…\n'

# 0–3 s: a banner from the terminal
"$CLI" notify "Hello from SkyDock" --body "A live island for your notch" --style success --duration 2.5
sleep 3

# 3–11 s: the open island
"$CLI" open home;      sleep 2.8
"$CLI" open shelf;     sleep 2.4
"$CLI" open clipboard; sleep 2.6
"$CLI" collapse;       sleep 0.6

# 11–14 s: a countdown beside the camera
"$CLI" timer 25m "Deep work" >/dev/null
sleep 2.6

# 14–20 s: a coding agent works, then needs you
agent UserPromptSubmit
sleep 1.6
agent PreToolUse ',"tool_name":"Edit","tool_input":{"file_path":"src/app.ts"}'
sleep 1.6
agent Notification ',"message":"Claude needs your permission to use Bash"'
sleep 2.8

# 20–25 s: a long command reports back
"$CLI" run --name "npm test" -- sleep 3
sleep 2

# 25–30 s: developer tools
"$CLI" awake 1h >/dev/null
sleep 1.6
"$CLI" open dev;    sleep 2
"$CLI" open system; sleep 2

echo "Done. Stop the recording now."
