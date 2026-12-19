#!/bin/bash
# Checks a built SkyDock.app before it is packaged: every executable has both architectures
# and a valid signature, no executable carries entitlements beyond Resources/SkyDock.entitlements,
# none can be debugged by other processes (get-task-allow), and every build, ad-hoc included, uses
# the hardened runtime (without it, other programs can load code into SkyDock and use its
# permissions). scripts/build-app.sh runs it after signing, so CI checks every build and
# the release job checks the signed one. Notarization is checked where it happens, in build-app.sh.
#
# Usage: scripts/verify-app.sh <path to SkyDock.app>
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:?usage: scripts/verify-app.sh <path to SkyDock.app>}"
CONTENTS="$APP/Contents"
ALLOWED="$ROOT/Resources/SkyDock.entitlements"
REQUIRED_ARCHS="${ARCHS:-arm64 x86_64}"
FAILED=0

fail() {
    echo "verify-app: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$*"; fi
    FAILED=1
}

# Top-level keys of a property list, one per line.
plist_keys() {
    plutil -p "$1" 2>/dev/null | sed -n 's/^  "\([^"]*\)" =>.*/\1/p'
}

ALLOWED_KEYS="$(plist_keys "$ALLOWED")"
[ -n "$ALLOWED_KEYS" ] || fail "can't read the allowed entitlements in $ALLOWED"

BINARIES=("$CONTENTS/MacOS/SkyDock" "$CONTENTS/MacOS/skydockd" "$CONTENTS/Helpers/skydock"
          "$CONTENTS/Frameworks/libSkyDockMediaBridge.dylib")
DEVELOPER_ID=0
if codesign --display --verbose=2 "$APP" 2>&1 | grep -q '^Authority=Developer ID Application'; then
    DEVELOPER_ID=1
fi

for binary in "${BINARIES[@]}"; do
    name="${binary#"$CONTENTS/"}"
    if [ ! -f "$binary" ]; then fail "$name is missing"; continue; fi

    archs="$(lipo -archs "$binary")"
    for arch in $REQUIRED_ARCHS; do
        case " $archs " in *" $arch "*) ;; *) fail "$name has no $arch slice (has: $archs)" ;; esac
    done

    codesign --verify --strict "$binary" 2>/dev/null || fail "$name: signature is not valid"

    entitlements="$(mktemp)"
    codesign --display --entitlements - --xml "$binary" > "$entitlements" 2>/dev/null || true
    if [ -s "$entitlements" ]; then
        for key in $(plist_keys "$entitlements"); do
            if [ "$key" = "com.apple.security.get-task-allow" ]; then
                fail "$name allows debugging (get-task-allow)"
            elif ! grep -qxF "$key" <<< "$ALLOWED_KEYS"; then
                fail "$name has an entitlement that isn't in Resources/SkyDock.entitlements: $key"
            fi
        done
    fi
    rm -f "$entitlements"

    flags="$(codesign --display --verbose=2 "$binary" 2>&1 | sed -n 's/^CodeDirectory.*flags=\([^ ]*\).*/\1/p')"
    case "$flags" in *runtime*) ;; *) fail "$name is not signed with the hardened runtime (flags: $flags)" ;; esac
done

if [ "$FAILED" != 0 ]; then
    exit 1
fi
echo "verify-app: $(basename "$APP") passed ($REQUIRED_ARCHS; $([ "$DEVELOPER_ID" = 1 ] && echo "Developer ID" || echo "ad-hoc signature"), hardened runtime)"
