# Getting started

You'll be up and running in about two minutes.

## What you need

- A Mac with **macOS 13 Ventura or later**, with Apple silicon or Intel.
- **Any Mac works.** On a MacBook with a notch, the island sits around the camera. Other Macs
  and external displays get a virtual notch at the top centre of the screen.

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

The tour has three short pages:

1. **Welcome**: how to open the island, and what SkyDock can do.
2. **Optional permissions**: allow Calendars, Reminders and Accessibility if you want the
   features they unlock. You can skip all of them ([what each one does](permissions.md)).
3. **For developers**: install the `skydock` command and turn on AI agent status. Not a
   developer? Just skip it.

On the last page, tick **Launch SkyDock at login** so SkyDock is ready every time you start
your Mac. Click **Start Using SkyDock** and the island opens for the first time.

<p align="center">
  <img src="images/tour-developers.png" width="560" alt="The last page of the welcome tour, with the Launch SkyDock at login checkbox">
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

**In the welcome tour:** tick **Launch SkyDock at login** on the last page.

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
  **Open SkyDock**, **Go To** (any tab), **Keep Awake**, **Timer**, **Settings…**, **Check for
  Updates…**, **Welcome Tour** and **Quit SkyDock**.
- **Settings.** Choose **Settings…** from the menu bar icon or click the gear in the open
  island. Opening SkyDock again from Applications or Spotlight also brings up Settings.

## Updating

SkyDock checks for a new version once a day. You can turn this off in **Settings → General**.
When one is available, the menu bar menu says **Update Available…** and **Settings → About**
shows a **Download** button. SkyDock never downloads or installs anything by itself.

To update, download the new DMG and replace SkyDock in Applications. Your settings, clipboard
history, shelf and notes stay as they are.

After an update, macOS may switch off Accessibility for SkyDock, because each free build
counts as a new app. If **Replace the system HUD** or **Paste when selecting an item** stops
working, open **System Settings → Privacy & Security → Accessibility** and turn SkyDock off
and on again.

---

[User Guide](README.md) · [Permissions](permissions.md) →
