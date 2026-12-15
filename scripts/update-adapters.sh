#!/bin/bash
# Pins the agent adapters SkyDock installs for its users (see AdapterCatalog in SkyDockKit).
#
#   scripts/update-adapters.sh                    # refresh every lockfile at its pinned version
#   scripts/update-adapters.sh gpt 2.16.0         # move one adapter to another version
#
# Each adapter has a folder in Resources/Adapters with a package.json (the version this release
# was tested with) and a package-lock.json, so `npm ci` installs exactly the tested tree, every
# package checked against its integrity hash. Test a new version before you ship it:
# `swift test`, then `skydock providers install --force` and a chat with each agent.
set -euo pipefail
cd "$(dirname "$0")/.."

package_for() {
    case "$1" in
        claude) echo "@agentclientprotocol/claude-agent-acp" ;;
        gpt) echo "@agentclientprotocol/codex-acp" ;;
        gemini) echo "@google/gemini-cli" ;;
        *) echo "unknown adapter: $1 (claude, gpt or gemini)" >&2; exit 64 ;;
    esac
}

write_package() {
    local provider=$1 version=$2 package
    package=$(package_for "$provider")
    mkdir -p "Resources/Adapters/$provider"
    cat > "Resources/Adapters/$provider/package.json" <<EOF
{
  "name": "skydock-adapter-$provider",
  "private": true,
  "description": "The $provider agent adapter SkyDock installs and keeps up to date",
  "dependencies": {
    "$package": "$version"
  }
}
EOF
}

pinned_version() {
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["dependencies"]; print(next(iter(d.values())))' \
        "Resources/Adapters/$1/package.json"
}

lock() {
    local provider=$1
    echo "==> $provider $(pinned_version "$provider")"
    rm -f "Resources/Adapters/$provider/package-lock.json"
    (cd "Resources/Adapters/$provider" && npm install --package-lock-only --ignore-scripts --no-audit --no-fund >/dev/null)
}

if [ $# -eq 2 ]; then
    write_package "$1" "$2"
    lock "$1"
elif [ $# -eq 0 ]; then
    for provider in claude gpt gemini; do lock "$provider"; done
else
    echo "usage: scripts/update-adapters.sh [<claude|gpt|gemini> <version>]" >&2
    exit 64
fi
