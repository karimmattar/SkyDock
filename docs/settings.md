# Settings

To open Settings, do any of these:
- Choose **Settings…** from the menu bar icon.
- Search the Command Bar for **SkyDock Settings**.
- Press <kbd>⌘,</kbd> after opening the island with <kbd>⌃⌥Space</kbd>.
- Open SkyDock again from Applications or Spotlight.

Changes apply immediately; there's nothing to save.

<p align="center"><img src="images/settings-general.png" width="680" alt="SkyDock Settings, General page"></p>

Settings has seven pages: **General**, **Island**, **Features**, **AI**, **Shortcuts**,
**Privacy & Data** and **About**.

## General

- **Startup**:
  - **Launch SkyDock at login**.
  - **Show menu bar icon**. If you hide it, open SkyDock from Applications to get back here.
- **Command-line tool**: install or remove `skydock` ([Automation](automation.md)).
- **Welcome**: open the welcome tour again.

## Island

<p align="center"><img src="images/settings-island.png" width="680" alt="SkyDock Settings, Island page"></p>

- **Look**: **Size when open** (Compact, Regular or Large), **Animation** (Bouncy, Smooth or
  Snappy) and **Drop shadow**.
- **Opening**: **Open on hover**, **Hover delay** (180 ms), **Close delay** (350 ms), **Open
  to** (the tab the island opens on) and **Remember the last tab**.
- **Tabs**: drag to reorder the tabs. A tab comes and goes with its feature, so to add or
  remove one, switch its feature on or off in **Features**. **Restore Default Order** resets
  the order only.
