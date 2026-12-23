# Contributing to SkyDock

Thanks for helping. Bug reports, ideas and pull requests are all welcome. For anything
security-related, follow [SECURITY.md](SECURITY.md) instead of opening an issue.

## Getting set up

Building needs Xcode 16 or later, which runs on macOS 14.5 or later. The package uses Swift
tools version 6.0 (Swift Testing needs the Swift 6 toolchain) with the Swift 5 language mode.
Releases are built with Xcode 26 and the macOS 26 SDK, which gives SkyDock its Liquid Glass look
on macOS 26; older Xcodes build it without that. The app itself runs on macOS 13 or later.

With only the Command Line Tools installed (no Xcode), point Swift at their SDK and their
Swift Testing plugin:

```sh
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

```sh
git clone https://github.com/karimmattar/SkyDock.git && cd SkyDock
swift test                                  # SkyDockKit tests (Swift Testing)
swift build --product SkyDockApp            # the app, debug
scripts/build-app.sh                        # dist/SkyDock.app, DMG and ZIP
dist/SkyDock.app/Contents/MacOS/SkyDock --render-snapshots /tmp/skydock-snapshots   # every UI state as PNGs
```

Render snapshots with the app `scripts/build-app.sh` makes. A plain `swift build` records the
deployment target (macOS 13) as its SDK, so its snapshots show the macOS 13–15 controls
instead of macOS 26's. To render from a debug build, link it the same way:
`swift build -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$(xcrun --show-sdk-path)"`.

`SkyDockKit` and the `skydock` command build on Linux too
(`docker run --rm -v "$PWD":/src -w /src swift:6.1 swift test`), and CI checks that they keep
doing so. The app and the agent service are macOS only.

## Where things go

- **`Sources/SkyDockKit`**: logic that doesn't need AppKit: parsing, the IPC protocol and
  socket, classifiers, preferences, agent hooks (`AgentHooks`, `HookInstaller`), the uninstaller. Put new logic here when
  you can, with tests in `Tests/SkyDockKitTests`.
- **`Sources/SkyDockApp`**: the menu bar app: windows, SwiftUI views and services.
- **`Sources/SkyDockCLI`**: the `skydock` command. It talks to the app over the app's socket,
  and to the agent service over its own (`HubCommands.swift`).
- **`Sources/SkyDockKit/ControlPlane`**: the Agent Hub's protocols, cross-platform and tested
  on Linux: JSON-RPC framing, ACP, SkyDock's MCP server, A2A, cron, prompt templates, the
  daemon protocol and the transcript builder the app's views use.
- **`Sources/SkyDockDaemonCore`** and **`Sources/SkyDockDaemon`**: `skydockd`, the agent
  service (macOS only, tests in `Tests/SkyDockDaemonTests`).
- **`Sources/SkyDockApp/AgentHub`**: the app side: the connection (`AgentHub`), the notch
  views, the Agents window, the automation editor and the settings page.
