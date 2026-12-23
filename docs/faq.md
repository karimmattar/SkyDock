# FAQ and troubleshooting

## About SkyDock

**Is SkyDock really free?**
Yes. It's free and open source, with no ads, no subscriptions and no account.

**Which Macs does it work on?**
Any Mac with macOS 13 Ventura or later, with Apple silicon or Intel. Macs and external
displays without a notch get a virtual one at the top center of the screen.

**Will it slow my Mac down or drain the battery?**
Very little. SkyDock mostly waits for macOS to tell it that something changed, and heavier
features, like the System monitor and the port list, only measure while their tab is open.

**Is my data private?**
Yes. Everything stays on your Mac, out of reach of other accounts on it. On its own, SkyDock
only sends an optional check for new versions, and fetches album art when Spotify is playing.
When you use the Agent Hub, the agents you start talk to their own AI providers, just as they do
in Terminal, and SkyDock downloads the agents it installs for you. [More about privacy →](privacy.md)

## Installing and opening

**macOS says SkyDock "can't be opened" or "Not Opened".**
This free build isn't notarized by Apple, so macOS asks you to confirm once. Follow
[Open SkyDock for the first time](getting-started.md#2-open-skydock-for-the-first-time).

If **Open Anyway** doesn't appear, run this in Terminal, then open SkyDock again:

```sh
xattr -dr com.apple.quarantine /Applications/SkyDock.app
```

**How do I make SkyDock start when I log in?**
**Settings → General → Launch SkyDock at login**, or turn on **Launch SkyDock at login** on the
last step of the welcome tour. [All the ways →](getting-started.md#4-launch-skydock-at-login)

**I hid the menu bar icon. How do I get to Settings?**
Open SkyDock again from Applications or Spotlight and Settings appears. You can also search
the Command Bar for **SkyDock Settings**. Turn the icon back on in **Settings → General**.

**How do I quit SkyDock?**
Menu bar icon → **Quit SkyDock**. If you hid the icon, turn it back on first (see above).

## The island

**I don't see the island.**
- Is an app full screen? The island hides then. Press <kbd>⌃⌥Space</kbd> to open it anyway.
- On an external display, or a Mac without a notch, the island is invisible until you move the
  pointer to the top center of the screen. Want it always there? Choose **Always visible** in
  **Settings → Island → Displays**.
- On another screen? Check **Show the island on** in **Settings → Island → Displays**.

**It opens when I don't want it to.**
Raise the **Hover delay** in **Settings → Island**, or turn off **Open on hover** and
click the notch instead.

**<kbd>⌘1</kbd>…<kbd>⌘9</kbd> don't switch tabs.**
Tab shortcuts work when you open the island with <kbd>⌃⌥Space</kbd>, or after you click in it.
When you open it by hovering, your other app keeps the keyboard until you click.

**My shortcut doesn't do anything.**
Another app may already use that combination. Pick a different one in **Settings →
Shortcuts**. It must include <kbd>⌘</kbd>, <kbd>⌥</kbd> or <kbd>⌃</kbd>.

## Features

**Nothing shows for my music.**
Play something first, then check that **Now Playing & Calendar** is on in **Settings →
Features**. Still nothing? Quit SkyDock and open it again. On macOS 15.4 and later you can test the
part that reads what's playing; this should print it:

```sh
/usr/bin/perl "/Applications/SkyDock.app/Contents/Resources/media-bridge.pl" \
  "/Applications/SkyDock.app/Contents/Frameworks/libSkyDockMediaBridge.dylib" test
```

**My meetings don't appear.**
- Allow **Calendars** in **Settings → Privacy & Data**. On macOS 14 and later, choose **Full
  Access**.
- Make sure the calendar is added to the macOS **Calendar** app.
- All-day events aren't shown.

**There's no Join button on a meeting.**
SkyDock looks for a video link in the event's URL, location and notes. If the invitation only
has a phone number, there's nothing to join.

**The volume keys still show the macOS HUD.**
**Replace the system HUD** needs [Accessibility](permissions.md#accessibility-step-by-step).
Just updated SkyDock? Click **Allow…** next to Accessibility in **Settings → Privacy & Data** and
switch SkyDock on again ([why](permissions.md#switched-on-but-skydock-still-asks)).

**Clicking a clipboard item doesn't paste it.**
That's on purpose by default: the item is copied, ready for <kbd>⌘V</kbd>. To paste
automatically, turn on **Paste when selecting an item** and allow Accessibility.

**Where do I turn on terminal status for Claude Code, Codex or Gemini CLI?**
In **Settings → AI → Agents → Terminal**: one switch per agent. Each adds a small hook
to that agent's settings file and keeps everything else in it. Sessions then show on the
**Terminal** page of the Agents tab. [More →](ai-agents.md#follow-agents-in-your-terminal)

**Why is SkyDock downloading so much the first time I turn on the Agent Hub?**
It installs Claude Code, Codex and Gemini CLI, about 850 MB, and Node.js if your Mac needs it.
To install only when you click **Install**, switch off **Install and update agents for me** in
**Settings → AI → Agents**. [More →](agent-hub.md#skydock-installs-claude-codex-and-gemini-cli)

**Gemini says "This client is no longer supported".**
Google no longer offers Gemini CLI with a personal Google sign-in. Save a Gemini API key in
**Settings → AI → Agents**, or use Antigravity with your Google account.
[More →](agent-hub.md#install-antigravity)

**The usage panel is empty.**
It fills in once you've used Claude Code or Codex on this Mac: SkyDock reads the logs they keep
in `~/.claude/projects` and `~/.codex/sessions`. Keep Claude Code's files somewhere else? Run
`skydock usage` in Terminal: it follows your `CLAUDE_CONFIG_DIR` and `CODEX_HOME` settings.

**Is the dollar figure what I'm paying?**
No. It's what the same tokens would cost at public API prices. On a Pro, Max or ChatGPT plan
you pay your plan's price; the figure shows the value you're getting from it.

**The Agent Hub says an agent isn't installed, but it works in Terminal.**
SkyDock finds commands the way a new Terminal window does, from your shell's settings. Just
installed it? Click **Check** in **Settings → AI → Agents**: SkyDock reads your settings again.
Still missing? Make sure the command works in a *new* Terminal window, or put the adapter in
`~/.skydock/bin`. For Claude, GPT and Gemini, you can also click **Install** and let SkyDock
install its own copy. [More about the agents →](agent-hub.md#the-agents)

**Do my chats keep going when I quit SkyDock?**
Yes. They run in SkyDock's agent service, which carries on without the app. When macOS allows
SkyDock under **System Settings → General → Login Items**, the service also starts by itself
when you log in and comes back if it ever stops.

**Copy Text from Screen or Scan QR Code does nothing.**
Allow **Screen Recording** in **Settings → Privacy & Data**, then quit and reopen SkyDock, as macOS
asks. Text in very small or blurry pictures may not be readable.

**System Settings shows SkyDock switched on, but SkyDock asks again.**
This happens after an update: macOS sees the new copy of SkyDock as a different app. Click
**Allow…** and switch SkyDock on again. For Automation, use the action again and click
**Allow** when macOS asks. [More in Permissions](permissions.md#switched-on-but-skydock-still-asks).

**<kbd>⌃⌥K</kbd> doesn't open the Command Bar.**
Another app may use the same shortcut. Pick a different one in **Settings → Shortcuts**, or
open the bar from SkyDock's menu bar menu.

**I don't get "command finished" banners.**
- Check the line is in your shell's settings file ([how](automation.md#get-told-when-long-commands-finish)),
  then open a new terminal window.
- Banners only come for commands longer than 10 seconds, and only while you're in another app.

**`skydock: SkyDock is not running`.**
Open SkyDock first. Scripts can recognize this case by its exit code, 69.

## Removing SkyDock

**How do I uninstall SkyDock completely?**
In **Settings → Privacy & Data**, click **Uninstall…** next to **Uninstall SkyDock**. It removes
everything SkyDock stored and added, then moves it to the Trash. [Step by step →](privacy.md#uninstall-skydock)

## Still stuck?

[Report an issue](https://github.com/karimmattar/SkyDock/issues/new/choose), and tell us your
macOS version and what you expected to happen.

---

← [Privacy, data and uninstalling](privacy.md) · [User Guide](README.md)
