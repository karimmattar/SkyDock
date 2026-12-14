# Changelog

All notable changes to SkyDock are listed here. Versions follow [Semantic Versioning](https://semver.org).

## [1.1.0] - Unreleased

A faster way to get things done, a clear view of what your AI agents cost, and more privacy
for everything you copy.

### Added
- **Command Bar** (⌃⌥K): open apps and tabs, run Mac commands (Lock Screen, Sleep Displays,
  Dark Mode, Empty Trash, Eject All Disks, hide desktop icons, show hidden files, quit apps,
  mute the microphone, switch the sound output), find clipboard items, and get instant sums and
  unit conversions. Type `timer 10m tea` or `awake 2h` to start one. Recently used commands come
  first; commands that can't be undone ask twice.
- **Screen tools:** copy text from any part of the screen, scan QR codes and barcodes, and pick
  a colour. Recognition runs on your Mac; the capture is deleted straight away. Also a new row
  of one-click Mac tools at the top of the Actions tab.
- **AI usage and limits** in the Agents tab: today's tokens and their value at API prices, a
  7-day chart, Claude's 5-hour window and Codex's 5-hour and weekly limits, with a banner at
  90%. Read from the agents' own logs on your Mac: no sign-in, no API key. In Terminal:
  `skydock usage` (`--days`, `--json`).
- **Clipboard privacy:** remove tracking tags (`utm_`, `fbclid`, `gclid` and more) from copied
  links, clear the clipboard after 1–60 minutes or when the screen locks, and a Remove
  Tracking tool for links already in your history.
- **Paste as plain text** (⌃⌥⇧V, off until you switch it on).
- **Mac health alerts:** a banner when memory runs low, the Mac runs hot or the disk is
  nearly full.
- **Permissions page:** each permission now lists the features that use it, and flags one that
  nothing you use needs any more. Screen Recording joins the list for the screen tools.
- `skydock bar [search]` and `skydock://commandbar` open the Command Bar. Links can't type
  into it.
- Releases can be signed with a Developer ID and notarized by Apple automatically, and each
  release includes a Homebrew cask.

### Changed
- Sleep Display, Dark Mode and Color Meter are now built-in tools, so new installs start with
  fewer Quick Actions. Actions you already have are kept.
- Clipboard history pauses while the screen is locked.

### Fixed
- When SkyDock turned down a request from the `skydock` command (for example one that was
  too large), the command could report a broken connection instead of SkyDock's answer.
- Building SkyDock from source works with newer Swift versions, which keep every processor
  type's build in one folder.
- Brightness changes show in the notch without any permission, just like volume. Before, they
  showed only with **Replace the system HUD** turned on.
- The Codex switch turns on even when Codex already sends its updates to another app. SkyDock
  passes every update on to that app, and puts Codex's setting back when you switch it off.
- Gemini CLI hooks work. SkyDock now switches Gemini's hooks on and gives them time to run.
  Hooks set up with SkyDock 1.0 are fixed the first time you open 1.1.

## [1.0.0] - 2026-12-09

The first public release. SkyDock turns the MacBook notch into a live island: activities
around the camera while it's closed, and a ten-tab dock when you hover it or press ⌃⌥Space.
It's free and open source, and one universal app runs natively on Apple silicon and Intel
Macs with macOS 13 Ventura or later.

### For everyone
- **Now Playing:** artwork, scrubber and controls for Music, Spotify, browsers and any app
  that reports Now Playing, including on macOS 15.4 and later. Live audio bars by the notch.
- **File Shelf:** drop files on the notch, drag them out into any app. AirDrop zone,
  compress, copy, Quick Look thumbnails, and *Add to Shelf* for finished downloads.
- **Clipboard history:** search, pin, images and files. Passwords and other concealed items
  are never stored.
- **Calendar & Reminders:** next meetings with one-click Join (Zoom, Meet, Teams, Webex,
  FaceTime, Slack), a heads-up before they start, and reminders due today.
- **Timers:** presets, natural input (`90s`, `1h30m`), Pomodoro and a stopwatch with laps.
- **Battery and HUD:** charging and low-battery activities, and a volume/brightness HUD in
  the notch, optionally replacing the system one.
- **Quick Actions, Notes and Mirror:** launch apps, folders, URLs, Shortcuts or shell
  commands; a self-saving scratchpad; a camera check before calls.

### For developers and engineers
- **AI coding agents:** live status for Claude Code, Codex CLI and Gemini CLI (working,
  needs you, done, error) with one-click hook install. Other agents work through
  `skydock agent-hook`. Hooks finish within 2 seconds and never block the agent.
- **Long-running commands:** `eval "$(skydock shell-init zsh)"` (also bash and fish) shows
  when a slow command finishes while you're in another app.
- **Ports and dev servers:** listening ports with their project folders, read straight from
  the kernel. Open, copy the URL or stop the process, with a warning when a server is
  exposed to the network.
- **Clipboard dev tools:** format and minify JSON, decode JWTs, Base64 and URLs, convert
  timestamps and colors, hash, change case.
- **SSH hosts** from `~/.ssh/config`, **Keep Awake**, and a **system monitor**.
- **`skydock` CLI and `skydock://` URL scheme:** `notify`, `run`, `progress`, `timer`,
  `awake`, `shelf`, `open`, `status`.

### Design and accessibility
- Follows Apple's Human Interface Guidelines ([docs/DesignSystem.md](https://github.com/karimmattar/SkyDock/blob/main/docs/DesignSystem.md)):
  macOS text styles, a 4-point spacing grid, continuous corners, system status colors, and
  Settings laid out like System Settings.
- Light and Dark Mode throughout, a "System" accent color that follows System Settings, and
  a welcome tour that explains every optional permission.
- Reduce Motion cross-fades instead of springing, Increase Contrast strengthens text and
  separators, and headers, tabs and badges are announced by VoiceOver.

### Customization
Tab order and visibility, island size, animation style, accent color, hover and close
delays, per-activity toggles, displays (built-in, main or all, with a virtual notch on
screens without one), hide in full screen, global shortcuts, quick actions, timer presets
and clipboard rules. Settings can be exported and imported as JSON.

### Privacy and security
- No accounts, no analytics, and no network access except an optional daily update check
  that only ever links to this repository's releases.
- Clipboard history, shelf and notes stay in `~/Library/Application Support/SkyDock`,
  readable only by you. The control socket only accepts your own user account.
- `skydock://` links, which any web page can open, are limited to harmless commands.
- Importing settings that add Quick Actions asks first and lists every new command.
- **Settings → Storage** shows everything SkyDock keeps and everything it added to your Mac.
  **Uninstall SkyDock…** removes all of it (hooks, shell setup, the `skydock` link,
  permissions) and moves the app to the Trash; **Erase All Data…** starts over.

### Help and documentation
- A [User Guide](https://github.com/karimmattar/SkyDock/blob/main/docs/README.md) with a page for every feature: what it's for, how to turn
  it on, and which permission it needs, if any. Pictures throughout.
- A 30-second tour video, made from SkyDock's own screens.

### Install
1. Download `SkyDock-1.0.0.dmg` below, open it and drag **SkyDock** into **Applications**.
2. This build is not notarized yet, so macOS asks once before opening it:
   - **macOS 15 and later:** open it, click **Done**, then **System Settings → Privacy &
     Security → Open Anyway**.
   - **macOS 13–14:** right-click the app → **Open** → **Open**.
   - Or: `xattr -dr com.apple.quarantine "/Applications/SkyDock.app"`
3. Every permission is optional, and the welcome tour can set SkyDock to launch at login.
   Step by step: [Getting started](https://github.com/karimmattar/SkyDock/blob/main/docs/getting-started.md).

### Known limitations
- The app is ad-hoc signed, not notarized. After an update, macOS may ask you to turn
  Accessibility back on (only needed for the HUD replacement and paste-on-select).

[1.1.0]: https://github.com/karimmattar/SkyDock/releases/tag/v1.1.0
[1.0.0]: https://github.com/karimmattar/SkyDock/releases/tag/v1.0.0
