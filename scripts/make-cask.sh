#!/bin/bash
# Writes the Homebrew cask for a SkyDock release, so people can install and update it with
#
#   brew install --cask karimmattar/tap/skydock
#
# Usage: scripts/make-cask.sh <major.minor.patch> <SHA256SUMS.txt> [repository]
#
# The checksum comes from the release's SHA256SUMS.txt; the repository defaults to
# karimmattar/SkyDock. Set NOTARIZED=1 for a Developer ID build: unsigned builds get a note
# that explains the one-time "Open Anyway" step. The release job attaches the result to the
# GitHub release as skydock.rb; copy it to Casks/skydock.rb in the tap repository
# (github.com/<owner>/homebrew-tap). See README.md, "Homebrew".
set -euo pipefail

VERSION="${1:-}"
SUMS="${2:-}"
REPO="${3:-karimmattar/SkyDock}"

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ -f "$SUMS" ] \
    || { echo "usage: scripts/make-cask.sh <major.minor.patch> <SHA256SUMS.txt> [owner/repo]" >&2; exit 64; }
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "error: bad repository $REPO" >&2; exit 64; }

SHA="$(awk -v f="SkyDock-$VERSION.dmg" '$2 == f || $2 == "*" f { print $1 }' "$SUMS")"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || { echo "error: no SHA-256 for SkyDock-$VERSION.dmg in $SUMS" >&2; exit 65; }

CAVEATS=""
if [ "${NOTARIZED:-0}" != "1" ]; then
    CAVEATS='

  caveats <<~EOS
    This build is not notarized by Apple. The first time you open SkyDock, macOS will
    stop it: open System Settings > Privacy & Security and click "Open Anyway".
  EOS'
fi

cat <<RUBY
cask "skydock" do
  version "$VERSION"
  sha256 "$SHA"

  url "https://github.com/$REPO/releases/download/v#{version}/SkyDock-#{version}.dmg"
  name "SkyDock"
  desc "Notch companion with timers, clipboard history, system tools and an AI agent hub"
  homepage "https://github.com/$REPO"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :ventura"

  app "SkyDock.app"
  binary "#{appdir}/SkyDock.app/Contents/Helpers/skydock"

  # The Agent Hub's background service (skydockd) is a LaunchAgent the app registers itself.
  uninstall quit:      "app.skydock.SkyDock",
            launchctl: "app.skydock.daemon"

  # The same locations SkyDock's own uninstaller removes (Sources/SkyDockKit/Uninstaller.swift).
  # That uninstaller (SkyDock.app --uninstall) also removes its shell setup, hooks an earlier
  # version added, and the Agent Hub's Keychain items (service "app.skydock.secrets"), which a
  # cask can't reach. ~/.skydock holds the Agent Hub's adapters, logs and automation worktrees.
  zap trash: [
    "~/.skydock",
    "~/Library/Application Support/SkyDock",
    "~/Library/Caches/app.skydock.SkyDock",
    "~/Library/HTTPStorages/app.skydock.SkyDock",
    "~/Library/HTTPStorages/app.skydock.SkyDock.binarycookies",
    "~/Library/Preferences/app.skydock.SkyDock.plist",
    "~/Library/Saved Application State/app.skydock.SkyDock.savedState",
    "~/Library/WebKit/app.skydock.SkyDock",
  ]$CAVEATS
end
RUBY
