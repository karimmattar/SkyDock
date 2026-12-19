# Permissions

SkyDock works without any permission. Each one is **optional** and unlocks one thing. You can
grant any of them, or take them back, whenever you like.

<p align="center">
  <img src="images/settings-privacy.png" width="680" alt="SkyDock Settings, Privacy & Data page, with each permission">
</p>

## At a glance

| Permission | What it unlocks | Without it |
|---|---|---|
| **Calendars** | Today's meetings on Home, one-click **Join**, a heads-up before meetings start | No meetings appear |
| **Reminders** | Reminders due today on Home, ticked off from the notch | No reminders appear |
| **Accessibility** | SkyDock's HUD instead of the macOS volume and brightness HUD; pasting a clipboard item as you pick it; paste as plain text; the selected text in Quick Ask | Volume and brightness changes still show in the notch, next to the macOS HUD. Picking a clipboard item copies it, ready for <kbd>⌘V</kbd>. Quick Ask asks without the selected text |
| **Camera** | The Mirror tab, a camera preview. The camera is on only while that tab is open | Mirror asks for access |
| **Screen Recording** | **Copy Text from Screen** and **Scan QR Code on Screen**. SkyDock looks only at the area you select, only when you ask, and reads it on your Mac | Those two tools ask for access |
| **Automation** | **Toggle Dark Mode** and **Empty Trash**; controlling Music and Spotify in a rare fallback mode | macOS asks the first time you use one |

SkyDock never asks for Full Disk Access, Microphone, Location, Contacts or Input Monitoring. It
doesn't use Notification Center either: everything it tells you appears in the island.

**Know what each permission is for.** Under each permission, **Settings → Privacy & Data** lists
the features you have turned on that use it. If nothing you use needs a permission any more,
SkyDock says so and offers to open System Settings, so you can switch it off.

## Allow a permission

You can do it any of these ways:

- **Settings → Privacy & Data**: click **Allow…** next to the permission. macOS shows its usual
  prompt, or, for Accessibility, opens System Settings for you. Once it's on, the button turns
  into a green checkmark and **Allowed**.
- **The welcome tour**: the permissions step lists only what the features you chose need. Click
  **Allow…** next to each one you want.

  <p align="center"><img src="images/tour-permissions.png" width="520" alt="The welcome tour's Permissions step, listing Calendars, Reminders and Camera with an Allow button for each"></p>
- **When you use a feature**: opening the Mirror tab asks for the camera. Turning on **Replace
  the system HUD** or **Paste when selecting an item** asks for Accessibility. **Copy Text from
  Screen** asks for Screen Recording; after you allow it, macOS may ask you to quit and reopen
  SkyDock.

### Accessibility, step by step

1. Click **Allow…**, or turn on a feature that needs it. System Settings opens at **Privacy &
   Security → Accessibility**.
2. Switch **SkyDock** on, and enter your password if macOS asks. Not in the list? Click **+**,
   choose **SkyDock** in Applications and click **Open**.
3. That's all. SkyDock notices within a few seconds, so there's no need to restart it.

### Said "Don't Allow" earlier?

macOS asks only once. **Settings → Privacy & Data** then shows **Open System Settings** in place of
**Allow…**. To change your mind, turn it on yourself:

1. Click **Open System Settings**, or open **System Settings → Privacy & Security**.
2. Choose **Calendars**, **Reminders**, **Camera** or **Screen & System Audio Recording**.
3. Switch **SkyDock** on. For Calendars on macOS 14 and later, choose **Full Access** if
   asked.

If you turned Calendars down, the Home tab also shows an **Open System Settings** button.

### Switched on, but SkyDock still asks?

macOS remembers Accessibility, Screen Recording and Automation for the exact copy of SkyDock
you allowed. After an update, it may treat the new copy as a different app: System Settings
still shows SkyDock switched on, while **Settings → Privacy & Data** shows **Allow…**.

SkyDock clears its own old entries the first time it opens after an update, so you only need
to allow them again:

1. **Accessibility** and **Screen Recording**: click **Allow…** in **Settings → Privacy & Data**,
   then switch SkyDock on in System Settings.
2. **Automation**: use the action again, for example **Empty Trash**. macOS asks, and you
   click **Allow**.

Still not working? In System Settings, select **SkyDock** in the list, click **–** to remove
it, then click **Allow…** in SkyDock again. For Automation, which has no **–** button, run
this in Terminal and use the action again:

```sh
tccutil reset AppleEvents app.skydock.SkyDock
```

## Take a permission back

Open **System Settings → Privacy & Security**, choose the permission and switch SkyDock off.
SkyDock keeps working, and only the related feature goes quiet. **Settings → Privacy & Data**
shows the current state, and updates as soon as you come back to SkyDock.

Uninstalling SkyDock from its Settings resets all of its permissions for you
([see Uninstall](privacy.md#uninstall-skydock)).

## Files and folders

When you put files on the Shelf from your Desktop, Documents, an external drive or a network
share, or when SkyDock starts watching Downloads for finished downloads, macOS may ask once
whether SkyDock can access that folder. Allow it so the Shelf can keep those files at hand
and SkyDock can tell you when a download finishes.

---

← [Getting started](getting-started.md) · [User Guide](README.md) · [The island](the-island.md) →
