#!/bin/bash
# Runs the checks from .github/workflows/ci.yml on this Mac, so a change can be tested before
# it is pushed. Each step runs even if an earlier one failed (as CI's smoke matrix does), and a
# summary at the end lists what passed, failed or was skipped. Exits 1 if anything failed.
#
# Usage: scripts/ci-local.sh [--quick] [--no-linux] [--launch]
#
#   --quick     Only the fast checks: workflow lint, debug build, unit tests, Linux tests.
#               Skips the universal app build and the smoke tests.
#   --no-linux  Skip the Linux tests (they need Docker running).
#   --launch    Also launch the built app and drive it through the CLI, as CI's "Launch and
#               drive through the CLI" step does. Quit SkyDock first: the test copy shares the
#               socket and data folder in ~/Library/Application Support/SkyDock with any
#               installed copy. It sends one test notification and changes nothing else.
#
# Environment:
#   DEVELOPER_DIR  Xcode to build with, as in CI (e.g. /Applications/Xcode-26.6.0.app/Contents/Developer).
#   SKIP_DMG=1     Passed to build-app.sh: build only the .app and the ZIP. The DMG step scripts
#                  Finder, which macOS may ask you to allow the first time.
#
# Never run here, because they're written for throwaway CI machines and would change your own
# account: "Performance" (deletes SkyDock's preferences) and "Uninstall" (edits ~/.zshrc and
# ~/.claude/settings.json and moves SkyDock to the Trash). Also not run: the Intel unit tests
# (the Intel app is still checked under Rosetta), CodeQL and the release job, which need GitHub.

# The step functions are called by name, through step().
# shellcheck disable=SC2329
set -uo pipefail   # no -e here: each step decides its own result

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

QUICK=0
LINUX=1
LAUNCH=0
for arg in "$@"; do
    case "$arg" in
        --quick) QUICK=1 ;;
        --no-linux) LINUX=0 ;;
        --launch) LAUNCH=1 ;;
        -h|--help) sed -n '2,/^$/{ /^$/d; s/^# \{0,1\}//; p; }' "$0"; exit 0 ;;
        *) echo "unknown option: $arg (see --help)" >&2; exit 64 ;;
    esac
done

# Read from the workflow, so this script follows CI when its settings change.
WORKFLOW=".github/workflows/ci.yml"
LINUX_IMAGE="$(sed -n 's/^ *container: *\([^ ]*\).*/\1/p' "$WORKFLOW" | head -1)"
MIN_SDK="$(sed -n 's/^ *MIN_SDK: *"\([0-9]*\)".*/\1/p' "$WORKFLOW" | head -1)"
LINUX_IMAGE="${LINUX_IMAGE:-swift:6.1}"
MIN_SDK="${MIN_SDK:-26}"

TEMP_ROOT="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "${TEMP_ROOT%/}/skydock-ci.XXXXXX")"
APP="$WORK/unpacked/SkyDock.app"   # the app from the ZIP, which is what CI's smoke tests run
CLI="$APP/Contents/Helpers/skydock"
RESULTS=()
FAILED=0

bold() { printf '\033[1m%s\033[0m\n' "$*"; }

# Runs a step function in a subshell with `set -e`, logging to $WORK. A plain `if ( … )` would
# turn `set -e` off inside the subshell, so the exit status is read from PIPESTATUS instead.
step() { # <name> <function>
    local name="$1" fn="$2" log start rc
    log="$WORK/$(printf '%s' "$name" | tr -c 'A-Za-z0-9' '-').log"
    echo
    bold "━━ $name"
    start=$SECONDS
    ( set -e; "$fn" ) 2>&1 | tee "$log"
    rc=${PIPESTATUS[0]}
    if [ "$rc" -eq 0 ]; then
        RESULTS+=("PASS|$name|$((SECONDS - start))s")
    else
        RESULTS+=("FAIL|$name|exit $rc, log: $log")
        FAILED=1
    fi
    return "$rc"
}

skip() { # <name> <reason>
    echo
    bold "━━ $1"
    echo "skipped: $2"
    RESULTS+=("SKIP|$1|$2")
}

