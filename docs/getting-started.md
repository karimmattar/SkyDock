# Getting started

You'll be up and running in about two minutes.

## What you need

- A Mac with **macOS 13 Ventura or later**, with Apple silicon or Intel.
- **Any Mac works.** On a MacBook with a notch, the island sits around the camera. Other Macs
  and external displays get a virtual notch at the top center of the screen.

## 1. Download and install

1. Download **SkyDock-&lt;version&gt;.dmg** from the
   [latest release](https://github.com/karimmattar/SkyDock/releases/latest).
2. Open the DMG and drag **SkyDock** into **Applications**.
3. Eject the DMG.

## 2. Open SkyDock for the first time

SkyDock is free and open source. This build isn't notarized by Apple, so the first time you
open it, macOS asks you to confirm that you trust it. **You only do this once.**

### macOS 15 Sequoia and later

1. Open **SkyDock** from Applications. macOS says *"SkyDock" Not Opened*. Click **Done**.
2. Open **System Settings → Privacy & Security**.
3. Scroll down to **Security**. Next to *"SkyDock" was blocked to protect your Mac*, click
   **Open Anyway**.
4. Confirm with Touch ID or your password, then click **Open Anyway** once more.

### macOS 13 Ventura and macOS 14 Sonoma

1. In Finder, open **Applications**.
2. Control-click (or right-click) **SkyDock** and choose **Open**.
3. Click **Open** in the dialog.

Double-clicked first and got a warning? The **Open Anyway** button in **System Settings →
Privacy & Security** works on these versions too.

> **Is my download genuine?** Every release is built automatically from the public source code
> and comes with a signed record of exactly where it was built. You can
> [check it in one command](../SECURITY.md#verifying-a-download).

## 3. Take the welcome tour

<p align="center">
  <img src="images/tour-welcome.png" width="560" alt="The SkyDock welcome tour, first page">
</p>

The tour has four short steps:

1. **Welcome**: where SkyDock lives and the three ways to open it.
2. **Make SkyDock yours**: pick a starting set, then switch any part on or off.
3. **Permissions**: only the ones your choices need, each with what it's for.
4. **You're all set**: have SkyDock start with your Mac, and see its shortcuts.

Click **Continue** to move on, or **Back** to change something. On the last step, click
**Open SkyDock** and the island opens for the first time.

### Choose what SkyDock does

Start from one of three sets, then switch individual parts on or off:

- **Essentials** (where a new install starts): Now Playing & Calendar, File Shelf, Clipboard
  History, Timers & Focus, AI Agents, Volume & Brightness, and Battery & Charging. That's five
  tabs: Home, Shelf, Clipboard, Timer and Agents.
- **Developer**: adds Developer Tools, Quick Actions and System Monitor.
- **Everything**: every feature, Notes and Mirror included.

You can change this any time in **Settings → Features**.

<p align="center">
  <img src="images/tour-choose.png" width="560" alt="The Make SkyDock yours step, with the Essentials, Developer and Everything sets and a switch for each part of SkyDock">
</p>

Anything you switch off doesn't run at all: its tab leaves the island, and SkyDock stops the
work behind it, such as recording what you copy or watching your Downloads folder. To change
your mind later, open the tour again (see below) and switch the part back on.

### Allow only what you need

The permissions step lists just the permissions your choices use, with what each one is for.
Click **Allow…** for the ones you want; every one is optional. Permissions for parts you
switched off wait under **Other permissions**, and SkyDock asks for them the first time you
use them. [What each permission does →](permissions.md)

<p align="center">
  <img src="images/tour-permissions.png" width="560" alt="The Permissions step, listing Calendars, Reminders and Camera with an Allow button for each">
</p>

### Finish

Turn on **Launch SkyDock at login** so SkyDock is ready every time you start your Mac. The
same step shows the shortcuts that open SkyDock from any app. Developers can open **For
developers** to install the `skydock` command.

<p align="center">
  <img src="images/tour-ready.png" width="560" alt="The last step of the welcome tour, with the Launch SkyDock at login switch and the SkyDock shortcuts">
</p>

Closed the tour early? Open it again any time from the menu bar icon → **Welcome Tour**, or
**Settings → General → Open Tour**.

## 4. Launch SkyDock at login

We recommend it. SkyDock uses almost nothing while you're not using it, and it's most useful
when it's always there.

**In SkyDock:** open **Settings → General** and turn on **Launch SkyDock at login**.

<p align="center">
  <img src="images/settings-general.png" width="680" alt="SkyDock Settings, General page, with Launch SkyDock at login">
</p>

**In the welcome tour:** turn on **Launch SkyDock at login** on the last step.

**In macOS:**

1. Open **System Settings → General → Login Items & Extensions** (called **Login Items** on
   macOS 13 and 14).
2. Under **Open at Login**, click **+**.
3. Choose **SkyDock** in Applications and click **Open**.

If macOS wants your approval, SkyDock says *Approve SkyDock in System Settings → General →
Login Items*. Open that page and switch SkyDock on.

**To stop it:** turn the switch off in SkyDock, or select SkyDock under **Open at Login** in
System Settings and click **−**.

## 5. Find your way around

- **The island.** Hover over the notch to open it and move away to close it, or press
  <kbd>⌃⌥Space</kbd>. [More about the island](the-island.md).
- **The menu bar icon.** SkyDock lives in the menu bar and has no Dock icon. Its menu has
  **Open SkyDock**, **Command Bar**, **Go To** (any tab), **Keep Awake**, **Timer**,
  **Settings…**, **Check for Updates…**, **Welcome Tour** and **Quit SkyDock**.
- **Settings.** Choose **Settings…** from the menu bar icon, or search the Command Bar for
  **SkyDock Settings**. Opening SkyDock again from Applications or Spotlight also brings up
  Settings.

## Updating

SkyDock checks for a new version once a day. You can turn this off in **Settings → About**.
When one is available, the menu bar menu says **Update Available…** and **Settings → About**
shows a **Download** button. SkyDock never downloads or installs anything by itself.

To update, download the new DMG and replace SkyDock in Applications. Your settings, clipboard
history, shelf and notes stay as they are.

After an update, macOS may ask you to allow SkyDock's permissions again, because each free
build counts as a new app. Open **Settings → Privacy & Data** and allow the ones you use. If
System Settings still shows SkyDock switched on but a feature doesn't work, turn SkyDock off and
on again there. [More in Permissions](permissions.md#switched-on-but-skydock-still-asks).

---

[User Guide](README.md) · [Permissions](permissions.md) →
