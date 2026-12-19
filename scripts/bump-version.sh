#!/bin/bash
# Starts a new SkyDock version: sets the version, raises the build number by one and adds an
# "Unreleased" section to CHANGELOG.md for you to fill in (or names the "## [Unreleased]"
# section already there).
#
# Usage: scripts/bump-version.sh <major.minor.patch>      e.g. scripts/bump-version.sh 2.1.0
#
# When the version is ready to ship, replace "Unreleased" with the date (YYYY-MM-DD), merge
# it into main, then tag it (see "Releasing a new version" in README.md).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

NEW="${1:-}"
if ! [[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "usage: scripts/bump-version.sh <major.minor.patch>" >&2
    exit 64
fi

INFO="Sources/SkyDockKit/SkyDockInfo.swift"
OLD="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$INFO" | head -1)"
BUILD="$(sed -n 's/.*static let build = "\(.*\)".*/\1/p' "$INFO" | head -1)"
NEXT_BUILD=$((BUILD + 1))

# The new version must be higher than the current one.
if [ "$(printf '%s\n%s\n' "$OLD" "$NEW" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" != "$NEW" ] || [ "$OLD" = "$NEW" ]; then
    echo "error: $NEW is not higher than the current version $OLD" >&2
    exit 65
fi
if grep -q "^## \[$NEW\]" CHANGELOG.md; then
    echo "error: CHANGELOG.md already has a section for $NEW" >&2
    exit 65
fi

perl -pi -e "s/(static let version = \")[^\"]*(\")/\${1}$NEW\${2}/; s/(static let build = \")[^\"]*(\")/\${1}$NEXT_BUILD\${2}/" "$INFO"

# Notes already written under "## [Unreleased]" become the new version's section; otherwise a
# new section goes above the newest release. Either way, a link joins the others at the bottom.
NEW="$NEW" perl -0pi -e '
    my $v = $ENV{NEW};
    s/^## \[Unreleased\][^\n]*/## [$v] - Unreleased/m
        or s/^(## \[)/## [$v] - Unreleased\n\n### Added\n- \n\n### Changed\n- \n\n### Fixed\n- \n\n$1/m;
    s/^(\[[0-9.]+\]: )/[$v]: https:\/\/github.com\/karimmattar\/SkyDock\/releases\/tag\/v$v\n$1/m;
' CHANGELOG.md

echo "SkyDock $OLD ($BUILD) -> $NEW ($NEXT_BUILD)"
echo "Next: describe the changes in CHANGELOG.md under [$NEW]."
