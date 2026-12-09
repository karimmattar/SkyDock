# AI coding agents

<p align="center"><img src="images/tab-agents.png" width="720" alt="The Agents tab: three sessions (Needs you, Working, Done) and switches for Claude Code, Codex and Gemini CLI"></p>

See what **Claude Code**, **Codex** and **Gemini CLI** are doing at a glance, and get a tap on
the shoulder the moment one needs you.

**Why you'll love it**
- Stop checking terminal tabs to see whether your agent is done.
- Answer permission prompts right away, so your agent doesn't sit idle.
- Run several agents across projects and always know which one needs you.

<p align="center"><img src="images/banner-agent.png" width="520" alt="Claude Code needs you banner"></p>

## Turn it on: one switch per agent

1. Open the **Agents** tab (or **Settings → AI Agents**).
2. Under **Hooks**, switch on **Claude Code**, **Codex** and/or **Gemini CLI**.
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
- If Codex already runs another notification program, SkyDock leaves it alone and explains how
  to run both.

## What you'll see

| State | Means | You get |
|---|---|---|
| **Working** | The agent is thinking or using a tool | A spinner beside the notch, with what it's doing |
| **Needs you** | It's waiting for your answer or permission | An orange banner, a sound and a pulsing dot |
| **Done** | It finished its turn | A green banner (for turns that took more than a few seconds) |
| **Error** | Something went wrong | A red banner |
| **Ready** | The session is open and waiting for your next prompt | — |

<p align="center"><img src="images/activity-agent.png" width="520" alt="An agent working, shown beside the notch"></p>

In the Agents tab, hover over a session to:
- **Show folder** in Finder.
- **Open in editor**: Cursor, VS Code or Zed.
- **Dismiss** it.

Double-click a session to open it in your editor. **Clear finished** tidies the list.

No hooks yet? The tab still lists the agents running right now. Install the hooks for live
status.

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

## Permissions

None.

---

← [Developer tools](developer-tools.md) · [User Guide](README.md) · [Automation](automation.md) →