# ── Steps ────────────────────────────────────────────────────────────────────────────────────

toolchain() {
    sw_vers
    echo "developer dir: $(xcode-select -p)${DEVELOPER_DIR:+ (DEVELOPER_DIR=$DEVELOPER_DIR)}"
    xcodebuild -version
    swift --version
    uname -m
    local ci_xcode
    ci_xcode="$(sed -n 's/.*DEVELOPER_DIR: *\/Applications\/\(Xcode[^/]*\)\.app.*/\1/p' "$WORKFLOW" | head -1)"
    echo "CI builds with: ${ci_xcode:-unknown}"
}

lint_workflows() {
    actionlint
    echo "workflows OK"
}

mac_build() { swift build; }
mac_test() { swift test; }

linux_tests() {
    # Read-only mount and a build folder inside the container: nothing is written to the repo,
    # and the Linux build can't clash with the macOS one in .build.
    docker run --rm -v "$ROOT":/src:ro -w /src "$LINUX_IMAGE" \
        bash -c 'swift build --build-tests --scratch-path /tmp/build && swift test --scratch-path /tmp/build'
}

build_app() {
    MIN_SDK="$MIN_SDK" scripts/build-app.sh
}

smoke_unpack() {
    (cd dist && shasum -a 256 -c SHA256SUMS.txt)
    mkdir -p "$WORK/unpacked"
    ditto -x -k dist/SkyDock-*.zip "$WORK/unpacked"
    local archs
    archs="$(lipo -archs "$APP/Contents/MacOS/SkyDock")"
    echo "architectures: $archs"
    case " $archs " in *" arm64 "*) ;; *) echo "error: no arm64 slice" >&2; return 1 ;; esac
    case " $archs " in *" x86_64 "*) ;; *) echo "error: no x86_64 slice" >&2; return 1 ;; esac
    codesign --verify --deep --strict --verbose=2 "$APP"
}

smoke_version() {
    "$APP/Contents/MacOS/SkyDock" --version
    "$CLI" version
}

smoke_intel() {
    arch -x86_64 "$APP/Contents/MacOS/SkyDock" --version
    arch -x86_64 "$CLI" version
}

smoke_ports() {
    # CI uses 8765; take the next free port if something on this Mac already listens there.
    local port=8765 server
    while curl -s -o /dev/null "http://127.0.0.1:$port/"; do port=$((port + 1)); done
    python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 &
    server=$!
    # shellcheck disable=SC2064
    trap "kill $server 2>/dev/null" EXIT   # expanded now: $server is gone when the trap runs
    # Wait until the server answers, so both scans can see it.
    for _ in $(seq 1 60); do
        curl -s -o /dev/null "http://127.0.0.1:$port/" && break
        sleep 0.5
    done
    "$APP/Contents/MacOS/SkyDock" --list-ports | tee "$WORK/ports.txt"
    # The native (libproc) scan must find the test server, as lsof does.
    if ! grep -q "^$port " < <(awk '/^lsof/ { exit } { print }' "$WORK/ports.txt"); then
        echo "error: the native scan did not find the test server on port $port" >&2
        return 1
    fi
    echo "native scan found port $port"
}

smoke_bridge() {
    # CI prints the result without failing on it: the bridge depends on what's playing and on
    # the macOS version, not only on the build.
    local rc=0
    /usr/bin/perl "$APP/Contents/Resources/media-bridge.pl" \
        "$APP/Contents/Frameworks/libSkyDockMediaBridge.dylib" test || rc=$?
    echo "bridge exit code: $rc"
}

smoke_snapshots() {
    "$APP/Contents/MacOS/SkyDock" --render-snapshots "$WORK/snapshots"
    local count
    count="$(find "$WORK/snapshots" -name '*.png' | wc -l | tr -d ' ')"
    echo "$count snapshots in $WORK/snapshots"
    [ "$count" -gt 0 ]
}

