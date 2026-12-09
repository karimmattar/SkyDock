#!/bin/bash
# Checks that the working tree is ready to release <version> and writes its release notes
# (the CHANGELOG section) to [notes-file]. CI runs it before publishing a release.
#
# Run it yourself before pushing a release tag: v* tags can't be moved or deleted once pushed
# (see .github/rulesets), so a tag on a commit that fails these checks means a new version.
#
# Usage: scripts/check-release.sh <major.minor.patch> [notes-file]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="${1:-}"
NOTES="${2:-/dev/null}"

fail() {
    echo "error: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$*"; fi
    exit 1
}

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "usage: scripts/check-release.sh <major.minor.patch> [notes-file]"

APP_VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/SkyDockKit/SkyDockInfo.swift | head -1)"
[ "$VERSION" = "$APP_VERSION" ] || fail "$VERSION does not match the app version $APP_VERSION in SkyDockInfo.swift"

grep -q "^## \[$VERSION\]" CHANGELOG.md || fail "CHANGELOG.md has no section for $VERSION"
if grep -q "^## \[$VERSION\] - Unreleased" CHANGELOG.md; then
    fail "CHANGELOG.md still marks $VERSION as Unreleased; replace it with the release date"
fi

# The CHANGELOG section for this version, without its heading and link references.
SECTION="$(awk -v v="$VERSION" '
    index($0, "## [" v "]") == 1 { on = 1; next }
    on && /^## \[/ { exit }
    on && !/^\[[0-9.]+\]: / { print }
' CHANGELOG.md)"
grep -q '[^[:space:]]' <<< "$SECTION" || fail "The CHANGELOG section for $VERSION is empty"
if grep -qE '^- *$' <<< "$SECTION"; then
    fail "The CHANGELOG section for $VERSION has empty bullets left from scripts/bump-version.sh"
fi
grep -q "^\[$VERSION\]: " CHANGELOG.md || fail "CHANGELOG.md has no link reference for [$VERSION]"

printf '%s\n' "$SECTION" > "$NOTES"
echo "SkyDock $VERSION is ready to release." >&2
