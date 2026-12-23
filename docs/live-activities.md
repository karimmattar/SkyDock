# Live activities and banners

SkyDock tells you what's going on without getting in your way. **Live activities** sit
quietly beside the camera for as long as something is happening. **Banners** slide out when
something just happened, then go away by themselves.

Hover over either to see more. Click to act on it or to jump to its tab. Click **✕** to dismiss
a banner.

## Now Playing

<p align="center"><img src="images/activity-now-playing-hover.png" width="520" alt="Album artwork left of the notch, audio bars to the right, track name below"></p>

Album artwork on one side, live audio bars on the other, tinted to match the artwork. Hover
to see the track, or click to open Home and its controls. It works with Apple Music, Spotify,
Podcasts, web browsers and any app that shows up in the macOS Now Playing controls.

When you pause, it goes away after a few seconds. To keep it, turn on **Keep showing media
while paused** in **Settings → Features → Now Playing & Calendar**.

## Volume and brightness

<p align="center">
  <img src="images/hud-volume.png" width="520" alt="Volume level shown in the notch">
  <img src="images/hud-brightness.png" width="520" alt="Brightness level shown in the notch">
</p>

Change the volume or the screen brightness and the level appears right in the notch, next to
the usual macOS display. No permission needed. Brightness works on the built-in display.

Want SkyDock's display **instead of** the macOS one? Turn on **Replace the system HUD** in
**Settings → Features → Volume & Brightness**. It needs [Accessibility](permissions.md). SkyDock then handles
the volume and brightness keys itself; hold <kbd>⌥⇧</kbd> while pressing them for finer steps.

## Meetings

<p align="center">
  <img src="images/activity-meeting.png" width="520" alt="A meeting countdown: video icon, 'in 4m', the meeting name and Zoom">
  <img src="images/banner-meeting.png" width="520" alt="A Design review banner saying Starting now, with a Join button">
</p>

A few minutes before a meeting (5 by default), a countdown appears with the meeting's name and
service. When it starts, a banner pops up with **Join**, and one click takes you into the call.
This needs [Calendars](permissions.md).

It recognizes Zoom, Google Meet, Microsoft Teams, Webex, FaceTime, Slack huddles, Whereby,
Around, Jitsi, Amazon Chime, GoTo Meeting, BlueJeans and Discord. Change the heads-up time in
**Settings → Features → Now Playing & Calendar → Announce meetings**.

## Timers and Pomodoro

<p align="center">
  <img src="images/activity-timer.png" width="520" alt="A countdown beside the notch">
  <img src="images/activity-pomodoro.png" width="520" alt="A Pomodoro focus session counting down">
</p>

Your countdown ticks beside the camera. Pomodoro shows a brain for focus and a cup for breaks.
When time's up, a banner offers **+5 min**. [More about timers →](timers.md)

## Battery and charging

<p align="center">
  <img src="images/activity-charging.png" width="520" alt="Charging, with the battery percentage">
  <img src="images/banner-low-battery.png" width="520" alt="A Low battery banner with the time left">
</p>

Plug in and you see **Charging** with the percentage. Unplug and you see **On Battery**. On
battery, SkyDock warns you at 20% (you can choose 5–50%) and again at 10%. This is for
MacBooks only.

## Downloads

<p align="center"><img src="images/banner-download.png" width="520" alt="A Downloaded banner with an Add to Shelf button"></p>

While Safari, Chrome, Firefox or another browser downloads into your Downloads folder, a spinner
shows the file's name. When it's done, a **Downloaded** banner offers **Add to Shelf**. Turn
this off with **Watch the Downloads folder** in **Settings → Features → File Shelf**.

## Keep Awake

<p align="center"><img src="images/activity-keep-awake.png" width="520" alt="Keeping awake, with a countdown"></p>