smoke_launch() {
    local app_pid start socket
    "$APP/Contents/MacOS/SkyDock" > "$WORK/app.log" 2>&1 &
    app_pid=$!
    # shellcheck disable=SC2064
    trap "kill $app_pid 2>/dev/null" EXIT   # expanded now, as above
    for _ in $(seq 1 30); do
        "$CLI" ping >/dev/null 2>&1 && break
        sleep 1
    done
    "$CLI" ping
    "$CLI" status
    # The socket must be private to this user.
    socket="$HOME/Library/Application Support/SkyDock/ipc.sock"
    test "$(stat -f %Lp "$socket")" = 600
    test "$(stat -f %Lp "$(dirname "$socket")")" = 700
    "$CLI" notify "Hello from ci-local" --body "SkyDock on $(uname -m)" --style success
    # Hooks must never hold up the agent that calls them, even if stdin never closes.
    start=$SECONDS
    "$CLI" agent-hook claude < <(sleep 30 2>/dev/null)   # its stderr would hold the log pipe open for 30 s
    test $((SECONDS - start)) -le 5
    # A second launch must hand over to the running instance and exit.
    "$APP/Contents/MacOS/SkyDock"
    echo "second instance exited cleanly"
    kill -0 "$app_pid"
    kill "$app_pid"
    wait "$app_pid" || true
    if "$CLI" ping >/dev/null 2>&1; then
        echo "error: SkyDock still answers after quitting" >&2
        return 1
    fi
    echo "launch test passed (app log: $WORK/app.log)"
}

# ── Run ──────────────────────────────────────────────────────────────────────────────────────

bold "SkyDock local CI — logs in $WORK"

step "Toolchain" toolchain

if command -v actionlint >/dev/null 2>&1; then
    step "Lint workflows (actionlint)" lint_workflows
else
    skip "Lint workflows (actionlint)" "not installed: brew install actionlint"
fi

step "Compile (debug)" mac_build
step "Unit tests ($(uname -m))" mac_test

if [ "$LINUX" = 0 ]; then
    skip "Core tests (Linux, $LINUX_IMAGE)" "--no-linux"
elif ! command -v docker >/dev/null 2>&1; then
    skip "Core tests (Linux, $LINUX_IMAGE)" "Docker is not installed"
elif ! docker info >/dev/null 2>&1; then
    skip "Core tests (Linux, $LINUX_IMAGE)" "Docker is not running: open -a Docker"
else
    step "Core tests (Linux, $LINUX_IMAGE)" linux_tests
fi

if [ "$QUICK" = 1 ]; then
    skip "Universal app and smoke tests" "--quick"
elif step "Build universal app, DMG and ZIP (MIN_SDK=$MIN_SDK)" build_app \
    && step "Smoke: unpack, checksums, architectures, signature" smoke_unpack; then
    step "Smoke: version" smoke_version
    if arch -x86_64 /usr/bin/true 2>/dev/null; then
        step "Smoke: Intel under Rosetta" smoke_intel
    else
        skip "Smoke: Intel under Rosetta" "Rosetta not installed: softwareupdate --install-rosetta"
    fi
    step "Smoke: native port scan" smoke_ports
    step "Smoke: media bridge self-test" smoke_bridge
    step "Smoke: render UI snapshots" smoke_snapshots
    if [ "$LAUNCH" = 0 ]; then
        skip "Smoke: launch and drive through the CLI" "pass --launch to run it"
    elif pgrep -x SkyDock >/dev/null 2>&1; then
        skip "Smoke: launch and drive through the CLI" "SkyDock is running: quit it first"
    else
        step "Smoke: launch and drive through the CLI" smoke_launch
    fi
else
    skip "Smoke tests" "the app build failed"
fi

echo
bold "━━ Summary"
for result in "${RESULTS[@]}"; do
    IFS='|' read -r status name detail <<< "$result"
    case "$status" in
        PASS) color=32 ;;
        FAIL) color=31 ;;
        *) color=33 ;;
    esac
    printf '\033[%sm%-4s\033[0m  %-52s %s\n' "$color" "$status" "$name" "$detail"
done
echo
echo "Logs: $WORK"
exit "$FAILED"
