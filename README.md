<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Brand/banner-dark.png">
    <img src="Brand/banner-light.png" width="840" alt="SkyDock: a free live island for your MacBook notch">
  </picture>
</p>

<p align="center">
  <b>A free, open-source live island for your MacBook notch.</b><br>
  Built for everyone, with extras for developers and engineers.<br>
  Native Swift · Apple silicon &amp; Intel · macOS 13 Ventura or later
</p>

<p align="center">
  <a href="docs/media/skydock-demo.mp4">
    <img src="docs/media/skydock-demo.gif" width="800" alt="SkyDock in 30 seconds: music, meetings, the file shelf, clipboard history, timers, AI coding agents, developer tools and the Command Bar around the MacBook notch">
  </a>
  <br>
  <sub>▶︎ <a href="docs/media/skydock-demo.mp4">Watch the 30-second tour in full quality</a> · Made from SkyDock's own screens with sample data</sub>
</p>

<p align="center">
  <b><a href="https://github.com/karimmattar/SkyDock/releases/latest">Download</a></b> ·
  <b><a href="docs/README.md">User Guide</a></b> ·
  <a href="docs/getting-started.md">Getting started</a> ·
  <a href="docs/faq.md">FAQ</a>
</p>

---

SkyDock turns the dead space around the MacBook notch into a living, glanceable
island. Media, timers, meetings, files and charging show up as **live activities** around
the camera. Hover the notch (or press <kbd>⌃⌥Space</kbd>) to open a full **dock**
with ten tabs, or press <kbd>⌃⌥K</kbd> for the **Command Bar**. On Macs and external
displays without a notch, SkyDock draws a virtual one.

## Highlights

### For everyone
| | |
|---|---|
| 🎵 **Now Playing** | Artwork, scrubber and controls for Music, Spotify, browsers, Podcasts and any app that reports Now Playing (works on macOS 15.4+ too). Live audio bars around the notch. |
| 🗂 **File Shelf** | Drag files onto the notch to park them, then drag them out into any app. AirDrop drop zone, compress, copy, Quick Look thumbnails. Finished downloads offer *Add to Shelf*. |
| 📋 **Clipboard history** | Searchable, pinnable history with images and files. Skips passwords that password managers mark as secret, and apps you exclude; pause it for anything else. Optional link cleaning (strips `utm_`, `fbclid`…), auto-clear after a few minutes or on screen lock, and paste as plain text. |
| 📅 **Calendar & Reminders** | Next meetings with **one-click Join** (Zoom, Meet, Teams, Webex, FaceTime, Slack…), a heads-up before they start, and reminders due today. |
| ⏱ **Timers** | Countdown presets, natural input (`90s`, `1h30m`), Pomodoro with breaks, stopwatch with laps. The countdown ticks next to the notch. |
| 🔋 **Battery & HUD** | Charging and low-battery activities, health and cycle count. Volume and brightness HUD in the notch, with an optional replacement for the system HUD. |
| 🔍 **Command Bar** | <kbd>⌃⌥K</kbd> from anywhere: open apps and tabs, run Mac commands (lock, sleep displays, Dark Mode, eject, quit apps, mute the mic, switch the sound output), find clipboard items, do sums and unit conversions, start timers. |
| 🖼 **Screen tools** | Copy text from any part of the screen, scan QR codes and pick colors. Read on your Mac with Apple's Vision, never uploaded. |
| ⚡️ **Quick actions** | Launch apps, folders, URLs, Shortcuts or shell commands from the notch. |
| 📝 **Notes** and 🪞 **Mirror** | A scratchpad that saves itself, and a camera check before calls. The camera runs only while the tab is open. |
| 🩺 **Health alerts** | A heads-up when memory runs low, the Mac runs hot or the disk is nearly full. Event-driven, so it costs next to nothing. |

