# Changelog

All notable changes to SkyDock are listed here. Versions follow [Semantic Versioning](https://semver.org).

## [2.1.1] - 2026-12-17

Fixes and safeguards for 2.1: timers that keep time through sleep, Undo for clearing, clearer
permissions, and tighter rules for `skydock://` links.

### Added
- **Undo after clearing.** Clearing clipboard history or the Shelf shows a message with
  **Undo** for a few seconds.
- **Pick from clipboard history with the keyboard:** after ⌃⌥V, use ↑ and ↓ to choose an item
  and Return to use it.
- **SkyDock asks first** before **Reset to Defaults**, deleting a quick action, or restoring the
  default quick actions.
- **A message when something can't be saved.** If notes, the Shelf or clipboard history can't be
  written to disk (for example when the disk is full), SkyDock says so instead of failing
  silently, and keeps trying.
- **VoiceOver reads out messages** as they appear in the island, and every switch, stepper,
  slider and menu in Settings now has a name.

### Changed
- **A permission you turned down now shows Open System Settings** in place of an **Allow…** button
  that couldn't ask again. This covers Settings → Permissions, the welcome tour and the Calendar
  card on Home.
- **Easier-to-read small text** in the island (times, counts and details) with higher contrast.
- What an agent needs from you, and long track titles, now get two lines instead of being cut
  off.
- **Clearer privacy wording:** your data is kept from other accounts on the Mac, and album art
  for Spotify comes from Spotify. The docs also explain that macOS may ask for permissions again
  after an update.

### Fixed
- **Timers, Keep Awake and Clear the clipboard after… now keep time across sleep.** Before, time
  the Mac spent asleep didn't count, so they could end late.
- **Meeting alerts:** each meeting of a repeating series gets its own alert, alerts are checked
  again when the Mac wakes, and SkyDock does less work in the background while it waits.
- **Quick Actions that start something in the background no longer leave SkyDock waiting.** When
  a command times out, everything it started is stopped too.
- **A failed update check is tried again later**, instead of waiting a day.
- The camera no longer turns on if you leave the Mirror tab before allowing camera access.
- Settings imported from a file are brought into the allowed ranges, very long timer durations
  are refused, and a malformed version number can no longer crash SkyDock.
- A rare timing issue in the System monitor's process list.
- The island does less work as you move the pointer around the screen.

### Security
- **SkyDock is now built with the hardened runtime**, so other programs can't load their code
  into SkyDock to use the permissions you gave it.
- **`skydock://` links are more limited.** A link can't play sounds or haptics, open the Mirror
  tab, or keep the Mac awake for more than a day. It can use only a small set of icons. Agent
  status from a link carries no project folder and can't change a session your hooks reported.
  Text from a link loses control and text-direction characters, and a Command Bar opened by a
  link needs a key press or click before Return does anything.
- **Show folder** and **Open in editor** on an agent session open only a real project folder.

## [2.1.0] - 2026-12-17

Safer, more predictable clipboard history and uninstall.

### Added
- **Clipboard storage limits** in **Settings → Clipboard → Storage**: a total size (500 MB by
  default, pinned items included), a pinned-item limit (50), and **Delete items after 30 days**
  (on for new installs, off after updating so nothing you have is deleted). Choose what happens
  at a limit: delete the oldest items, or keep everything and show a message. Pinned items are
  never deleted to make room.

### Changed
- **Pausing clipboard recording now lasts until you resume it**, even across restarts.
- **Clearer privacy wording:** SkyDock skips passwords that password managers mark as secret and
  apps you exclude. It can't recognise a password copied from an app that doesn't mark it, and
  the docs and Settings now say so.
- Copied images in formats other than PNG and TIFF (JPEG, HEIC…) are converted off the main
  thread instead of through an extra conversion on it.

### Fixed
- **Clipboard changes made just before quitting could be lost:** history was saved in the
  background and the app could exit before the save finished. Saves now run one at a time, in
  order, and quitting waits for the last one.
- Uninstalling no longer writes clipboard history back to disk on its way out.
- **Uninstall cleanup hardening:** the cleanup that runs after SkyDock quits uses a fixed system
  `PATH`, calls its tools by full path and gets only a minimal environment. It refuses paths
  that go through a symbolic link folder, and checks again just before deleting each one.
- **Agent hooks never overwrite a change you just made:** `skydock install-hooks` writes a
  config only if it hasn't changed since it was read, and doesn't write at all if the first
  backup (`.skydock-backup`) can't be made.
- **Uninstalling finds hooks in a custom folder:** hooks installed where `CLAUDE_CONFIG_DIR` or
  `CODEX_HOME` pointed are recorded, so the app removes them too, although it doesn't see those
  variables. An empty variable now counts as unset everywhere, as in the agents.

### Security
- `skydock://` links that give the same parameter twice with different values are refused
  instead of one value winning silently.
- The control socket serves at most 200 requests a second; past that, clients are told it is
  busy. Requests carry a protocol version, and the app refuses one newer than it understands.
- Every build is checked before packaging: both architectures in every executable, valid
  signatures, no entitlements beyond `Resources/SkyDock.entitlements`, never `get-task-allow`,
  and the hardened runtime on Developer ID builds (`scripts/verify-app.sh`).

## [2.0.0] - 2026-12-15

A new look built for macOS 26, a faster way to get things done, a clear view of what your AI
agents cost, and more privacy for everything you copy.

### Added
- **A new welcome tour** in four short steps: where SkyDock lives, what it should do, the
  permissions your choices need, and launch at login with the shortcuts to remember. It asks
  only for the permissions your choices use, keeps the rest under **Other permissions** for
  later, and says where to approve launch at login if macOS asks.
- **Choose what SkyDock does:** start from Everything, Developer or Light, then switch any part
  on or off. A part you switch off doesn't run at all, so SkyDock stops the work behind it too,
  such as recording what you copy or watching your Downloads folder.
- **Command Bar** (⌃⌥K): open apps and tabs, run Mac commands (Lock Screen, Sleep Displays,
  Dark Mode, Empty Trash, Eject All Disks, hide desktop icons, show hidden files, quit apps,
  mute the microphone, switch the sound output), find clipboard items, and get instant sums and
  unit conversions. Type `timer 10m tea` or `awake 2h` to start one. Recently used commands come
  first; commands that can't be undone ask twice.
- **Screen tools:** copy text from any part of the screen, scan QR codes and barcodes, and pick
  a color. Recognition runs on your Mac; the capture is deleted straight away. Also a new row
  of one-click Mac tools at the top of the Actions tab.
- **AI usage and limits** in the Agents tab: today's tokens and their value at API prices, a
  7-day chart, Claude's 5-hour window and Codex's 5-hour and weekly limits, with a banner at
  90%. Read from the agents' own logs on your Mac: no sign-in, no API key. In Terminal:
  `skydock usage` (`--days`, `--json`).
- **Clipboard privacy:** remove tracking tags (`utm_`, `fbclid`, `gclid` and more) from copied
  links, clear the clipboard after 1, 5 or 15 minutes or an hour, or when the screen locks, and a Remove
  Tracking tool for links already in your history.
- **Paste as plain text** (⌃⌥⇧V, off until you switch it on).
- **Mac health alerts:** a banner when memory runs low, the Mac runs hot or the disk is
  nearly full.
- **Permissions page:** each permission lists the features that use it, and flags one that
  nothing you use needs any more. Screen Recording joins the list for the screen tools.
- `skydock bar [search]` and `skydock://commandbar` open the Command Bar. Links can't type
  into it.
- Releases can be signed with a Developer ID and notarized by Apple automatically, and each
  release includes a Homebrew cask.

### Changed
- **Liquid Glass on macOS 26.** Settings, the welcome tour and the Command Bar now use macOS
  26's design: the floating glass sidebar, glass buttons and bars, and the system's new
  sections, switches and buttons throughout Settings. The island stays black, as part of the
  notch. On macOS 13–15, SkyDock keeps its familiar look.
- **A cleaner island.** Smoother corners that blend into the notch, cards with even spacing
  and matching corners, round tab buttons that match the tool buttons, with the open tab easy
  to spot, and rounded buttons throughout. A tighter shadow no longer leaves a dark halo
  around the island on dark wallpapers. The tabs sit evenly on both sides of the camera,
  and the Settings gear is gone from the tab bar: open Settings from the menu bar icon, the
  Command Bar or ⌘,. Every tab now fills the island: larger album art on Home, more processes
  in System, full-size tiles in Actions, and no more cut-off rows in Dev or cut-off battery
  details.
- **Every part has its own color.** Home is pink, the Shelf blue, the Clipboard teal, Developer
  tools mint, AI agents violet, Timers orange, System purple, Quick Actions cyan, Notes brown and
  Mirror indigo: in the island, its alerts, the Command Bar, Settings and the tour. Keep Awake
  takes Developer tools' mint and opens that tab. Red, yellow and green are kept for errors,
  warnings and success, so warnings (an agent that needs you, a port open to your network)
  are now yellow rather than orange. The accent color and album-art settings are gone; Now
  Playing always takes the album art's colors.
- **AI agents look like themselves.** In the violet Agents tab, Claude Code, Codex, Gemini CLI
  and Cursor appear in their own colors, with the real app icon when the maker's Mac app
  (Claude, Codex or ChatGPT, Gemini, or Cursor) is installed.
- The tour and Settings share one **Allow…** button for each permission. Once a permission is
  on, it shows a green checkmark and **Allowed**. Status updates as soon as you come back to
  SkyDock, so the Refresh button is gone.
- The Sleep Display, Dark Mode and Color Meter quick actions are now the built-in **Sleep
  Displays**, **Toggle Dark Mode** and **Pick a Color** tools, so new installs start with fewer
  Quick Actions. Actions you already have are kept.
- Switching off a live activity, or the part of SkyDock it belongs to, also stops its alerts
  and sounds. A part you switch off stops its background work right away: Now Playing, the
  port scan for new dev servers and the HUD's key interception included.
- Clipboard history pauses while the screen is locked.

### Fixed
- After an update, Accessibility, Screen Recording and Automation could stay switched on in
  System Settings yet not work, and SkyDock couldn't ask again. On the first launch after an
  update, SkyDock now clears its own entries that no longer work, so **Allow…** brings back the
  macOS prompt.
- Brightness changes show in the notch without any permission, just like volume. Before, they
  showed only with **Replace the system HUD** turned on.
- The Codex switch turns on even when Codex already sends its updates to another app. SkyDock
  passes every update on to that app, and puts Codex's setting back when you switch it off.
- Gemini CLI hooks work. SkyDock now switches Gemini's hooks on and gives them time to run.
  Hooks set up with SkyDock 1.0 are fixed the first time you open 2.0.
- When SkyDock turned down a request from the `skydock` command (for example one that was
  too large), the command could report a broken connection instead of SkyDock's answer.
- Building SkyDock from source works with newer Swift versions, which keep every processor
  type's build in one folder.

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

[2.1.1]: https://github.com/karimmattar/SkyDock/releases/tag/v2.1.1
[2.1.0]: https://github.com/karimmattar/SkyDock/releases/tag/v2.1.0
[2.0.0]: https://github.com/karimmattar/SkyDock/releases/tag/v2.0.0
[1.0.0]: https://github.com/karimmattar/SkyDock/releases/tag/v1.0.0
