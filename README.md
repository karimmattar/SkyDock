<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Brand/banner-dark.png">
    <img src="Brand/banner-light.png" width="840" alt="SkyDock: a free live island for your MacBook notch">
  </picture>
</p>

<h3 align="center">Your notch can do more than hide a camera.</h3>

<p align="center">
  Music, meetings, files, timers and your AI agents, live at the top of your screen.<br>
  Hover to open it, move away and it closes.
</p>

<p align="center">
  <a href="https://github.com/karimmattar/SkyDock/releases/latest"><img src="https://img.shields.io/github/v/release/karimmattar/SkyDock?label=release&color=4BA3FF" alt="Latest release"></a>
  <a href="#install"><img src="https://img.shields.io/badge/macOS-13%20or%20later-0B1B3F" alt="macOS 13 or later"></a>
  <a href="#install"><img src="https://img.shields.io/badge/Apple%20silicon%20%26%20Intel-universal-2C5BE6" alt="Universal: Apple silicon and Intel"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-5B4CF5" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/karimmattar/SkyDock/releases/latest"><img src="https://img.shields.io/badge/Download%20for%20Mac-Free-2C5BE6?style=for-the-badge&labelColor=0B1B3F" height="36" alt="Download SkyDock for Mac, free"></a>
</p>

<p align="center">
  <a href="docs/README.md">User Guide</a>
  &nbsp;·&nbsp; <a href="#new-in-31">New in 3.1</a>
  &nbsp;·&nbsp; <a href="docs/faq.md">FAQ</a>
</p>

<p align="center">
  <a href="docs/media/skydock-demo.mp4">
    <img src="docs/media/skydock-demo.gif" width="800" alt="SkyDock in 30 seconds: music, meetings, the file shelf, clipboard history, timers, AI agents, developer tools and the Command Bar around the MacBook notch">
  </a>
  <br>
  <sub>▶︎ <a href="docs/media/skydock-demo.mp4">Watch the 30-second tour in full quality</a></sub>
</p>

## Why SkyDock

- **Free, all of it.** Open source under the MIT license. No subscription, no account, no ads.
- **Private.** Your clipboard, files, notes and chats are stored on your Mac. No analytics, no tracking.
- **Light.** Native Swift. It waits for macOS to say something changed, and a feature you switch
  off doesn't run at all.
- **Works on any Mac.** No notch, or an external display? SkyDock draws one.

## Everyday things, one hover away

<table>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/home.md"><img src="docs/images/tab-home.png" alt="Home: music controls, today's meetings with Join buttons and a reminder"></a>
      <p><b>🎵 Music and meetings.</b> Control Music, Spotify, your browser and more, see what's next, and join Zoom, Meet or Teams calls in one click.</p>
    </td>
    <td width="50%" valign="top">
      <a href="docs/shelf.md"><img src="docs/images/tab-shelf.png" alt="Shelf: files parked in the notch, with AirDrop, Copy and Compress"></a>
      <p><b>🗂 A shelf for your files.</b> Drop files on the notch, then drag them out anywhere. AirDrop or zip them on the way.</p>
    </td>
  </tr>
  <tr>
    <td valign="top">
      <a href="docs/clipboard.md"><img src="docs/images/tab-clipboard.png" alt="Clipboard: a searchable history with pinned items and tools for the selected link"></a>
      <p><b>📋 Everything you copied.</b> Search it, pin it, clean the tracking out of links. Passwords your password manager marks are skipped.</p>
    </td>
    <td valign="top">
      <a href="docs/timers.md"><img src="docs/images/tab-timer.png" alt="Timer: a focus countdown with pause and add-a-minute buttons, and a stopwatch"></a>
      <p><b>⏱ Focus timers.</b> Countdowns, Pomodoro and a stopwatch that tick beside the camera while you work.</p>
    </td>
  </tr>
</table>

**One shortcut for the rest.** Press <kbd>⌃⌥K</kbd> for the [Command Bar](docs/command-bar.md): open
apps, run Mac commands, copy text out of anything on screen, or type `10 km to mi`.

