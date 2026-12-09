# Quick Actions

<p align="center"><img src="images/tab-actions.png" width="720" alt="The Actions tab: tiles for Terminal, Downloads, Screenshot, Sleep Display, Dark Mode and more"></p>

A one-click launcher in your notch. Open apps, folders and websites, or run Shortcuts and
scripts, from anywhere.

**Why you'll love it**: the things you do ten times a day become a single click, and they're
always the same distance away.

**When to use it**:
- Opening your project folder.
- Taking a screenshot.
- Flipping Dark Mode.
- Running a Shortcut.
- Updating your tools.

## Ready to go

SkyDock comes with these actions:

| Action | What it does |
|---|---|
| **Terminal** | Opens Terminal |
| **Downloads** | Opens your Downloads folder |
| **Screenshot** | Select an area; the picture goes to your clipboard |
| **Sleep Display** | Turns the screen off |
| **Dark Mode** | Switches between Light and Dark. The first time, macOS asks to allow controlling System Events |
| **Activity Monitor** | Opens Activity Monitor |
| **Color Meter** | Opens Digital Color Meter |
| **Flush Brew** | Updates and cleans up Homebrew |

While an action runs, a small spinner shows beside the notch.

## Add your own

1. In the **Actions** tab, click **Edit**. Settings opens at **Quick Actions**.
2. Click **Add Action…**.
3. Give it a **Title**, choose its **Type** and fill in the value:

   | Type | Example value |
   |---|---|
   | Open App | `Xcode`, or `/Applications/Xcode.app` |
   | Open URL | `https://calendar.google.com` |
   | Open Folder | `~/Documents/Projects` |
   | Run Shell Command | `brew upgrade` |
   | Run Shortcut | The name of a shortcut in the Shortcuts app |

4. Pick an icon by typing an [SF Symbols](https://developer.apple.com/sf-symbols/) name, such as
   `star.fill`. The preview shows how it looks.
5. Click **Save**.

<p align="center"><img src="images/settings-quick-actions.png" width="680" alt="SkyDock Settings, Quick Actions page"></p>

Reorder actions with **▲ ▼**, change one with **Edit** and delete one with the trash button.
**Restore Defaults** brings back the original set.

## Good to know

- **Shell commands** run as if you typed them in Terminal, starting in your home folder. They
  stop after 10 minutes.
  - Turn on **Show output in a banner** to see what a command printed.
  - Failures are always shown.
- **Sharing settings is safe.** If you import a settings file that adds actions, SkyDock lists
  each new action and asks before adding any of them.

## Permissions

None. Actions that control other apps (like Dark Mode) may trigger a one-time macOS prompt.

---

← [Mirror](mirror.md) · [User Guide](README.md) · [System monitor](system.md) →
