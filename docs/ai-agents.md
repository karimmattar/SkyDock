# AI usage & limits

<p align="center"><img src="images/tab-agents.png" width="720" alt="The Agents tab: Agent Hub chats beside today's usage, a 7-day chart and plan limits"></p>

Know how much of your **Claude Code** and **Codex** plans you've used today, what that work
is worth, and when your limits reset, without a dashboard or an API key.

> Want SkyDock to run your agents, with chats, approvals in the notch and automations? See
> the [Agent Hub](agent-hub.md).

**Why you'll love it**
- See today's tokens and what they're worth at a glance.
- Know when your 5-hour window or weekly limit resets.
- Get a heads-up before a Codex limit cuts you off in the middle of a task.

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
only while the tab is open and briefly after an Agent Hub chat finishes. There's nothing to
sign in to, no API key, and nothing is sent anywhere.

**About the dollar figure:** it's what the same tokens would cost at public API prices. On a
subscription plan you pay your plan's price, so treat it as the value you're getting.

Prefer Terminal? `skydock usage` prints the same numbers, with daily, model and project
breakdowns (`--days 30` for a month, `--json` for scripts).

## Settings

<p align="center"><img src="images/settings-agents.png" width="680" alt="SkyDock Settings, AI Agents page: notifications, and usage and limits"></p>

In **Settings → AI Agents** you can choose:

- **When an agent needs your input** and **When an agent finishes**: banners for
  [Agent Hub](agent-hub.md) chats (on by default).
- **Play a sound** (on by default).
- **Show token usage and plan limits** (on by default).
- **Warn when a Codex limit is almost used up** (on by default).

## Coming from an earlier SkyDock?

SkyDock 2.0 and earlier could add hooks to Claude Code, Codex and Gemini CLI to show
Terminal sessions in the notch. The [Agent Hub](agent-hub.md) replaces them: it runs the
agents itself, with approvals in the notch.

When SkyDock starts, it takes those hooks out of `~/.claude/settings.json`,
`~/.codex/config.toml` and `~/.gemini/settings.json`. Everything else in those files stays as
it is. If Codex was passing its updates to another app through SkyDock, that app's setting is
put back as it was.

## Permissions

None.

---

← [Developer tools](developer-tools.md) · [User Guide](README.md) · [Agent Hub](agent-hub.md) →
