#!/bin/bash
# Smoke-tests SkyDock's agent service (skydockd) through the skydock command, with no
# provider installed and nothing shared with the Mac it runs on.
#
#   scripts/smoke-agent-service.sh <path/to/skydockd> <path/to/skydock>
#
# For a development build: scripts/smoke-agent-service.sh .build/debug/skydockd .build/debug/skydock
#
# The service runs in a temporary home with in-memory secrets, so ~/.skydock and the Keychain
# are never touched, and the test agent built into skydockd stands in for Claude, GPT, Gemini
# and Antigravity (so no real agent on this Mac is ever started). It checks file permissions, a chat with a permission request answered from the
# command line, the MCP endpoint's token and origin checks, the stdio MCP bridge, a shared note
# (saved, found, deleted and restored), deleting a chat, and stopping the service. The service it starts is always stopped, even on failure.
set -euo pipefail

DAEMON="${1:?usage: smoke-agent-service.sh <skydockd> <skydock>}"
CLI="${2:?usage: smoke-agent-service.sh <skydockd> <skydock>}"
case "$DAEMON" in /*) ;; *) DAEMON="$PWD/$DAEMON" ;; esac
case "$DAEMON" in *" "*) echo "The path to skydockd can't contain spaces: $DAEMON" >&2; exit 64 ;; esac

# Fails the script if the command succeeds. (bash -e ignores a failed `! command`.)
refute() { if "$@" >/dev/null 2>&1; then echo "::error::Should have failed: $*"; exit 1; fi; }

WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/skydock-agents"
rm -rf "$WORK"
mkdir -p "$WORK/project"
export SKYDOCK_HOME="$WORK/home"
export SKYDOCK_SECRETS=memory
export SKYDOCK_SKIP_LOGIN_SHELL=1
for provider in CLAUDE GPT GEMINI ANTIGRAVITY; do export "SKYDOCK_ACP_COMMAND_$provider=$DAEMON mock-agent"; done

"$DAEMON" run > "$WORK/daemon.log" 2>&1 &
DAEMON_PID=$!
trap 'kill $DAEMON_PID 2>/dev/null || true' EXIT
for i in $(seq 1 50); do "$CLI" daemon status >/dev/null 2>&1 && break; sleep 0.2; done
"$CLI" daemon status

# Private to this user: the folder, the socket and the database.
test "$(stat -f %Lp "$SKYDOCK_HOME")" = 700
test "$(stat -f %Lp "$SKYDOCK_HOME/daemon.sock")" = 600
test "$(stat -f %Lp "$SKYDOCK_HOME/skydock.db")" = 600
"$CLI" providers --check

# A chat, a permission request answered from the command line, and the file the agent wrote.
"$CLI" chat new claude "Say hello" --folder "$WORK/project" --wait
CHAT=$("$CLI" chat list --json | python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["id"])')
"$CLI" chat send "$CHAT" "Please write a file"
REQUEST=""
for i in $(seq 1 50); do
  REQUEST=$("$CLI" approvals | awk 'NR == 1 && $1 != "Nothing" { print $1 }')
  [ -n "$REQUEST" ] && break
  sleep 0.2
done
test -n "$REQUEST"
"$CLI" approve "$REQUEST"
"$CLI" chat wait "$CHAT" --timeout 30
grep -q "hello from the mock agent" "$WORK/project/mock-output.txt"
"$CLI" chat show "$CHAT" | tee "$WORK/chat.txt"
grep -q "Write mock-output.txt" "$WORK/chat.txt"
"$CLI" chat list

# SkyDock's MCP endpoint: loopback only, a token required, pages from other sites refused.
ENDPOINT=$("$CLI" mcp endpoint --json)
URL=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["url"])' "$ENDPOINT")
TOKEN=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["token"])' "$ENDPOINT")
case "$URL" in http://127.0.0.1:*) ;; *) echo "::error::The MCP endpoint isn't on loopback: $URL"; exit 1 ;; esac
LIST='{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
status() { curl -s -o /dev/null -w '%{http_code}' -X POST "$URL" -H 'Content-Type: application/json' "$@" -d "$LIST"; }
test "$(status)" = 401
test "$(status -H 'Authorization: Bearer not-the-token')" = 401
test "$(status -H "Authorization: Bearer $TOKEN" -H 'Origin: https://example.com')" = 403
# Output is kept, then searched: `| grep -q` stops reading early, which fails the pipe.
TOOLS=$(curl -s -X POST "$URL" -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" -d "$LIST")
grep -q skydock_list_chats <<< "$TOOLS"
# The same tools over stdio, as other apps run them.
INIT='{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}'
STDIO=$(printf '%s\n%s\n' "$INIT" "$LIST" | "$CLI" mcp)
grep -q skydock_dispatch_task <<< "$STDIO"

# A note shared with every chat in the folder, found again by folder and by search; deleting keeps it restorable.
"$CLI" memory add "Test command" "Run the suite with make check" --folder "$WORK/project" --pin
NOTES=$("$CLI" memory list --folder "$WORK/project" --json)
NOTE=$(python3 -c 'import json, sys; n = json.loads(sys.argv[1]); assert len(n) == 1 and n[0]["pinned"]; print(n[0]["id"])' "$NOTES")
grep -q "make check" <<< "$("$CLI" memory search suite --folder "$WORK/project")"
"$CLI" memory rm "$NOTE"
test "$("$CLI" memory list --folder "$WORK/project")" = "No notes."
"$CLI" memory restore "$NOTE"
grep -q "Test command" <<< "$("$CLI" memory list --folder "$WORK/project")"

# Deleting a chat removes it; stopping the service ends the process.
"$CLI" chat delete "$CHAT"
test "$("$CLI" chat list --json | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))')" = 0
"$CLI" daemon stop
for i in $(seq 1 50); do kill -0 $DAEMON_PID 2>/dev/null || break; sleep 0.2; done
refute kill -0 $DAEMON_PID
refute "$CLI" daemon status
echo "The agent service passed."