<p align="center">
  <a href="docs/command-bar.md"><img src="docs/images/command-bar.png" width="640" alt="The Command Bar with Clipboard History, Copy Text from Screen, Pick a Color, a 25-minute timer, Keep Awake and more"></a>
</p>

## Your AI agents, working where you can see them

<p align="center">
  <a href="docs/agent-hub.md"><img src="docs/media/readme-agents.png" width="840" alt="Claude asks from the notch to run a test, with Deny, Allow Session and Allow Once, above the Agents window showing the same chat"></a>
</p>

Run **Claude, GPT (Codex), Gemini and Antigravity** side by side, in any project. When one needs
you, the notch asks, and you answer with a keystroke from whatever app you're in.

- **Approve without switching apps.** <kbd>⌘↵</kbd> allows once, <kbd>⌘⌫</kbd> says no.
- **Put them on a schedule.** Review today's commits at 6 PM, or triage logs when a file changes.
  By default, each run works in its own copy of your repository.
- **Pass work along.** Hand a chat from one agent to another with a short summary, and let them
  share notes and files.
- **Know what it costs.** Today's tokens and their value, plus a warning before you reach a Codex
  limit.
- **Prefer your terminal or editor?** Follow Claude Code, Codex, Gemini CLI, Copilot CLI, Cursor,
  Windsurf and [others](docs/ai-agents.md) from the notch too.

[Meet the Agent Hub →](docs/agent-hub.md)

## All your AI models in one place

<p align="center">
  <a href="docs/gateway.md"><img src="docs/media/readme-models.png" width="840" alt="The Models page with Anthropic, Groq, OpenRouter and Ollama, and Quick Ask answering a question about code selected in Xcode"></a>
</p>

Add your own keys for **OpenAI, Anthropic, Gemini, Groq, OpenRouter, Mistral, Cerebras or
DeepSeek**, or use **Ollama** and **LM Studio** on your Mac.

- **Ask from any app.** Select some text, press <kbd>⌃⌥A</kbd>, and the answer appears under the notch.
- **Keep going when a provider can't.** If one is busy, down or out of credits, the next model in
  your list answers.
- **Keep an eye on spending.** Set limits and budgets for each provider, and see requests, tokens and
  cost by day.
- **One address for every tool.** Point Claude Code, Codex, Gemini CLI or your own scripts at
  one address on your Mac, with a single key.

[Set up your models →](docs/gateway.md)

## New in 3.1

- **Every agent can run on your models.** Gemini CLI and Antigravity join Claude Code and Codex:
  choose **SkyDock's models** once, and an agent's chats run on any provider you've added.
- **Settings you can find your way around.** Seven pages instead of sixteen, with one switch for
  each feature.
- **A calmer start.** New installs open with five tabs. The rest are a switch away, and your
  current setup doesn't change.
- **Fewer dead ends.** Chats move on when a model is busy, retired or out of credits, and agents
  can use their tools with more models.

[Everything that changed →](CHANGELOG.md)

## Made to fit you

<img src="docs/images/tour-choose.png" width="400" align="right" alt="The welcome tour: start from Essentials, Developer or Everything, then switch each feature on or off">

Start with **Essentials**, **Developer** or **Everything**, then switch any part on or off.

Choose the island's size and animation, reorder its tabs, pick which display it lives on, and
change the shortcuts. Export your settings to take them to another Mac.

[See every setting →](docs/settings.md)

<br clear="all">

## And there's more