- **Displays**: which screen shows the island, how displays without a notch behave, and **Hide
  while an app is full screen**.
  [More about displays →](the-island.md#macs-without-a-notch-and-external-displays)
- **Banners and feedback**: banners from the `skydock` command and long shell commands, tasks
  and progress, **Banner duration**, **Haptic feedback** and **Sound effects**.

Every part of SkyDock has its own built-in color: its tab, buttons and alerts in the island,
and its icon in Settings and the tour, so you can tell at a glance what an alert is about.
Red, yellow and green are kept for errors, warnings and success. Switches and buttons in
Settings and the tour follow the accent color you chose in macOS (**System Settings →
Appearance**).

SkyDock Settings follows Light and Dark Mode. The island itself is always dark, like the notch.

<p align="center"><img src="images/settings-dark-mode.png" width="680" alt="SkyDock Settings in Dark Mode"></p>

## Features

<p align="center"><img src="images/settings-features.png" width="680" alt="SkyDock Settings, Features page: a switch for each feature"></p>

One switch for each feature, the same switches as in the welcome tour. A switch turns the whole
feature on or off: its tab, what it shows around the notch, and the work it does in the
background (recording the clipboard, watching Downloads, scanning ports…). A feature that's off
doesn't run at all, and its settings are kept for when you turn it back on. The island always
keeps at least one tab.

A new install starts with **Essentials**: Now Playing & Calendar, File Shelf, Clipboard
History, Timers & Focus, AI Agents, Volume & Brightness and Battery & Charging. That's five
tabs: Home, Shelf, Clipboard, Timer and Agents.

Click a feature to see its options. Each one ends with **In the island**: its tab and what it
shows around the notch, each with its own switch, for when you want a feature without its tab
(the clipboard keeps recording, and its shortcut still opens it) or without its alerts.

| Feature | Its options |
|---|---|
| Now Playing & Calendar | **Keep showing media while paused**, and **Announce meetings** a number of minutes before they start. |
| File Shelf | **Watch the Downloads folder**: progress for files arriving in Downloads, with Add to Shelf. |
| Clipboard History | History on or off, how many items to keep, skipping marked passwords, paste-on-select, storage limits, apps to never record from, and privacy. [More →](clipboard.md#settings) |
| Timers & Focus | Pomodoro lengths and your timer presets. [More →](timers.md#settings) |
| Quick Actions | Add, edit, reorder and remove actions. [More →](quick-actions.md) |
| Developer Tools | The shell line for "command finished" alerts, dev server announcements, system services in the port list, Keep Awake, and example commands. [More →](developer-tools.md) |
| AI Agents | A link to **AI** settings, and the Agents tab. |
| System Monitor | **System alerts**: low memory, a hot Mac or a nearly full disk. |
| Volume & Brightness | **Show volume changes**, **Show brightness changes** and **Replace the system HUD**. |
| Battery & Charging | **Low battery warning**: the level that sets it off. |

Notes and Mirror have no options: they're just their tabs.

<p align="center"><img src="images/settings-clipboard.png" width="680" alt="SkyDock Settings, Features, Clipboard History options"></p>

## AI

Everything AI is one page, with three parts in the picker at the top: **Agents**, **Models**
and **Tools**. Links elsewhere in SkyDock (the menu bar's usage line, Quick Ask, the Agents
window) open the right part.

### Agents

<p align="center"><img src="images/settings-agent-hub.png" width="680" alt="SkyDock Settings, AI page, Agents"></p>

- **Run agents from SkyDock**, and the agent service's status, with **Restart** and **Show Log**.
- **Agents**: whether Claude, GPT, Gemini and Antigravity are ready, **Check**, their API keys,
  and the **Default model** new chats and automations start with. Beside the agents SkyDock
  installs: the version, its progress, and **Install**, **Update** or **Try Again**.
- **Install and update agents for me**: on by default. Off, SkyDock installs an agent only when
  you click **Install**.
- **Approvals**: answering approval cards with keyboard shortcuts.
- **Sign In…** beside an agent that needs it, and, once an API key is saved, whether chats and
  automations sign in with your plan or the key.
- **Remote agents**, and sharing your automations with other agents over A2A.
- **Terminal**: one switch for each coding agent you run in a terminal or an editor (Claude
  Code, Codex, Gemini CLI and others). Each adds a small hook to that agent's settings, so the
  notch shows when it's working, needs you, or finishes. Running agents from SkyDock doesn't
  need these hooks. [More about AI coding agents →](ai-agents.md)
- **Notifications**: **Alert when an agent needs your input**, **Banner when an agent
  finishes** and **Play a sound**, for agents in a terminal and chats in SkyDock alike.
- **Usage & Limits**: the usage panel in the Agents tab, and the warning when a Codex limit is
  almost used up.

[More about running agents from SkyDock →](agent-hub.md)

### Models

<p align="center"><img src="images/settings-gateway.png" width="680" alt="SkyDock Settings, AI page, Models: providers and routes"></p>

- **Providers**: the model providers you have accounts with, or a local server such as Ollama.
  Add one from the list or any OpenAI-compatible address, its API key, **Choose Default
  Model…** (a searchable list, handy for OpenRouter's hundreds of models), **Refresh Models**,
  and **Edit…** for its models, limits, budgets and price. Switch one off to skip it. Quick Ask
  and chats with a model in the Agents window use these.
- **Routes**: named models such as `skydock/fast` and the models each one tries, in order.
- **Usage**: requests, tokens, cost and speed for 24 hours, 7 days or 30 days, per provider,
  and whether the menu bar shows today's cost.
- **Let other apps use these models**: off until you switch on **Share with apps on this
  Mac**. Then apps that speak the OpenAI API can use your providers through one address on
  this Mac: the **Base URL** and **API key** to copy, the **Port**, and **New Key…**. SkyDock's
  own chats don't need it.
- **Recent requests**: who answered, tokens, time and cost (never what was said).

[More about models and the gateway →](gateway.md)

### Tools

<p align="center"><img src="images/settings-ai-tools.png" width="680" alt="SkyDock Settings, AI page, Tools: MCP servers and profiles"></p>

SkyDock's own MCP tools for other apps, your MCP servers, the profiles agents and chats use, and
the secrets they need. They run in the agent service, so **Run agents from SkyDock** must be on.
[More about MCP tools →](agent-hub.md#mcp-tools)

## Shortcuts

<p align="center"><img src="images/settings-shortcuts.png" width="680" alt="SkyDock Settings, Shortcuts page"></p>

| Shortcut | Default |
|---|---|
| Open / close the island | <kbd>⌃⌥Space</kbd> |
| Open clipboard history | <kbd>⌃⌥V</kbd> |
| Open the [Command Bar](command-bar.md) | <kbd>⌃⌥K</kbd> |
| Paste as plain text | <kbd>⌃⌥⇧V</kbd>, off until you switch it on |
| [Quick Ask](agent-hub.md#quick-ask-from-any-app) | <kbd>⌃⌥A</kbd>, once agents run from SkyDock and you've added a model provider |

To change one:
1. Click it.
2. Press the new keys. They must include <kbd>⌘</kbd>, <kbd>⌥</kbd> or <kbd>⌃</kbd>;
   <kbd>⇧</kbd> is optional. Press <kbd>Esc</kbd> to cancel.

Each shortcut has its own on/off switch. Only **Paste as plain text** needs a permission
(Accessibility), because it presses <kbd>⌘V</kbd> for you. **Quick Ask** uses Accessibility,
when you allow it, to read the text you selected.

## Privacy & Data

<p align="center"><img src="images/settings-privacy.png" width="680" alt="SkyDock Settings, Privacy & Data page"></p>

- **Permissions**: the state of each optional permission, with an **Allow…** button for each
  one that's off, and which of your features use it. [More about permissions →](permissions.md)
- Everything SkyDock keeps, and everything it added to your Mac, with sizes.
- **Export…** and **Import…** your settings as a file.
- **Reset to Defaults…** (asks first). It brings back the settings of a new install, Essentials
  included.
- **Erase All Data** and **Uninstall SkyDock**, each with its own button.

[More about privacy and uninstalling →](privacy.md)

## About

<p align="center"><img src="images/settings-about.png" width="680" alt="SkyDock Settings, About page"></p>

- Your version.
- **Check Now** for updates, and **Check for updates automatically**.
- Links to the project, the release notes and **Report an issue**.

---

← [Automation](automation.md) · [User Guide](README.md) · [Privacy, data and uninstalling](privacy.md) →
