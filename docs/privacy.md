# Privacy, data and uninstalling

SkyDock is built to keep your information on your Mac.

- **No account, no tracking, no analytics.**
- **Nothing leaves your Mac** except an optional once-a-day check for a new version. It asks
  GitHub for the latest release, with no personal information. Turn it off in **Settings →
  About**. When Spotify is playing, SkyDock also downloads the album art from Spotify, as
  Spotify's own app does. With the [Agent Hub](agent-hub.md) on, the agents you start talk to
  their own providers, as they do in Terminal, and a remote agent you add sees the chats you start
  with it. To install Claude Code, Codex and Gemini CLI, SkyDock downloads them from npm, and
  Node.js from nodejs.org if your Mac needs it. Those downloads send no personal information.
  [More →](agent-hub.md#skydock-installs-claude-codex-and-gemini-cli) The [LLM Gateway](gateway.md),
  when you turn it on, sends the requests your apps give it to the providers you added, and
  keeps only their token counts and costs, never what was said.
- **Other accounts can't read your data.** Clipboard history, the Shelf and Notes are stored in
  your Library folder with permissions that keep other user accounts on the Mac out. Like any
  file in your Library, apps you run yourself can read them.
- **Marked passwords are skipped.** Clipboard history ignores what password managers mark as
  secret, and apps you exclude. A password copied from an app that doesn't mark it is kept like
  any text, so pause recording when that matters ([how](clipboard.md#privacy)).
- **The camera is only on while the Mirror tab is open.**
- **Screen tools look only where you point.** Copy Text and Scan QR Code see only the area you
  select, read it on your Mac, and delete the capture straight away.
- **AI usage stays local.** The usage panel reads the logs Claude Code and Codex already keep on
  your Mac; no sign-in, no API key, nothing sent. Terminal session status goes from your
  agents' hooks to SkyDock over a socket only your account can open.
- **Copied links can be cleaned** of tracking tags, and the clipboard can empty itself after a
  few minutes or when you lock the screen ([how](clipboard.md#privacy)).
- **Every permission is optional** ([what each one does](permissions.md)).
- **Open source**: anyone can read exactly what SkyDock does.

## What SkyDock keeps

**Settings → Privacy & Data** lists everything, with sizes and a **Show in Finder** button.

| What | Where |
|---|---|
| Clipboard history, Shelf, Notes, and Agent Hub chats and automations | `~/Library/Application Support/SkyDock` |
| Settings | `~/Library/Preferences/app.skydock.SkyDock.plist` |
| Caches and window positions | Your Library's Caches and Saved Application State folders |
| Crash reports, if any | `~/Library/Logs/DiagnosticReports` |
| Agent Hub worktrees, the agent service's logs, the agents SkyDock installed, and adapters you put in `bin` | `~/.skydock` |
| Agent Hub API keys and tokens | Your Keychain |

It also lists anything SkyDock added to your Mac:
- Open at Login.
- The `skydock` command.
- Coding-agent hooks you turned on in Settings → AI → Agents → Terminal, and their backups.
- Shell lines for long-command alerts.

<p align="center"><img src="images/settings-privacy.png" width="680" alt="SkyDock Settings, Privacy & Data page"></p>

## Move your settings to another Mac

1. On your current Mac, open **Settings → Privacy & Data** and click **Export…**.
2. On the new Mac, click **Import…** and choose the file.

If the file adds Quick Actions, SkyDock lists them and asks before adding any. Only the
settings move; clipboard history, the Shelf and Notes stay where they are.

## Start fresh

In **Settings → Privacy & Data**, click **Erase…** next to **Erase All Data**. It removes everything
SkyDock stored and added, then restarts it as if it were newly installed.

## Uninstall SkyDock

The thorough way, which leaves nothing behind:

1. Open **Settings → Privacy & Data**.
2. Next to **Uninstall SkyDock**, click **Uninstall…**.
3. Read the list of what will be removed, then click **Uninstall**.

<p align="center">
  <img src="images/uninstall-confirm.png" width="560" alt="The Uninstall SkyDock confirmation, listing everything that will be removed">
</p>

SkyDock then shows each step as it goes:
- Turns off Open at Login.
- Stops the Agent Hub's agent service and removes its keys from your Keychain.
- Removes the `skydock` command, SkyDock's hooks in your coding agents' settings and its line
  from your shell files. Your own settings in those files stay.
- Resets its privacy permissions.
- Moves itself to the Trash.
- Deletes its data the moment it quits.

If a step needs an administrator, macOS asks for your password once.

Added SkyDock's plugin to Claude for Cowork tasks? It lives on your Claude account, so remove
it in Claude under **Customize → Plugins**. Until you do, it does nothing: without SkyDock on
the Mac, its hook exits straight away.

<p align="center">
  <img src="images/uninstall-progress.png" width="560" alt="Uninstall in progress, with each step ticked off">
</p>

From Terminal, `skydock uninstall` opens the same confirmation, and `skydock uninstall --erase`
opens **Erase All Data**. For scripts and device management, the app can do it without asking:

```sh
"/Applications/SkyDock.app/Contents/MacOS/SkyDock" --uninstall         # list what would go
"/Applications/SkyDock.app/Contents/MacOS/SkyDock" --uninstall --yes   # remove it all
```

**Already dragged SkyDock to the Trash?** Install it again, then uninstall it from Settings.
It finds everything the earlier copy left behind.

---

← [Settings](settings.md) · [User Guide](README.md) · [FAQ and troubleshooting](faq.md) →