### For developers & engineers
| | |
|---|---|
| 💬 **Agent Hub** | Run **Claude, GPT (Codex), Gemini and Antigravity** from SkyDock: chats in any project folder, permission requests answered from the notch (<kbd>⌘↵</kbd> Allow Once, <kbd>⇧⌘↵</kbd> Allow Session, <kbd>⌘⌫</kbd> Deny), and automations on a schedule, a shortcut, folder changes or a webhook, each in its own git worktree. Chats survive app restarts. SkyDock installs and updates Claude Code, Codex and Gemini CLI at the versions it was tested with. Speaks ACP, MCP and A2A. [Guide →](docs/agent-hub.md) |
| 🔀 **LLM Gateway** | One OpenAI- and Anthropic-compatible address on your Mac (`127.0.0.1:4141`) for all your AI providers: OpenAI, Anthropic, Gemini, Groq, OpenRouter, Mistral, Cerebras, DeepSeek, Ollama and LM Studio, with your own keys. Routes fall back to the next model before the first word, with per-provider limits, budgets and a usage dashboard. Claude Code, Codex, the OpenAI and Anthropic SDKs and other local apps can use it, and so can chats with no folder. [Guide →](docs/gateway.md) |
| ⚡️ **Quick Ask** | Press <kbd>⌃⌥A</kbd> in any app to ask a model about the text you selected, then copy the answer or go on in the Agents window. [Guide →](docs/agent-hub.md#quick-ask-from-any-app) |
| 🤖 **Terminal sessions** | Running Claude Code, Codex or Gemini CLI in a terminal? Switch each one on in Settings → AI → Agents → Terminal and the notch shows when it's working, needs you, or finishes, with a banner and a sound. One small hook in the agent's own settings, nothing else touched. [Guide →](docs/ai-agents.md) |
| 📊 **AI usage & limits** | Today's tokens and their API value, a 7-day chart, Claude's 5-hour window and Codex's 5-hour and weekly limits, with a warning at 90%. Read from the agents' own local logs: no sign-in, no API key. Also `skydock usage`. |
| 🖥 **Long-running commands** | Add one line to your shell config: when a command that took more than 10 s finishes while you're elsewhere, the notch tells you whether it succeeded and how long it took. |
| 🌐 **Ports & dev servers** | Every listening port with its project folder. Open, copy the URL or stop the process. Warns when a server is exposed to the network, and announces new dev servers. |
| 🧰 **Clipboard dev tools** | Detects JSON, JWT, Base64, URLs, UUIDs, epoch timestamps, colors and code. One click to format/minify JSON, decode a JWT, convert timestamps and colors, hash (SHA-256) or change case. |
| 🔐 **SSH hosts** | Hosts from `~/.ssh/config` (including `Include`) with one-click connect. |
| ☕️ **Keep awake** | Prevent sleep indefinitely or for a set time, e.g. during long builds or downloads. |
| 📟 **System monitor** | CPU, memory pressure, GPU, network, disk and top processes. It samples only while the tab is visible. |
| ⌨️ **`skydock` CLI + URL scheme** | Drive the island from scripts, Makefiles, CI hooks or Shortcuts: `skydock notify`, `skydock run`, `skydock progress`, `skydock timer`, `skydock usage`, `skydock bar`, `skydock://notify?...` |

### Customizable
Tab order and visibility, default tab, island size (compact, regular, large), animation
style (bouncy, smooth, snappy), hover and close
delays, open on hover or click, live activities per kind, banner duration, displays
(built-in, main or all), hide in full screen, global shortcuts, quick actions, Pomodoro
lengths, timer presets, clipboard limits and blocklist. Settings can be exported and
imported as JSON.

## How SkyDock compares

Most notch apps focus on media, a file tray and a calendar. Many good ones are paid. SkyDock
covers those basics for free and adds a layer for people who live in terminals and editors.

| | Typical notch apps | **SkyDock** |
|---|---|---|
| Price | Often paid or subscription | **Free** |
| Apple silicon **and Intel** | Varies | **Universal binary** |
| Macs without a notch / external displays | Varies | **Virtual notch, per-display placement** |
| Media, file shelf, calendar, HUD | ✓ | ✓ (+ AirDrop zone, meeting Join, downloads) |
| Clipboard history with dev transforms | Rare | ✓ (+ link cleaning, auto-clear) |
| Keyboard launcher with Mac commands, sums and units | Rare | ✓ Command Bar |
| Text and QR codes from the screen, on device | Rare | ✓ |
| Run Claude, GPT, Gemini and Antigravity, with approvals in the notch and scheduled agents | Rare | ✓ Agent Hub |
| A local gateway for all your AI providers, with fallback, limits and usage | Rare | ✓ LLM Gateway |
| AI plan usage and limits, without an API key | Rare | ✓ Claude Code and Codex |
| Shell "command finished" notifications | Rare | ✓ zsh, bash, fish |
| Ports / dev servers / SSH | Rare | ✓ |
| Scriptable (CLI, URL scheme, Unix socket) | Rare | ✓ |
| Battery-friendly | Varies | Event-driven; monitors run only while their tab is open |

## Install

1. Download **`SkyDock-<version>.dmg`** from the
   [latest release](https://github.com/karimmattar/SkyDock/releases/latest)
   ([what's new](CHANGELOG.md)). Builds of unreleased changes are under **Actions → CI → a green
   run → Artifacts → `SkyDock-app`**.
2. Open the DMG and drag **SkyDock** into **Applications**.
3. Open SkyDock. This build is not notarized by Apple, so macOS asks for confirmation the
   first time:
   - **macOS 15 Sequoia and later:** open it once, click **Done**, then go to **System Settings → Privacy &
     Security**, scroll down and click **Open Anyway**.
   - **macOS 13–14:** right-click (or Control-click) the app in Finder → **Open** → **Open**.
   - Or, in Terminal: `xattr -dr com.apple.quarantine "/Applications/SkyDock.app"`
4. Follow the short welcome tour: choose what SkyDock does, allow only the permissions those
   choices need (every one is optional), and have SkyDock start with your Mac. Step by step, with pictures: [Getting started](docs/getting-started.md).

Want to be sure the download is genuine? Every release is built by CI from a tagged commit
on `main` and carries a signed provenance attestation:
`gh attestation verify SkyDock-<version>.dmg --repo karimmattar/SkyDock` (see [SECURITY.md](SECURITY.md)).

SkyDock lives in the menu bar (the island glyph) and has no Dock icon. Opening the app again
from Finder or Spotlight shows Settings.

> **Updating:** replace the app in Applications. Each free build counts as a new app to macOS,
> so after an update it may ask you to allow SkyDock's permissions again (Accessibility, Camera,
> Calendars and the others you use). Allow them in **Settings → Privacy & Data**.

## Using it

New to SkyDock? The **[User Guide](docs/README.md)** walks through every feature, with pictures:
what it's for, how to turn it on, and which permission it needs, if any.

- **Hover** the notch to open (or click, if you turned *Open on hover* off). The island closes
  when the pointer leaves; 📌 keeps it open.
- <kbd>⌃⌥Space</kbd> toggles the island, <kbd>⌃⌥V</kbd> opens clipboard history. Both can be changed in
  Settings → Shortcuts. After opening it with the shortcut, or once you click in it, <kbd>⌘1</kbd>…<kbd>⌘9</kbd>
  switch tabs and <kbd>Esc</kbd> closes.
- **Drag files** toward the notch: the shelf opens with a drop zone and an AirDrop zone.
- When several live activities run at once, the most important one is shown, with a dot
  meaning there's more. Hover a live activity for details; click it to jump to its tab.

## Command-line tool

Install it from **Settings → General → Command-line tool**. This links
`/usr/local/bin/skydock`, or `~/.local/bin/skydock` without admin rights.

```sh
skydock notify "Deploy finished" --body "api v2.3.1 is live" --style success --sound
skydock run -- npm test                 # live activity while it runs, ✓/✗ banner after
skydock progress build 40 --title "Building"
skydock done build                      # or: skydock done build --failed
skydock timer 25m "Deep work"           # skydock pomodoro · skydock timer stop
skydock awake 2h                        # on | off | toggle | <duration>
skydock shelf ./dist/*.dmg              # put files on the shelf
skydock open agents                     # home shelf clipboard dev agents timer system actions notes mirror
skydock bar "10 km to mi"               # open the Command Bar, optionally with a search
skydock usage --days 7                  # Claude Code and Codex tokens, API value and limits (--json)
skydock status
```

With the [Agent Hub](docs/agent-hub.md) on:

```sh
skydock chat new claude "Why is the checkout test flaky?" --folder ~/Projects/shop --wait
skydock chat list                       # chat send | show | wait | fork | resume | cancel | delete
skydock chat model <id> sonnet          # switch a chat's model (without one: list them)
skydock chat new gateway "Explain this regex" --model skydock/auto   # a chat with no folder, via the gateway
skydock gateway on                      # gateway: add | key | route | limits | token | usage 7d
skydock approvals                       # skydock approve <id> [--session] · skydock deny <id>
skydock automation run "Nightly review" --input "Focus on payments"
skydock providers --check               # which agents are installed and signed in
skydock providers install all           # install or update the agents SkyDock manages
skydock mcp                             # SkyDock's MCP tools over stdio, for other apps
skydock daemon status                   # the agent service: start | stop | restart
```

The same commands work as URLs, for Shortcuts, Raycast/Alfred or a browser:

```
skydock://notify?title=Backup%20done&style=success
skydock://timer?duration=10m&label=Tea
skydock://awake/on?minutes=90
skydock://open/clipboard
skydock://commandbar
```

### Notify when long commands finish

```sh
# zsh (~/.zshrc)
eval "$(skydock shell-init zsh)"
# bash (~/.bashrc)
eval "$(skydock shell-init bash)"
# fish (~/.config/fish/config.fish)
skydock shell-init fish | source
```

Change the threshold with `SKYDOCK_MIN_SECONDS` (default 10). By default nothing is shown
while the terminal that ran the command is in front.

### Agents in the Agent Hub

| Agent | How SkyDock gets it |
|---|---|
| Claude (Claude Code) | Installed by SkyDock from npm (`@agentclientprotocol/claude-agent-acp`) |
| GPT (Codex) | Installed by SkyDock from npm (`@agentclientprotocol/codex-acp`) |
| Gemini (Gemini CLI) | Installed by SkyDock from npm (`@google/gemini-cli`); needs a Gemini API key |
| Antigravity | Google's installer: `curl -fsSL https://antigravity.google/cli/install.sh \| bash`, then `agy` to sign in |

SkyDock installs the versions in `Resources/Adapters/*/package-lock.json` with
`npm ci --ignore-scripts`, so every package is checked against its lockfile hash and none runs
an install script. It uses your Node.js 22 or later, or downloads a pinned Node.js release from
nodejs.org and checks its SHA-256. Agents in `~/.skydock/bin` take precedence. Switch off
**Install and update agents for me** in Settings → AI → Agents, or run
`skydock providers auto-install off`, to install only on request.

Running Claude Code, Codex or Gemini CLI in a terminal instead? Turn on **Settings → AI → Agents →
Terminal** and the notch shows when each one is working, needs you, or finishes. Each
switch adds a small hook to that agent's settings file and keeps the rest of the file.
[Guide →](docs/ai-agents.md)

## Privacy & security

- **No accounts, no analytics, no network** except an optional once-a-day update check against
  GitHub releases, and album art for what's playing in Spotify, which comes from Spotify. With
  the Agent Hub on, SkyDock also downloads the agents it manages from npm, and Node.js from
  nodejs.org if needed, and the agents talk to their own providers.
- Clipboard history, shelf, notes and Agent Hub chats live in `~/Library/Application Support/SkyDock`
  (mode 0700, files 0600), so other accounts on the Mac can't read them. Apps you run can, as with
  any file in your Library. Concealed and transient pasteboard types (password managers) are never
  stored; secrets copied from apps that don't mark them are, so pause recording for those.
- The control socket is only accessible to your user (0600, in a 0700 folder), every
  connection's peer UID is verified, at most a few requests are served at once,
  and at most 200 a second.
- `skydock://` links can be opened by any web page, so they can only show a banner or a live
  activity, start a timer or Keep Awake (for up to a day), open or close the island, a tab
  (except Mirror, which turns the camera on) or the Command Bar (never with text typed in). They
  can't use icons from files or other apps, "Open" buttons, sounds or haptics, and nothing that
  adds files or removes data has a link.
- Importing settings that add Quick Actions (which can run shell commands) asks first and
  lists every new action.
- The update check only ever links to this repository's releases, and ignores drafts and
  prereleases.
- The Agent Hub runs in `skydockd`, a LaunchAgent with your account's rights. It listens on a
  Unix socket in `~/.skydock` (0600, in a 0700 folder, peer UID checked); its MCP endpoint
  answers only on 127.0.0.1 and only with a bearer token. API keys live in the Keychain and are
  given to an agent as environment variables only when it starts. Unattended automations get
  read-only, allowlist or ask-me policies, a time limit, and their own git worktree.
- The LLM Gateway listens on 127.0.0.1 only and every request needs its key; requests go
  straight to the provider you chose, with your key. For each request it keeps when it ran, the
  model, who answered, tokens and cost for 35 days, never what was said.
- Found a vulnerability? Please report it privately: see [SECURITY.md](SECURITY.md).
- **Settings → Privacy & Data** shows everything SkyDock keeps and everything it added to your Mac,
  and removes all of it in one step (see [Uninstalling](#uninstalling)).
- Media information on macOS 15.4+ comes through a small helper library hosted by the system
  `/usr/bin/perl`, the only way left to read system-wide Now Playing data. It reads playback
  state and sends play/pause/skip/seek commands, nothing else. Source: `Sources/SkyDockMediaBridge`.
- Screen tools capture only the area you select, run text and barcode recognition on the Mac
  (Vision), and delete the capture immediately. AI usage is read from the agents' local logs,
  incrementally, and never leaves the Mac.
- Every permission is optional, and **Settings → Privacy & Data** shows which of your features
  use each one, and flags permissions nothing uses any more:

| Permission | Unlocks |
|---|---|
| Calendars / Reminders | Upcoming meetings with Join buttons; reminders due today |
| Accessibility | Replacing the system volume/brightness HUD; paste-on-select and plain-text paste |
| Camera | The Mirror tab (camera on only while the tab is open) |
| Screen Recording | Copy Text from Screen and Scan QR Code (only the area you select, only when you ask) |
| Automation | Toggle Dark Mode and Empty Trash; Music/Spotify control fallback |

## Uninstalling

**Uninstall…** in **Settings → Privacy & Data** removes everything SkyDock stored on or added to
your Mac and moves the app to the Trash. You see exactly what will go before anything is
touched, then each step as it runs:

- Clipboard history, shelf, notes, Agent Hub chats and settings (`~/Library/Application Support/SkyDock`
  and `~/Library/Preferences/app.skydock.SkyDock.plist`), caches, saved window positions and
  SkyDock's crash reports.
- Open at Login.
- The Agent Hub's background service, its worktrees, logs and installed agents in `~/.skydock`,
  and the API keys and tokens it kept in your Keychain.
- The `skydock` command link in `/usr/local/bin`, `/opt/homebrew/bin` or `~/.local/bin`.
- SkyDock's hooks in Claude Code, Codex and Gemini CLI settings, and their `.skydock-backup`
  copies. Your own hooks and settings stay.
- The `skydock shell-init` line in `~/.zshrc`, `~/.bashrc`, `~/.config/fish/config.fish` and
  similar files. A line that does more than load SkyDock is left alone and pointed out.
- Privacy permissions (Accessibility, Calendars, Camera and the rest).

The data is deleted right after SkyDock quits, so nothing it saves on the way out survives.
If a step needs an administrator (a link in `/usr/local/bin`, or a copy in `/Applications` that
another user installed), macOS asks for your password once.

**Erase…** on the same page does the same but keeps the app, and restarts it as if
newly installed.

From Terminal:

```sh
skydock uninstall            # opens the same confirmation in SkyDock
skydock uninstall --erase    # opens Erase All Data

# For scripts and device management, without asking:
"/Applications/SkyDock.app/Contents/MacOS/SkyDock" --uninstall         # list what would go
"/Applications/SkyDock.app/Contents/MacOS/SkyDock" --uninstall --yes   # remove it all
```

Already dragged the app to the Trash? Install it again and uninstall from Settings: it finds
everything the earlier copy left behind.

## Build from source

Requires Xcode 16 or later on macOS 14.5 or later (the tests use Swift Testing). Releases use
Xcode 26 for the macOS 26 look; the app runs on macOS 13 or later. See
[CONTRIBUTING.md](CONTRIBUTING.md#getting-set-up) for building with only the Command Line Tools.

```sh
git clone https://github.com/karimmattar/SkyDock.git && cd SkyDock
swift test                       # core library tests (also run on Linux in CI)
swift build && scripts/smoke-agent-service.sh .build/debug/skydockd .build/debug/skydock
scripts/build-app.sh             # dist/SkyDock.app + DMG + ZIP, universal arm64/x86_64
open "dist/SkyDock.app"
```

`ARCHS=arm64 scripts/build-app.sh` builds a single architecture. For a signed and notarized
build, set `SIGN_IDENTITY="Developer ID Application: …"` and `NOTARY_PROFILE=<notarytool profile>`.
See [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

## Releasing a new version

1. **Start the version.** `scripts/bump-version.sh 2.1.0` sets the version, raises the build
   number and adds a `## [2.1.0] - Unreleased` section to [CHANGELOG.md](CHANGELOG.md).
2. **Describe it.** Fill in that section as you work. Its text becomes the release notes.
3. **Date it.** When it's ready, replace `Unreleased` with the date (`2026-12-24`), check with
   `scripts/check-release.sh 2.1.0`, and merge the pull request into `main`.
4. **Tag it.** On the merged commit on `main`:
   ```sh
   git switch main && git pull --ff-only
   scripts/check-release.sh 2.1.0
   git tag -s v2.1.0 -m "SkyDock 2.1.0"      # -a instead of -s if you don't sign tags
   git push origin v2.1.0
   ```
5. **Approve it.** CI builds and tests on Linux, Apple silicon and Intel, then the release
   job waits for your approval (Actions → the run → **Review deployments**). It publishes
   the DMG, ZIP, checksums, a build provenance attestation and the Homebrew cask
   (`skydock.rb`). With the Developer ID secrets set, it signs and notarizes them first.
6. **Update Homebrew.** Copy `skydock.rb` from the release to `Casks/skydock.rb` in your tap
   repository (below), so `brew upgrade` finds the new version.

Release tags can't be moved or deleted once pushed, so a mistake means a new patch version.
The release job stops without publishing if the tagged commit isn't on `main`, the version
already has a release, the tag doesn't match the app's version, or the CHANGELOG section is
missing, still marked Unreleased, or has empty bullets. Installed copies find the new version
through the update check (Settings → About → Check Now).

### Signing and notarization

Without an Apple Developer account, releases are ad-hoc signed: they work, but macOS asks people
to confirm the first launch in System Settings, and permissions may need granting again after an
update. With a Developer ID certificate the release job signs the app with hardened runtime and
has Apple notarize it, so it opens like any App Store app. Add five secrets to the `release`
environment (only the approved release job can read them):

```sh
# Developer ID Application certificate and private key, exported from Keychain Access as .p12
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERTIFICATE --env release
gh secret set DEVELOPER_ID_CERTIFICATE_PASSWORD --env release   # the .p12 export password
gh secret set NOTARY_APPLE_ID --env release     # the Apple Account of the developer team
gh secret set NOTARY_TEAM_ID --env release      # 10-character Team ID (developer.apple.com → Membership)
gh secret set NOTARY_PASSWORD --env release     # an app-specific password from account.apple.com
```

The job re-signs the very app the smoke tests ran (nothing is rebuilt), notarizes the DMG,
staples the ticket to the DMG and the app, and checks the result with `spctl` before
publishing. To build a signed copy on your own Mac instead:
`SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=<notarytool profile> scripts/build-app.sh`.

### Homebrew

Each release carries a ready-made cask, `skydock.rb` (written by `scripts/make-cask.sh`).
Publish it once from a tap repository named `homebrew-tap`:

```sh
gh repo create homebrew-tap --public --description "Homebrew casks for SkyDock"
git clone https://github.com/<you>/homebrew-tap && cd homebrew-tap && mkdir Casks
gh release download v2.0.0 --repo <you>/SkyDock --pattern skydock.rb --dir Casks
git add Casks && git commit -m "skydock 2.0.0" && git push
```

People then install and update with `brew install --cask <you>/tap/skydock` and `brew upgrade`.
The cask also links the `skydock` command, stops the Agent Hub's background service on
`brew uninstall`, and removes SkyDock's files (including `~/.skydock`) on `brew uninstall --zap`.
API keys the Agent Hub saved in the Keychain are removed by SkyDock's own uninstaller, which a
cask can't run for you.
Builds that aren't notarized show a short note about the first launch.

### Repository protection

The rules for `main` and release tags are kept in [`.github/rulesets`](.github/rulesets).
After creating the repository on GitHub and pushing `main`, apply them (and the merge,
Actions, environment and security settings) once with the GitHub CLI as an admin:

```sh
scripts/setup-github.sh            # or: scripts/setup-github.sh owner/repo
```

| Rule | Effect |
|---|---|
| main: pull requests with passing CI | No direct pushes, force pushes or deletion; linear history; CI on Linux, Apple silicon and Intel must pass on an up-to-date branch. Applies to admins too. |
| main: code owner review | One approving review from a code owner ([CODEOWNERS](.github/CODEOWNERS)), re-requested after new pushes. Admins may merge their own pull requests (still with passing CI). |
| Release tags: maintainers only | Only admins can create `v*` tags. |
| Release tags: immutable | Nobody can move or delete a `v*` tag. |
| `release` environment | Only `v*` tags can deploy, and a maintainer approves every release. |

```
Sources/
  SkyDockKit/          Platform-independent core: IPC protocol, Unix socket, agent hooks,
                       content classifier and text transforms, lsof/ssh parsers,
                       timers, notch geometry, activity scheduler, preferences, uninstaller
                       (unit-tested)
  SkyDockApp/          The app: notch windows, live activities, SwiftUI island and tabs, services
  SkyDockCLI/          The skydock command-line tool
  SkyDockKit/ControlPlane/  Agent Hub protocols, cross-platform: JSON-RPC, ACP, MCP, A2A, cron,
                       the daemon protocol, transcripts (unit-tested on Linux too)
  SkyDockDaemonCore/   The agent service's engine: SQLite store, ACP agent pool, MCP registry and
                       server, A2A client and server, automation scheduler and worktrees
  SkyDockDaemon/       skydockd, the LaunchAgent the app registers (Resources/app.skydock.daemon.plist)
  SkyDockMediaBridge/  Objective-C helper library for Now Playing (macOS 15.4+)
scripts/build-app.sh   Universal bundle, signing, DMG (with Finder layout)/ZIP, checksums
scripts/smoke-agent-service.sh  Drives skydockd end to end with its built-in test agent (CI)
scripts/update-adapters.sh  Pins new versions of the agents SkyDock installs (Resources/Adapters)
scripts/bump-version.sh  Starts a new version (version, build number, CHANGELOG section)
scripts/check-release.sh Checks a version is ready to tag and prints its release notes
scripts/make-cask.sh   Writes the Homebrew cask for a release
scripts/setup-github.sh  Applies the rulesets and repository settings on GitHub
scripts/brand/         Renders the icon, glyph, banners and DMG background from code
Brand/                 Logo, icon and banner files plus the brand guide
docs/                  The User Guide (one page per feature), its pictures and the demo video
docs/DesignSystem.md   Type, color, spacing, motion and accessibility rules for the UI
scripts/docs/          Rebuilds the guide's pictures and the demo video from SkyDock's own renders
scripts/record-demo.sh Plays a 30-second tour of the real app, for your own screen recording
.github/workflows/     CI: Linux tests, universal build, smoke tests on Apple silicon and Intel,
                       UI snapshots, attested (and, with the secrets, notarized) releases; CodeQL
.github/rulesets/      Branch and tag protection for main and v* tags
```

To refresh the User Guide's pictures and the demo video after a UI change:

```sh
"dist/SkyDock.app/Contents/MacOS/SkyDock" --render-showcase /tmp/showcase
python3 scripts/docs/make-media.py all /tmp/showcase   # needs Pillow and Xcode's command line tools; no ffmpeg
```

Every CI run renders the island in each state with demo data (`SkyDock --render-snapshots <dir>`),
launches the app on both architectures and drives it through the CLI, then uninstalls it and
checks that nothing is left behind.

## Troubleshooting

| Problem | Fix |
|---|---|
| "SkyDock can't be opened" | See step 3 of [Install](#install). |
| Nothing shows for media | Play something, then check Settings → Features → Now Playing & Calendar. On macOS 15.4+ media comes from the bridge: `/usr/bin/perl "/Applications/SkyDock.app/Contents/Resources/media-bridge.pl" "/Applications/SkyDock.app/Contents/Frameworks/libSkyDockMediaBridge.dylib" test` should print what's playing. |
| Island hidden | It hides while an app is full screen (Settings → Island). The shortcut always opens it. |
| `skydock: SkyDock is not running` | Start the app. The CLI exits with code 69 so scripts can detect it. |
| Agent Hub: "the agent service isn't running" | Settings → AI → Agents → Restart, or `skydock daemon restart`. Its log is `~/.skydock/logs/skydockd.log`. |
| Agent Hub: an agent isn't found | `skydock providers install all`, or `skydock providers --check` for one you installed. SkyDock reads `PATH` from your login shell; `~/.skydock/bin` comes first. |
| Agent Hub: an install failed | `skydock providers install <agent> --force`. Details are in `~/.skydock/logs/adapters.log`. |
| Gemini: "This client is no longer supported" | Save a Gemini API key (`skydock providers key gemini`), or use Antigravity with your Google account. |
| Volume keys don't show SkyDock's HUD | "Replace the system HUD" needs Accessibility. Re-enable it after updating the app. |
| Uninstall says a step needs you | The note under the step says what's left, for example removing SkyDock from System Settings → Privacy & Security → Accessibility. Everything else is still removed. |

## License

MIT. Free forever.
