# AI coding agents

<p align="center"><img src="images/tab-agents.png" width="720" alt="The Agents tab: Agent Hub chats, with Terminal beside Chats and Automations, next to today's usage, a 7-day chart and plan limits"></p>

See what **Claude Code**, **Codex** and **Gemini CLI** are doing in your terminal at a glance,
get a tap on the shoulder the moment one needs you, and know how much of your plan you've used
today, without a dashboard or an API key.

> Want SkyDock to run your agents, with chats, approvals in the notch and automations? See
> the [Agent Hub](agent-hub.md).

**Why you'll love it**
- Stop checking terminal tabs to see whether your agent is done.
- Answer permission prompts right away, so your agent doesn't sit idle.
- Run several agents across projects and always know which one needs you.
- See today's tokens and what they're worth, and when your limits reset.

## Follow agents in your terminal

<p align="center"><img src="images/agents-terminal.png" width="720" alt="The Agents tab's Terminal page: Claude Code needs you, Codex is editing a file, Gemini CLI is done"></p>

### Turn it on: one switch per agent

1. Open **Settings → AI → Terminal**.
2. Under **Terminal Sessions**, switch on **Claude Code**, **Codex** and/or **Gemini CLI**.
3. Start, or restart, your agent. That's it.

You turn this on in Settings only: the notch never changes your agents' settings on its own.

**What the switch does:** SkyDock adds a small hook to the agent's own settings file.

| Agent | Settings file |
|---|---|
| Claude Code | `~/.claude/settings.json` |
| Codex | `~/.codex/config.toml` |
| Gemini CLI | `~/.gemini/settings.json` |

- Your other settings stay exactly as they are, and the file is backed up first.
- Switch it off to take the hook out again.
- The hook finishes within 2 seconds and never holds up your agent, even when SkyDock isn't
  running.
- Gemini CLI keeps its hooks off until they're switched on, so SkyDock switches them on for you.
- Codex already sending its updates to another app? Both keep working: SkyDock passes every
  update on to that app. Switch SkyDock off and Codex's setting goes back to how it was.
- Moved SkyDock to another folder? It updates hooks that are already on when it next starts,
  so your agents never call a program that isn't there.

Prefer Terminal? `skydock install-hooks claude` (or `codex`, `gemini`, `all`) does the same,
and `--uninstall` takes the hooks out.

### What you'll see

| State | Means | You get |
|---|---|---|
| **Working** | The agent is thinking or using a tool | A spinner beside the notch, with what it's doing |
| **Needs you** | It's waiting for your answer or permission | A yellow banner and a sound |
| **Done** | It finished its turn | A green banner (for turns that took more than a few seconds) |
| **Error** | Something went wrong | A red banner |
| **Ready** | The session is open and waiting for your next prompt | — |

Each agent appears in its own colors. If you have its maker's Mac app installed (Claude,
Codex or ChatGPT, Gemini, or Cursor), SkyDock shows the agent with that app's icon.

Your sessions are on the **Terminal** page of the **Agents** tab, beside your Agent Hub
**Chats** and **Automations**. Hover over a session to:
- **Show folder** in Finder.
- **Open in editor**: Cursor, VS Code or Zed.
- **Dismiss** it.

Double-click a session to open it in your editor. The ✓ button clears finished sessions.

Hooks off, but an agent is running? The Terminal page still lists it, with a shortcut to
Settings so you can turn its hook on. Chats you run in the [Agent Hub](agent-hub.md) are never
listed here: they're on the Chats page.

### Other agents

Cursor, Aider, opencode, Copilot and others can report to SkyDock too. In the agent's hook or
notification settings, run `skydock agent-hook <name>` with the event on standard input. This
needs the [command line tool](automation.md#install-the-command-line-tool).

## Usage and limits

The **Usage** card on the right of the **Agents** tab shows your Claude Code and Codex use,
whether you run them in Terminal, in your editor or in the [Agent Hub](agent-hub.md):

| You see | What it tells you |
|---|---|
| **Today** | Tokens used today and their value at public API prices |
| **Last 7 days** | One bar per day, today highlighted |
| **Claude 5-hour window** | Tokens used in the current window, and when it resets |
| **Codex 5-hour and weekly limits** | How much of each plan limit is used, and when it resets |

When a Codex limit reaches 90%, a banner tells you, with the time it resets, so you can plan
around it instead of getting cut off mid-task.

<p align="center"><img src="images/banner-usage-limit.png" width="520" alt="Codex 5-hour limit almost reached: 92% used, resets at 9:56 PM"></p>

**How it works:** Claude Code and Codex already keep logs on your Mac. SkyDock reads them there,
only while the tab is open and briefly after an agent finishes. There's nothing to sign in to,
no API key, and nothing is sent anywhere.

**About the dollar figure:** it's what the same tokens would cost at public API prices. On a
subscription plan you pay your plan's price, so treat it as the value you're getting.

Prefer Terminal? `skydock usage` prints the same numbers, with daily, model and project
breakdowns (`--days 30` for a month, `--json` for scripts).

## Settings

<p align="center"><img src="images/settings-agents.png" width="680" alt="SkyDock Settings, AI page, Terminal: terminal sessions, notifications, and usage and limits"></p>

In **Settings → AI → Terminal** you can choose:

- **Terminal Sessions**: one switch each for Claude Code, Codex and Gemini CLI (off until you
  turn them on).
- **Alert when an agent needs your input**: a sound (and a tap on the trackpad, if haptic
  feedback is on) when a terminal session or an [Agent Hub](agent-hub.md) chat waits for you.
  The Agent Hub's approval card shows either way.
- **Banner when an agent finishes**: a banner when a session, a chat or an automation ends.
- **Play a sound**: whether those two make a sound.
- **Show token usage and plan limits**.
- **Warn when a Codex limit is almost used up**.

Everything except the Terminal Sessions switches is on by default.

## Permissions

None.

---

← [Developer tools](developer-tools.md) · [User Guide](README.md) · [Agent Hub](agent-hub.md) →
