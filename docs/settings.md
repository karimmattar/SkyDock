# Settings

To open Settings, do any of these:
- Choose **Settings…** from the menu bar icon.
- Search the Command Bar for **SkyDock Settings**.
- Press <kbd>⌘,</kbd> after opening the island with <kbd>⌃⌥Space</kbd>.
- Open SkyDock again from Applications or Spotlight.

Changes apply immediately; there's nothing to save.

<p align="center"><img src="images/settings-general.png" width="680" alt="SkyDock Settings, General page"></p>

## General

- **Startup**:
  - **Launch SkyDock at login**.
  - **Show menu bar icon**. If you hide it, open SkyDock from Applications to get back here.
  - **Check for updates automatically**.
- **Displays**:
  - Which screen shows the island.
  - How displays without a notch behave.
  - **Hide while an app is full screen**.
  - [More about displays →](the-island.md#macs-without-a-notch-and-external-displays)
- **Command-line tool**: install or remove `skydock` ([Automation](automation.md)).
- **Welcome**: open the welcome tour again.

## Appearance

<p align="center"><img src="images/settings-appearance.png" width="680" alt="SkyDock Settings, Appearance page"></p>

- **Expanded size**: Compact, Regular or Large.
- **Animation**: Bouncy, Smooth or Snappy.
- **Drop shadow**.
- **Haptic feedback** and **Sound effects**.

Every part of SkyDock has its own built-in color: its tab, buttons and alerts in the island,
and its icon in Settings and the tour, so you can tell at a glance what an alert is about.
Red, yellow and green are kept for errors, warnings and success. Switches and buttons in
Settings and the tour follow the accent color you chose in macOS (**System Settings →
Appearance**).

SkyDock Settings follows Light and Dark Mode. The island itself is always dark, like the notch.

<p align="center"><img src="images/settings-dark-mode.png" width="680" alt="SkyDock Settings in Dark Mode"></p>

## Island Behavior

<p align="center"><img src="images/settings-behavior.png" width="680" alt="SkyDock Settings, Island Behavior page"></p>

- **Open on hover**, **Hover delay** (180 ms) and **Close delay** (350 ms).
- **Open to**: the tab the island opens on.
- **Remember the last tab**.

## Tabs

Drag tabs to reorder them, and switch off the ones you don't use. Hidden tabs keep working in
the background. **Restore Default Order** brings everything back.

<p align="center"><img src="images/settings-tabs.png" width="680" alt="SkyDock Settings, Tabs page"></p>

## Live Activities

- Choose which live activities show around the notch. Switching one off also stops its
  alerts.
- **Banner duration**.
- **Keep showing media while paused**.
- **Announce meetings**: how many minutes before they start.
- **Low battery warning**: the level that sets it off.
- **Show downloads**: progress for files arriving in Downloads.
- **System alerts**: low memory, a hot Mac or a nearly full disk.
- **Show volume changes**, **Show brightness changes** and **Replace the system HUD**.

[More about live activities →](live-activities.md#choose-what-appears)

## Clipboard

History on or off, how many items to keep, skipping marked passwords, paste-on-select, storage
limits (total size, pinned items, deleting items after 30 days), apps to never record from, and
privacy: removing tracking from copied links, clearing the clipboard after a
while or when the screen locks. [More about Clipboard →](clipboard.md#settings)

## Developer

- The shell line for "command finished" alerts, with a **Copy** button.
- **Only notify when the terminal isn't focused**.
- Dev server announcements.
- System services in the port list.
- Keep the display on during Keep Awake.
- Example commands.

[Automation](automation.md) · [Developer tools](developer-tools.md)

<p align="center"><img src="images/settings-developer.png" width="680" alt="SkyDock Settings, Developer page"></p>

## AI Agents

Terminal Sessions (one switch each for Claude Code, Codex and Gemini CLI), when to notify you
about sessions and Agent Hub chats, and the usage panel with its limit warning.
[More about AI coding agents →](ai-agents.md)

## Agent Hub

<p align="center"><img src="images/settings-agent-hub.png" width="680" alt="SkyDock Settings, Agent Hub page"></p>

- **Run agents from SkyDock**, and the agent service's status, with **Restart** and **Show Log**.
- **Agents**: whether Claude, GPT, Gemini and Antigravity are ready, **Check**, their API keys,
  and the **Default model** new chats and automations start with. Beside the agents SkyDock
  installs: the version, its progress, and **Install**, **Update** or **Try Again**.
- **Install and update agents for me**: on by default. Off, SkyDock installs an agent only when
  you click **Install**.
- **Approvals**: keyboard shortcuts, **Alert when an agent needs your input** and **Banner
  when an agent finishes**.
- **Sign In…** beside an agent that needs it, and, once an API key is saved, whether chats and
  automations sign in with your plan or the key.
- **MCP tools**: SkyDock's own tools for other apps, your MCP servers, profiles and secrets.
- **Remote agents**, and sharing your automations with other agents over A2A.

[More about the Agent Hub →](agent-hub.md)

## LLM Gateway

<p align="center"><img src="images/settings-gateway.png" width="680" alt="SkyDock Settings, LLM Gateway page"></p>

- **Run the gateway**, its status, the **Base URL** and **API key** to copy, the **Port**, and
  **New Key…**.
- **Providers**: add one from the list or any OpenAI-compatible address, its API key, **Refresh
  Models**, and **Edit…** for its models, limits, budgets and price. Switch one off to skip it.
- **Routes**: named models such as `skydock/fast` and the models each one tries, in order.
- **Recent requests**: who answered, tokens, time and cost (never what was said).

[More about the LLM Gateway →](gateway.md)

## Timers

Pomodoro lengths and your timer presets. [More about timers →](timers.md#settings)

## Quick Actions

Add, edit, reorder and remove actions. [More about Quick Actions →](quick-actions.md)

## Shortcuts

<p align="center"><img src="images/settings-shortcuts.png" width="680" alt="SkyDock Settings, Shortcuts page"></p>

| Shortcut | Default |
|---|---|
| Open / close the island | <kbd>⌃⌥Space</kbd> |
| Open clipboard history | <kbd>⌃⌥V</kbd> |
| Open the [Command Bar](command-bar.md) | <kbd>⌃⌥K</kbd> |
| Paste as plain text | <kbd>⌃⌥⇧V</kbd>, off until you switch it on |
| [Quick Ask](agent-hub.md#quick-ask-from-any-app) | <kbd>⌃⌥A</kbd>, while Agents is on |

To change one:
1. Click it.
2. Press the new keys. They must include <kbd>⌘</kbd>, <kbd>⌥</kbd> or <kbd>⌃</kbd>;
   <kbd>⇧</kbd> is optional. Press <kbd>Esc</kbd> to cancel.

Each shortcut has its own on/off switch. Only **Paste as plain text** needs a permission
(Accessibility), because it presses <kbd>⌘V</kbd> for you. **Quick Ask** uses Accessibility,
when you allow it, to read the text you selected.

## Permissions

The state of each optional permission, with an **Allow…** button for each one that's off, and
which of your features use it. [More about permissions →](permissions.md)

## Storage

- Everything SkyDock keeps, and everything it added to your Mac, with sizes.
- **Export…** and **Import…** your settings as a file.
- **Reset to Defaults…** (asks first).
- **Erase All Data** and **Uninstall SkyDock**, each with its own button.

[More about privacy and uninstalling →](privacy.md)

<p align="center"><img src="images/settings-storage.png" width="680" alt="SkyDock Settings, Storage page"></p>

## About

<p align="center"><img src="images/settings-about.png" width="680" alt="SkyDock Settings, About page"></p>

- Your version.
- **Check Now** for updates.
- Links to the project, the release notes and **Report an issue**.

---

← [Automation](automation.md) · [User Guide](README.md) · [Privacy, data and uninstalling](privacy.md) →