Shows while SkyDock keeps your Mac awake, with a countdown when you chose a time.
[More about Keep Awake →](developer-tools.md#keep-awake)

## Agent Hub

<p align="center">
  <img src="images/activity-agent-hub.png" width="520" alt="One badge per agent at work, with 2 running and 1 waiting">
  <img src="images/banner-agent-finished.png" width="520" alt="Claude finished, with a View Output button">
</p>

See which agents are at work and how many chats wait for you, approve what they want to do
from the notch, and get a banner when one finishes. [More about the Agent Hub →](agent-hub.md#in-the-notch)

## Commands, tasks and progress

<p align="center">
  <img src="images/activity-task.png" width="520" alt="npm test running, with the elapsed time">
  <img src="images/activity-progress.png" width="520" alt="Deploying api, step 3 of 5, with a progress ring">
  <img src="images/banner-command-finished.png" width="520" alt="A banner saying a command finished, with its duration">
</p>

Follow a long command while it runs, watch a progress ring fill, and hear back the moment it's
done. [More about automation →](automation.md)

## New dev servers

<p align="center"><img src="images/banner-dev-server.png" width="520" alt="Node.js on :5173 banner with an Open button"></p>

Start a dev server and SkyDock offers to **Open** it in your browser.
[More about developer tools →](developer-tools.md)

## Notifications from your own scripts

<p align="center">
  <img src="images/banner-notify.png" width="520" alt="A success banner: Backup finished">
  <img src="images/banner-notify-error.png" width="520" alt="An error banner: Tests failed">
</p>

Scripts, Shortcuts and automations can show their own banners.
[More about automation →](automation.md)

## Mac health alerts

SkyDock keeps an eye on your Mac's health in the background and speaks up only when something
needs you:

<p align="center">
  <img src="images/banner-memory.png" width="520" alt="Memory is running low banner, with a Show button">
  <img src="images/banner-disk-full.png" width="520" alt="Your disk is almost full banner: 6.8 GB left, with a Storage button">
</p>

| Banner | When | Tap it to |
|---|---|---|
| **Memory is running low** | macOS reports memory pressure; red when memory is almost full | See what's using memory |
| **Your Mac is running hot** | macOS starts slowing your Mac to cool it down | See what's using the processor |
| **Your disk is almost full** | Less than 10 GB (or 5% of the disk) is free | Open Storage in System Settings |

Each alert appears once, then waits until things are back to normal before it can appear again.
The checks cost next to nothing: SkyDock listens for macOS's own signals and looks at the disk
twice an hour. Switch them off with **System alerts** in **Settings → Features → System Monitor**.

## Choose what appears

<p align="center"><img src="images/settings-now-playing.png" width="680" alt="SkyDock Settings, Features, Now Playing & Calendar options, with its switches under In the island"></p>

Each live activity belongs to a feature. Switch a feature off in **Settings → Features** and its
activities go with it. To keep a feature but not its activity, click the feature and switch the
activity off under **In the island**. That hides it from the notch and stops its banners and
sounds, such as a meeting starting, a low battery or an agent that needs you. The feature
itself keeps working in its tab.

In **Settings → Island → Banners and feedback**:

- **Notifications** turns off banners from the `skydock` command and long shell commands,
  except for errors. **Tasks and progress** does the same for `skydock run` and scripts'
  progress.
- **Banner duration** sets how long banners stay (4 seconds by default). Hovering over a banner
  keeps it open.

**When several things happen at once**, SkyDock shows the most important one, in this order:
volume and brightness, notifications, Agent Hub chats, commands and tasks, timers, meetings,
battery, downloads, dev servers, now playing, then Keep Awake.

**Sound and touch.** In **Settings → Island → Banners and feedback**:

- **Sound effects** plays a short sound when a timer ends, a command finishes, a meeting starts
  or the battery is critically low.
- **Haptic feedback** gives a light tap on Force Touch trackpads when the island opens, a
  charger connects, a timer ends or an agent needs you.

---

← [The island](the-island.md) · [User Guide](README.md) · [Home](home.md) →