- **`docs/DesignSystem.md`**: the type, color, spacing, motion and accessibility rules every
  view follows (they build on Apple's Human Interface Guidelines).

### The Agent Hub

- **Two processes.** The app registers `skydockd` with `SMAppService` (the plist is
  `Resources/app.skydock.daemon.plist`) and starts it directly when that isn't allowed. The
  service owns everything that must outlive the app: the SQLite database, agent processes,
  the MCP and A2A servers and the scheduler. The app only shows state and sends requests over
  `~/.skydock/daemon.sock` (newline-delimited JSON-RPC; `DaemonMethod` lists every method).
  After `events.subscribe` the service pushes `event` notifications; their `type` is one of
  `DaemonEventType`.
- **One state queue.** In the service, all state lives on `DaemonQueue.state`. Async code
  hops onto it with `DaemonQueue.run { }`; never block it on an agent or the network.
- **The database is the source of truth.** Every prompt, chunk, tool call, plan, permission
  request and answer is a `session_events` row with a per-chat sequence number, which the app
  uses to merge a snapshot with live events without duplicates. Use the store's upsert
  helpers, not `INSERT OR REPLACE`: that deletes the row first, and the cascade takes its
  events and runs with it.
- **Agents.** Each provider runs as an ACP subprocess, pooled per (provider, folder) and
  stopped after 15 idle minutes. Its environment comes from the login shell, with
  `~/.skydock/bin` first and the provider's API key from the Keychain, only at spawn. The
  command comes from, in order: `SKYDOCK_ACP_COMMAND_<PROVIDER>`, the custom command in
  Settings, `~/.skydock/bin`, the copy SkyDock installed, then the login shell's `PATH`.
- **Agents SkyDock installs.** `AdapterManager` installs Claude, GPT and Gemini into
  `~/.skydock/adapters/<provider>/<version>` with `npm ci --ignore-scripts`, from the
  `package.json` and `package-lock.json` in `Resources/Adapters/<provider>` (copied into the
  app bundle by `scripts/build-app.sh`). It uses the Mac's Node.js 22 or later, or downloads
  the release pinned in `AdapterCatalog` and checks its SHA-256. To move an agent to a new
  version:

  ```sh
  scripts/update-adapters.sh gpt 2.16.0   # rewrites package.json and the lockfile
  scripts/update-adapters.sh              # or refresh every lockfile at its pinned version
  swift test                              # the lockfiles must pin exact, hashed npm packages
  ```

  Then install it over your copy with `skydock providers install gpt --force` and try a chat,
  approvals and the model list before you ship it. Antigravity isn't installed by SkyDock: it
  comes from Google's installer and updates itself.
- **Testing without providers.** `skydockd mock-agent` is a test ACP agent. Point the service
  at it, with nothing shared with your own setup:

  ```sh
  SKYDOCK_HOME=/tmp/sd SKYDOCK_SECRETS=memory SKYDOCK_SKIP_LOGIN_SHELL=1 \
  SKYDOCK_ACP_COMMAND_CLAUDE="$PWD/.build/debug/skydockd mock-agent" .build/debug/skydockd run
  ```

  `scripts/smoke-agent-service.sh` does exactly that and drives a chat, an approval, MCP, a
  shared note and deletion through the `skydock` command; CI runs it on the built app.
- **Installing your own build over another.** Ad-hoc signed builds get a new code identity
  each time. macOS then asks whether the new `skydockd` may read the tokens the previous one
  saved in the Keychain (the service waits until you answer), and launchd refuses to start the
  registered service ("needs LWCR update"; the app and `skydock daemon start` then start it
  directly). Developer ID builds keep their identity across updates, so neither happens there.
  A test home (`SKYDOCK_HOME`, `SKYDOCK_SECRETS=memory`) avoids both.
- **Git in tests.** Worktree tests create commits. Run git there with
  `-c commit.gpgsign=false` (or `GIT_CONFIG_GLOBAL=/dev/null`), or a signing setup that asks
  for a passphrase will hang the test run.

### Scripts

| Script | What it does |
|---|---|
| `scripts/build-app.sh` | Universal app, signing, DMG and ZIP, checksums. `ARCHS=arm64` builds one architecture. |
| `scripts/verify-app.sh` | Checks a built app |
| `scripts/smoke-agent-service.sh` | Drives `skydockd` end to end with its built-in test agent (CI) |
| `scripts/update-adapters.sh` | Pins new versions of the agents SkyDock installs (`Resources/Adapters`) |
| `scripts/docs/make-media.py` | The User Guide's and README's pictures, and the demo video ([how](RELEASING.md#refresh-the-pictures-and-the-demo)) |
| `scripts/record-demo.sh` | A scripted tour of the real app, for your own screen recording |
| `scripts/brand/render.py` | The icon, glyph, banners and DMG background, from code ([Brand](Brand/README.md)) |
| `scripts/bump-version.sh`, `check-release.sh`, `make-cask.sh`, `setup-github.sh` | Releases and repository settings ([RELEASING.md](RELEASING.md)) |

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
  clipboard contents, imported settings, agent output, downloaded packages. Cap sizes, validate, and never
  run or open something without the user's say-so.
- Keep work off the main thread when it touches the disk or the network, and avoid polling
  when the system can notify you.
- No third-party dependencies without discussing it in an issue first.

## Releases (maintainers)

See [RELEASING.md](RELEASING.md): starting, dating and tagging a version, refreshing the pictures,
signing, Homebrew and the repository's rules.
