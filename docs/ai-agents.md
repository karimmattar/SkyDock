# AI coding agents

<p align="center"><img src="images/tab-agents.png" width="720" alt="The Agents tab: three sessions (Needs you, Working, Done) beside today's usage, a 7-day chart and plan limits"></p>

See what **Claude Code**, **Codex** and **Gemini CLI** are doing at a glance, get a tap on
the shoulder the moment one needs you, and know how much of your plan you've used.

**Why you'll love it**
- Stop checking terminal tabs to see whether your agent is done.
- Answer permission prompts right away, so your agent doesn't sit idle.
- Run several agents across projects and always know which one needs you.
- See today's tokens, what they're worth and when your limits reset, without a dashboard or
  an API key.

<p align="center"><img src="images/banner-agent.png" width="520" alt="Claude Code needs you banner"></p>

## Turn it on: one switch per agent

1. Open the **Agents** tab (or **Settings → AI Agents**).
2. On the right of the tab, choose **Hooks**, then switch on **Claude Code**, **Codex** and/or
   **Gemini CLI**.
3. Start, or restart, your agent. That's it.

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

## What you'll see

| State | Means | You get |
|---|---|---|
| **Working** | The agent is thinking or using a tool | A spinner beside the notch, with what it's doing |
| **Needs you** | It's waiting for your answer or permission | A yellow banner, a sound and a pulsing dot |
| **Done** | It finished its turn | A green banner (for turns that took more than a few seconds) |
| **Error** | Something went wrong | A red banner |
| **Ready** | The session is open and waiting for your next prompt | — |

<p align="center"><img src="images/activity-agent.png" width="520" alt="An agent working, shown beside the notch"></p>

Each agent appears in its own colors. If you have its maker's Mac app installed (Claude,
Codex or ChatGPT, Gemini, or Cursor), SkyDock shows the agent with that app's icon.

In the Agents tab, hover over a session to:
- **Show folder** in Finder.
- **Open in editor**: Cursor, VS Code or Zed.
- **Dismiss** it.

Double-click a session to open it in your editor. **Clear finished** tidies the list.

No hooks yet? The tab still lists the agents running right now. Install the hooks for live
status.

## Usage and limits

The **Usage** side of the Agents tab shows your Claude Code and Codex use:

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

To turn the panel or the warning off, open **Settings → AI Agents → Usage & Limits**.

## Other agents

Cursor, Aider, opencode, Copilot and others can report to SkyDock too. In the agent's hook or
notification settings, run `skydock agent-hook <name>`. This needs the
[command line tool](automation.md#install-the-command-line-tool).

## Notifications

<p align="center"><img src="images/settings-agents.png" width="680" alt="SkyDock Settings, AI Agents page"></p>

In **Settings → AI Agents** you can choose:

- **When an agent needs your input** (on by default).
- **When an agent finishes** (on by default).
- **Play a sound** (on by default).
- **Show token usage and plan limits** (on by default).
- **Warn when a Codex limit is almost used up** (on by default).

## Permissions

None.

---

← [Developer tools](developer-tools.md) · [User Guide](README.md) · [Automation](automation.md) →
