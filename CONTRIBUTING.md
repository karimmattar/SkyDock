# Contributing to SkyDock

Thanks for helping. Bug reports, ideas and pull requests are all welcome. For anything
security-related, follow [SECURITY.md](SECURITY.md) instead of opening an issue.

## Getting set up

Requires macOS 13 or later and Xcode 16 or later (Swift 6 toolchain, Swift 5 language mode).

```sh
git clone https://github.com/karimmattar/SkyDock.git && cd SkyDock
swift test                                  # SkyDockKit tests (Swift Testing)
swift build --product SkyDockApp            # the app, debug
scripts/build-app.sh                        # dist/SkyDock.app, DMG and ZIP
.build/debug/SkyDockApp --render-snapshots /tmp/skydock-snapshots   # every UI state as PNGs
```

`SkyDockKit` builds on Linux too (`docker run --rm -v "$PWD":/src -w /src swift:6.1 swift test`),
and CI checks that it keeps doing so.

Before you push, `scripts/ci-local.sh` runs the CI checks on your Mac: workflow lint, the
macOS and Linux tests (Linux needs Docker running), the universal build and the smoke tests,
then prints a summary. Add `--quick` to run only the lint and the tests, and `--launch` to also
drive the running app (quit SkyDock first). It never runs CI's performance and uninstall steps,
which would change your own settings. See `scripts/ci-local.sh --help`.

## Where things go

- **`Sources/SkyDockKit`**: logic that doesn't need AppKit: parsing, the IPC protocol and
  socket, hook installers, classifiers, preferences, the uninstaller. Put new logic here when
  you can, with tests in `Tests/SkyDockKitTests`.
- **`Sources/SkyDockApp`**: the menu bar app: windows, SwiftUI views and services.
- **`Sources/SkyDockCLI`**: the `skydock` command. It only talks to the app over the socket.
- **`docs/DesignSystem.md`**: the type, color, spacing, motion and accessibility rules every
  view follows (they build on Apple's Human Interface Guidelines).

## Pull requests

1. Branch from `main` and keep the change focused on one thing.
2. Add or update tests for new behavior. For UI changes, render snapshots and check them in
   Light and Dark Mode, with **Increase Contrast** and **Reduce Motion** on.
3. Add a line to the `Unreleased` section of [CHANGELOG.md](CHANGELOG.md) for anything a user
   would notice.
4. Open the pull request. CI must pass (Linux tests, the universal build and smoke tests on
   Apple silicon and Intel) and a code owner reviews it. Pull requests are squashed or rebased
   onto `main`; merge commits are turned off.

### Code style

- Write comments that explain *why*: the constraint, the trade-off, the macOS behavior you're
  working around. Public API gets a doc comment.
- Treat anything from outside the app as untrusted: socket requests, `skydock://` links,
  clipboard contents, imported settings, agent hook payloads. Cap sizes, validate, and never
  run or open something without the user's say-so.
- Keep work off the main thread when it touches the disk or the network, and avoid polling
  when the system can notify you.
- No third-party dependencies without discussing it in an issue first.

## Releases (maintainers)

See [Releasing a new version](README.md#releasing-a-new-version) in the README.
