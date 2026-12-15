# Quick Actions

<p align="center"><img src="images/tab-actions.png" width="720" alt="The Actions tab: a row of Mac tools and a Command Bar button above tiles for Terminal, Downloads, Screenshot, Activity Monitor and Flush Brew"></p>

A one-click launcher in your notch. Open apps, folders and websites, run Shortcuts and
scripts, and reach everyday Mac tools, from anywhere.

**Why you'll love it**: the things you do ten times a day become a single click, and they're
always the same distance away.

**When to use it**:
- Opening your project folder.
- Taking a screenshot.
- Flipping Dark Mode.
- Running a Shortcut.
- Updating your tools.

## Mac tools, built in

The row at the top of the tab is always there, one click each:

| Tool | What it does |
|---|---|
| **Copy Text from Screen** | Drag over any area; its text is copied. Read on your Mac, never uploaded |
| **Scan QR Code on Screen** | Drag over a QR code or barcode; its contents are copied |
| **Pick a Color** | Click anywhere on screen; the color's hex value is copied |
| **Lock Screen** | Locks your Mac right away |
| **Sleep Displays** | Turns the screens off; your Mac keeps running |
| **Toggle Dark Mode** | Switches between Light and Dark |
| **Eject All Disks** | Safely ejects every external disk and disk image |
| **Mute or Unmute the Microphone** | Mutes or unmutes your microphone, handy before a call |

The **Command Bar** button opens the [Command Bar](command-bar.md), where these tools and many
more are a few letters away.

## Ready to go

SkyDock comes with these actions:

| Action | What it does |
|---|---|
| **Terminal** | Opens Terminal |
| **Downloads** | Opens your Downloads folder |
| **Screenshot** | Select an area; the picture goes to your clipboard |
| **Activity Monitor** | Opens Activity Monitor |
| **Flush Brew** | Updates and cleans up Homebrew |

While an action runs, a small spinner shows beside the notch.

## Add your own

1. In the **Actions** tab, click the sliders button at the end of the top row (**Edit quick
   actions in Settings**). Settings opens at **Quick Actions**.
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
**Restore Defaults…** brings back the original set. Both ask first.

## Good to know

- **Shell commands** run as if you typed them in Terminal, starting in your home folder. They
  stop after 10 minutes.
  - Turn on **Show output in a banner** to see what a command printed.
  - Failures are always shown.
- **Sharing settings is safe.** If you import a settings file that adds actions, SkyDock lists
  each new action and asks before adding any of them.

## Permissions

None for your own actions. Of the built-in tools, Copy Text and Scan QR Code need
[Screen Recording](permissions.md), and Dark Mode asks once to control System Events.

---

← [Mirror](mirror.md) · [User Guide](README.md) · [Command Bar](command-bar.md) →
