# AI coding agents

<p align="center"><img src="images/tab-agents.png" width="720" alt="The Agents tab: Agent Hub chats, with Terminal beside Chats and Automations, next to today's usage, a 7-day chart and plan limits"></p>

See what **Claude Code**, **Codex**, **Gemini CLI** and other agents are doing in your terminal,
your editor or the Antigravity app at a glance,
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
2. Under **Terminal Sessions**, switch on the agents you use. Only agents that have run on this
   Mac are listed.
3. Start, or restart, your agent. That's it.

You turn this on in Settings only: the notch never changes your agents' settings on its own.

**What the switch does:** SkyDock adds a small hook to the agent's own settings file.

| Agent | Where it runs | Settings file | Shows |
|---|---|---|---|
| Claude Code | Terminal, your editor, Claude's **Code** tab | `~/.claude/settings.json` | Every state |
| Codex | Terminal, the Codex app | `~/.codex/hooks.json` | Every state |
| Gemini CLI | Terminal | `~/.gemini/settings.json` | Every state |
| Copilot CLI | Terminal | `~/.copilot/hooks/skydock.json` (its own file) | Every state |
| Qwen Code | Terminal | `~/.qwen/settings.json` | Every state |
| Droid | Terminal | `~/.factory/settings.json` | Every state |
| Antigravity | The app, the IDE and `agy` | `~/.gemini/config/hooks.json` | Working, done, error |
| Cursor | The editor and `cursor-agent` | `~/.cursor/hooks.json` | Working, done, error |
| Windsurf | The editor (now Devin Desktop) | `~/.codeium/windsurf/hooks.json` | Working, done |

Antigravity, Cursor and Windsurf don't tell their hooks when they're waiting for you, so they
never show **Needs you**. Claude's chats, the Gemini app and ChatGPT have no hooks, so SkyDock
can't follow them.

### Claude's Cowork tasks

Cowork doesn't read `~/.claude/settings.json`: it runs hooks only from plugins, on your Mac.
SkyDock makes that plugin for you, and you add it to Claude once.

1. In **Settings → AI → Terminal**, click **Make Plugin…** beside **Claude Cowork**. SkyDock
   saves **SkyDock for Claude.zip** in Downloads and opens Claude's plugin page.
2. In Claude, choose **Add → Upload plugin** and pick the zip.

Cowork tasks then show in the notch as Claude Code sessions: working, needs you and done. The
plugin stays on your Claude account, so it also reaches Claude Code in Terminal; SkyDock
counts each session once. On a Mac without SkyDock it does nothing. To stop, remove it in
Claude under **Customize → Plugins**.

Prefer Terminal? `skydock cowork-plugin` writes the same zip (`--output` to put it elsewhere).

- Your other settings stay exactly as they are, and the file is backed up first.
- Switch it off to take the hook out again.
- The hook finishes within 2 seconds and never holds up your agent, even when SkyDock isn't
  running.
- Gemini CLI keeps its hooks off until they're switched on, so SkyDock switches them on for you.
- Codex before 0.124 has no hooks, only a `notify` setting in `~/.codex/config.toml`, so it
  shows only finished turns. Already sending those to another app? Both keep working: SkyDock
  passes every update on to that app. Once Codex has hooks, switching SkyDock on again moves it
  to `hooks.json` and puts your `notify` setting back as it was.
- Moved SkyDock to another folder? It updates hooks that are already on when it next starts,
  so your agents never call a program that isn't there.

Prefer Terminal? `skydock install-hooks claude` (or `codex`, `gemini`, `copilot`, `qwen`,
`droid`, `antigravity`, `cursor`, `windsurf`, `all`) does the same, and `--uninstall` takes
the hooks out.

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

Aider, opencode, Kiro, Cline and others can report to SkyDock too. In the agent's hook or
notification settings, run `skydock agent-hook <name>` with the event on standard input (add
`--event <name>` when the event doesn't say which one it is). This needs the
[command line tool](automation.md#install-the-command-line-tool).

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

- **Terminal Sessions**: one switch for each agent that has run on this Mac (off until you
  turn it on).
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