| Feature | What it does for you |
|---|---|
| 🔋 **[Battery, volume and brightness](docs/live-activities.md)** | Charging, low battery and level changes, shown neatly in the notch |
| 📝 **[Notes](docs/notes.md)** and 🪞 **[Mirror](docs/mirror.md)** | A scratchpad that saves itself, and a quick look before a call |
| ⚡️ **[Quick Actions](docs/quick-actions.md)** | Apps, folders, links, Shortcuts and scripts in one click |
| 📟 **[System monitor](docs/system.md)** | CPU, memory, network and disk, and alerts when something runs low |
| 🌐 **[Dev servers and SSH](docs/developer-tools.md)** | Every open port with its project, and your SSH hosts one click away |
| 🖥 **[Finished commands](docs/automation.md#get-told-when-long-commands-finish)** | Start a long build, switch away, and the notch tells you if it passed |
| 🧰 **[Clipboard tools](docs/clipboard.md#smart-tools)** | Format JSON, decode a JWT, convert timestamps and colors |
| ☕️ **[Keep Awake](docs/developer-tools.md#keep-awake)** | No sleeping in the middle of a download |

## Install

1. **[Download the latest release](https://github.com/karimmattar/SkyDock/releases/latest)** and
   open `SkyDock-<version>.dmg`.
2. Drag **SkyDock** into **Applications** and open it.
3. The first time, macOS asks you to confirm, because this free build isn't notarized by Apple:
   - **macOS 15 or later:** click **Done**, then go to **System Settings → Privacy & Security** and
     click **Open Anyway**.
   - **macOS 13 and 14:** Control-click SkyDock in Finder, then choose **Open**.
4. Take the short welcome tour. Every permission is optional.

SkyDock lives in your menu bar. Hover over the notch, or press <kbd>⌃⌥Space</kbd>, to open it.

[Step by step, with pictures →](docs/getting-started.md) · [Check that a download is genuine →](SECURITY.md#verifying-a-download)

> **Updating?** Replace the app in Applications. macOS may ask for SkyDock's permissions again;
> allow them in **Settings → Privacy & Data**.

## For your scripts

The `skydock` command puts anything in the notch. Install it from **Settings → General**.

```sh
skydock run -- npm test         # follow a command, then get ✓ or ✗
skydock notify "Deploy finished" --style success --sound
skydock timer 25m "Deep work"
skydock chat new claude "Why is the checkout test flaky?" --folder ~/Projects/shop
```

It works from Shortcuts, Raycast and Alfred too, through `skydock://` links.
[All the commands →](docs/automation.md)

## Your data stays yours

- **On your Mac.** History, files, notes and chats are stored where other accounts on the Mac can't
  read them, and API keys are in your Keychain.
- **Online only when it needs to be.** SkyDock checks for updates once a day (you can turn that
  off) and shows album art from Spotify. Turn on agents, and it downloads the ones it manages.
  Agents and models talk straight to the providers you choose.
- **Easy to leave.** **Uninstall…** in **Settings → Privacy & Data** lists everything SkyDock
  stored or added, then removes it.

[Privacy](docs/privacy.md) · [Permissions](docs/permissions.md) · [Security policy](SECURITY.md)

## Questions

<details>
<summary><b>Is it really free?</b></summary>
<br>
Yes. SkyDock is free and open source. AI providers charge for their own plans and API keys, and
SkyDock adds nothing on top. With Ollama or LM Studio, models run on your Mac.
</details>

<details>
<summary><b>Do I need to be a developer?</b></summary>
<br>
No. Essentials is made for everyday use, and the developer features stay out of the way until you
switch them on.
</details>

<details>
<summary><b>Will it drain my battery?</b></summary>
<br>
Very little. SkyDock mostly waits for macOS to tell it that something changed, and the system
monitor and port list measure only while you're looking at them.
</details>

<details>
<summary><b>Something isn't working. Where do I look?</b></summary>
<br>
Start with the <a href="docs/faq.md">FAQ and troubleshooting</a>. Still stuck?
<a href="https://github.com/karimmattar/SkyDock/issues/new/choose">Open an issue</a>.
</details>

## Build it, change it, share it

```sh
git clone https://github.com/karimmattar/SkyDock.git && cd SkyDock
swift test                  # needs Xcode 16 or later
scripts/build-app.sh        # makes dist/SkyDock.app, a DMG and a ZIP
```

Ideas, bug reports and pull requests are welcome: [Contributing](CONTRIBUTING.md) ·
[Architecture](ARCHITECTURE.md) · [Design system](docs/DesignSystem.md) · [Releasing](RELEASING.md)

If SkyDock earns a place on your Mac, a ⭐ helps other people find it.

## License

[MIT](LICENSE). Free forever.

<sub>Pictures show SkyDock's own screens with sample data. SkyDock is an independent project and
isn't affiliated with Apple.</sub>
