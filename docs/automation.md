# Automation: the command line, links and long commands

Make the island part of your workflow. Scripts, terminals, Shortcuts, launchers and CI hooks
can show banners, follow progress, start timers and more.

**Why you'll love it**: start a build, go and do something else, and the notch tells you when
it's done and whether it worked.

## Install the command line tool

1. Open **Settings → General**.
2. Under **Command-line tool**, click **Install…**.

SkyDock adds `skydock` to `/usr/local/bin`, which may ask for your password. If you'd rather
not give it, SkyDock puts it in `~/.local/bin` instead.

Check it works:

```sh
skydock notify "Hello from the terminal" --style success
```

## Everyday commands

```sh
# A banner. Styles: info, success, warning, error
skydock notify "Deploy finished" --body "api v2.3.1 is live" --style success --sound

# Add an Open button that goes to a web page
skydock notify "PR ready for review" --url https://github.com/you/app/pull/42

# Follow a command beside the notch, then get ✓ or ✗ when it ends
skydock run -- npm test

# A progress ring, for your own scripts
skydock progress build 40 --title "Building"
skydock done build                      # or: skydock done build --failed

skydock timer 25m "Deep work"           # also: skydock pomodoro, skydock timer stop
skydock awake 2h                        # on | off | toggle | a duration
skydock shelf ./dist/*.dmg              # put files on the Shelf
skydock open clipboard                  # open the island on a tab
skydock bar "10 km to mi"               # open the Command Bar, optionally with a search
skydock usage                           # Claude Code and Codex tokens, value and limits
skydock status                          # what's going on right now
skydock help                            # everything else
```

With the [Agent Hub](agent-hub.md) on, `skydock chat`, `skydock approvals` and
`skydock automation` start and follow agents from Terminal too ([examples](agent-hub.md#from-terminal)).

<p align="center">
  <img src="images/activity-task.png" width="520" alt="npm test running beside the notch, with the elapsed time">
  <img src="images/banner-notify.png" width="520" alt="A success banner from a script">
</p>

If SkyDock isn't running, commands stop with exit code 69, so scripts can tell.
`skydock run` still runs your command and passes its exit code through.

## Get told when long commands finish

<p align="center"><img src="images/banner-command-finished.png" width="520" alt="A banner saying a command finished, with its duration and folder"></p>

Add one line to your shell's settings file and SkyDock tells you when a command that took
longer than 10 seconds finishes. The banner shows whether it worked, how long it took, and a
**Show** button that brings your terminal back to the front.

| Shell | Add this line | To this file |
|---|---|---|
| zsh (the macOS default) | `eval "$(skydock shell-init zsh)"` | `~/.zshrc` |
| bash | `eval "$(skydock shell-init bash)"` | `~/.bashrc` |
| fish | `skydock shell-init fish \| source` | `~/.config/fish/config.fish` |

**Settings → Features → Developer Tools** shows the line for your shell, with a **Copy** button.

- **Nothing pops up while you're looking at the terminal.** You only hear back when you've
  switched away. To change that, turn off **Only notify when the terminal isn't focused**.
- **Commands you stop with Ctrl-C** don't trigger a banner.
- **Prefer a different threshold?** Set `SKYDOCK_MIN_SECONDS`, for example
  `export SKYDOCK_MIN_SECONDS=30`.

## Links: Shortcuts, Raycast, Alfred and the browser

Most commands also work as `skydock://` links:

```text
skydock://notify?title=Backup%20done&style=success
skydock://timer?duration=10m&label=Tea
skydock://pomodoro
skydock://awake/2h
skydock://awake/off
skydock://open/clipboard
skydock://commandbar
```

Use them from:
- the **Open URLs** action in Shortcuts;
- a launcher such as Raycast or Alfred;
- `open "skydock://…"` in Terminal.

**Links are safe by design.** Any web page could open one, so links can only show a banner or
a live activity, start a timer or Keep Awake (for up to a day), open or close the island, a tab
or the Command Bar. They can't play sounds, add buttons, type into the Command Bar, open the
Mirror tab (it turns the camera on) or touch your files.

## AI usage from the terminal

```sh
skydock usage                          # today, the last 7 days, models, projects and limits
skydock usage --days 30                # a month
skydock usage --json                   # for scripts and dashboards
```

`skydock usage` reads Claude Code's and Codex's logs on this Mac directly, so it works even when
SkyDock isn't running. [More about AI usage →](ai-agents.md#usage-and-limits)

To follow coding agents you run in a terminal, turn on their hooks in Settings → AI → Agents → Terminal, or:

```sh
skydock install-hooks claude           # or codex, gemini, all
skydock install-hooks all --dry-run    # show the change without making it
skydock install-hooks codex --uninstall
```

[More about terminal sessions →](ai-agents.md#follow-agents-in-your-terminal)

To run agents from the terminal (chats, approvals and automations), see the
[Agent Hub](agent-hub.md#from-terminal).

---

← [Agent Hub](agent-hub.md) · [User Guide](README.md) · [Settings](settings.md) →
