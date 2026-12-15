# Agent Hub

<p align="center"><img src="images/agents-hub.png" width="720" alt="The Agents tab with the Agent Hub on: chats grouped by project, one waiting for an answer"></p>

Run **Claude**, **GPT** (Codex), **Gemini** and **Antigravity** from SkyDock. Start a chat in
any project folder, answer what an agent asks from the notch with one keystroke, and schedule
agents to work for you. Chats keep running when SkyDock restarts.

**Why you'll love it**
- One list for every agent and every project, with search.
- Approve a command or an edit without leaving the app you're in.
- Automations that review, triage and summarize on a schedule, when files change, on a
  shortcut or from a webhook, each in its own copy of your repository.
- Your agents can use SkyDock too: list chats, hand a task to another agent, or show a card in
  the notch.

## The agents

SkyDock runs each agent through the open Agent Client Protocol.

| Agent | What runs | Where it comes from | Sign in |
|---|---|---|---|
| **Claude** | Claude Code | SkyDock installs it | Run `claude` in Terminal once and sign in, or save an Anthropic API key in SkyDock |
| **GPT** | Codex | SkyDock installs it | Run `codex login` in Terminal, or save an OpenAI API key in SkyDock |
| **Gemini** | Gemini CLI | SkyDock installs it | Save a Gemini API key in SkyDock ([get one from Google AI Studio](https://aistudio.google.com/apikey)) |
| **Antigravity** | Antigravity CLI | You install it from Google (below) | Run `agy` in Terminal once and sign in with Google, or use the same Gemini API key |

### SkyDock installs Claude, Codex and Gemini CLI

When you turn the Agent Hub on, SkyDock installs these three at the versions this release of
SkyDock was tested with, and updates them when you update SkyDock.

- **Exactly what was tested.** Each comes from npm with a lockfile, so the same packages are
  installed on every Mac. Each package is checked against its fingerprint, and none of them
  runs an install script.
- **Node.js.** The agents run on Node.js. SkyDock uses yours if it's version 22 or later.
  Otherwise it downloads Node.js from nodejs.org, checks it, and keeps it for SkyDock only.
- **Size.** The first install downloads about 850 MB, most of it Claude Code and Codex
  themselves, into `~/.skydock`. If SkyDock needs its own Node.js, that adds about 200 MB.
- **You decide.** **Settings → Agent Hub → Agents** shows each agent's version and progress.
  To install only when you click **Install**, switch off **Install and update agents for me**.
- **Your own copy.** To run a version you installed yourself, put it (or a link to it) in
  `~/.skydock/bin`. SkyDock uses it instead of its own.

### Install Antigravity

Antigravity's CLI comes from Google and keeps itself up to date. Install it in Terminal:

```sh
curl -fsSL https://antigravity.google/cli/install.sh | bash
```

Then run `agy` once and sign in with your Google account. SkyDock finds it the next time you
click **Check**.

> **Gemini with a Google account.** Google no longer offers Gemini CLI with a personal Google
> sign-in. To use your Google account, choose **Antigravity**. For Gemini CLI, save a Gemini API
> key; Antigravity can use the same key.

## Turn it on

<p align="center"><img src="images/settings-agent-hub.png" width="680" alt="Settings, Agent Hub page: the service is running and all three agents are ready"></p>

1. Open **Settings → Agent Hub** and switch on **Run agents from SkyDock**.
2. If macOS asks, allow SkyDock in **System Settings → General → Login Items**. This lets
   SkyDock's agent service start on its own, so chats and automations keep going while
   SkyDock restarts or updates.
3. Under **Agents**, SkyDock installs Claude, Codex and Gemini CLI; each shows its progress.
   Then click **Check All**. Each agent shows **Ready**, or what it still needs.
4. Optional: pick a **Default model** for each agent. New chats and automations start with
   it; until you pick one, each agent uses its own default.

**API keys.** Click **Add API Key…** beside an agent, or run `skydock providers key claude`
in Terminal. The key goes to your Keychain and is given only to that agent, only when it
starts. It never appears in a settings file or a log. Gemini and Antigravity share the Gemini
API key.

## Chats

### Start a chat

<p align="center"><img src="images/agents-new-chat.png" width="460" alt="New Chat: agent, folder, permissions, model, MCP tools and the first message"></p>

- **From the notch:** open the **Agents** tab, then click **New Chat** (the pencil).
- **From the Agents window:** press **⌘N**.
- **From the [Command Bar](command-bar.md):** type `new agent chat`.

Then choose:

| Field | What it means |
|---|---|
| **Agent** | Claude, GPT, Gemini or Antigravity, or a [remote agent](#remote-agents) |
| **Folder** | The project the agent works in. **Recent** lists the last ones you used. |
| **Permissions** | What the agent may do without asking, such as **Ask first**, **Accept edits** or **Plan only**. The choices come from the agent itself. |
| **Model** | Which model the agent uses. **Default** is the one you picked in Settings, or the agent's own. Listed once the agent has been checked. |
| **MCP tools** | Which [tool profile](#mcp-tools) the agent gets |
| **First message** | What you'd like done. **Attach…** adds files or screenshots. |

### Drop files on it

- **On the notch:** with the Agents tab open, drop files, a screenshot or a folder. A new
  chat opens with them attached; a folder becomes the chat's folder.
- **On a chat in the list:** the files are added to that chat's next message.
- **From the [Shelf](shelf.md):** drag a file onto **Ask an Agent**, or right-click it and
  choose **Ask an Agent…**

### Work in a chat

<p align="center"><img src="images/agents-window-chat.png" width="720" alt="The Agents window: a chat with its plan, tool calls, an answer with code, and a permission request"></p>

Click a chat to open it in the **Agents window**. You see everything the agent does: its
answers, its thinking (folded away), its plan, each tool it uses with the files and output, and
every request it made with your answer.

| To… | Do this |
|---|---|
| Send a message | Type, then **⌘↵** |
| Stop the agent | **Stop**, or **⌘.** |
| Change what it may do | The permissions menu in the chat's header |
| Switch models | The model menu in the chat's header. The next message uses the new model. |
| Try another direction without losing this one | **⋯ → Fork** |
| Pick up a chat after a restart | **⋯ → Resume** |
| Keep a copy | **⋯ → Copy Transcript** (Markdown) |
| Rename, archive or show the folder | Right-click the chat in the list. A name you give stays, even when the agent suggests its own. |

Search finds chats by title, project, agent or last message. The list groups chats by
project or by date; switch with the button beside the search field.

**Deleting a chat** removes its transcript from your Mac, and asks the agent to delete its own
copy where the agent supports that.

## Approvals in the notch

<p align="center"><img src="images/approval.png" width="560" alt="Claude asks to run npm test: Deny, Allow Session and Allow Once, with their shortcuts"></p>

When an agent wants to run a command, edit a file or use a tool, the notch opens a card that
says which agent, which project, and exactly what it wants to do.

| Answer | Shortcut | What happens |
|---|---|---|
| **Allow Once** | ⌘↵ | This request goes ahead |
| **Allow Session** | ⇧⌘↵ | This request, and the same kind of request, go ahead for the rest of the chat |
| **Deny** | ⌘⌫ | The agent is told no and carries on without it |

- With Claude, **Allow Session** on a file edit switches the chat to **Accept edits**: for
  the rest of the chat, Claude edits files and runs simple file commands (such as `mkdir`,
  `mv` or `rm`) without asking. To be asked again, choose another mode in the permissions menu
  in the chat's header.
- The shortcuts work from any app, and only while the card is showing.
- The Allow buttons wait a moment after the card appears, so a keystroke meant for something
  else can't approve anything.
- Several agents waiting? They queue up, oldest first, and the card shows **1 of 3**.
- Prefer clicking? Switch off **Answer with keyboard shortcuts** in **Settings → Agent Hub**.

## In the notch

<p align="center"><img src="images/activity-agent-hub.png" width="560" alt="One badge per agent at work and 2 running, 1 waiting; hovering shows the chat that needs you"></p>

While agents work, the notch shows one badge per agent: a spinning ring while it works, yellow
while it waits for you, and a count such as **2 running · 1 waiting**. Hover to see the chat
that matters most.

<p align="center"><img src="images/banner-agent-finished.png" width="560" alt="Claude finished: payments-api, with a View Output button"></p>

When a chat or an automation finishes, or fails, a banner says so for a few seconds. **View
Output** opens the chat. Turn it off with **Banner when an agent finishes** in **Settings →
Agent Hub**.

## Automations

<p align="center"><img src="images/agents-window-automation.png" width="720" alt="An automation that reviews commits on weekdays at 6:00 PM, with its last three runs"></p>

An automation is a prompt that runs by itself. Create one in the Agents window: choose
**Automations**, then **New Automation** in the toolbar.

### What it does

Give it a name, an agent, a folder and a prompt, and optionally a model (otherwise it uses the
agent's default model). The prompt can include:

| Placeholder | Becomes |
|---|---|
| `{{date}}`, `{{time}}`, `{{datetime}}` | When the run starts |
| `{{project}}`, `{{workspace}}` | The folder's name, and its full path |
| `{{automation}}`, `{{trigger}}` | The automation's name, and what started it |
| `{{input}}` | Text sent with a webhook, **Run**, or another agent |
| `{{changed_files}}` | The files that changed (folder triggers) |

### When it runs

| Trigger | Runs |
|---|---|
| **By hand** | From the Agents tab, the Agents window, the [Command Bar](command-bar.md), `skydock automation run`, or another agent |
| **Schedule** | On a schedule you pick from **Presets** or write in cron form (`0 9 * * 1-5` is weekdays at 9:00), in your time zone |
| **Shortcut** | When you press the shortcut you record, in any app, while SkyDock is open |
| **Folder changes** | When files in a folder change, after a quiet moment (2 seconds by default), at most once every 30 seconds |
| **Webhook** | When an app on this Mac sends a request to its address, with its own token. The text or JSON sent becomes `{{input}}`. |

Run an automation now, or pause it, from the Agents tab or the Agents window. Each run is
listed with when it started, how long it took and how it ended, and a running one shows its
output live.

### Safety

Nobody is watching an automation, so you decide up front what it may do:

| Approvals | The agent may |
|---|---|
| **Read only** (the default) | Read, search and fetch. Edits and commands are refused. |
| **Allow edits (in its own worktree)** | Edit files in its own copy, and run only the commands and MCP servers you list, such as `git status, npm test, mcp:github` |
| **Ask me** | Ask you in the notch. Unanswered requests are refused after 5 minutes. |
| **Refuse everything** | Nothing beyond answering |

- **Its own git worktree** (the default): each run works in a fresh copy of your repository at
  its latest commit, in `~/.skydock/worktrees`, so your working folder is never touched. A run
  that changed nothing removes its copy. Use **Show Changes** to look at what it did, and
  **Discard** when you're done.
- **Time limit**: a run that takes longer is stopped (15 minutes by default).
- **Your Mac stays awake** while agents work, and can sleep again as soon as they finish.

## MCP tools

MCP servers give agents extra tools, such as your issue tracker or a database. Add them once in
**Settings → Agent Hub → MCP servers**, as a command or a web address. Then group them into
**profiles** (for example, "DB Read-Only") and pick a profile per chat or automation. The
profile marked as default is used when you don't choose one.

Tokens a server needs can come from **Secrets**: saved in your Keychain and passed only to that
server when it starts.

### SkyDock's own tools

Every profile can include SkyDock's own tools, so your agents can work with each other:

| Tool | What an agent can do with it |
|---|---|
| `skydock_list_chats`, `skydock_get_chat` | See your chats and read one |
| `skydock_create_chat`, `skydock_delete_chat` | Start a chat, and delete chats it started (never yours) |
| `skydock_dispatch_task` | Hand a task to Claude, GPT, Gemini or Antigravity, and wait for the answer if it likes |
| `skydock_run_automation` | Run one of your automations |
| `skydock_notify_island` | Show a short card in the notch |

Other apps on your Mac can use these tools too: point them at `skydock mcp`, or at the
address and token shown under **SkyDock's MCP tools** in Settings. The address only answers on
this Mac, and only with the token. **New Token** replaces it.

## Remote agents

SkyDock speaks A2A, the open protocol agents use to talk to each other.

- **Use a remote agent:** in **Settings → Agent Hub → Remote agents**, click **Add Remote
  Agent…** and enter its address. It then appears in **New Chat** and in automations.
- **Share your automations:** switch on **Accept A2A requests**. Automations you mark **Offer
  it to remote agents (A2A)** can then be started by other agents with the token shown. It
  answers only on this Mac unless you also switch on **Reachable from other devices on your
  network**.

## From Terminal

Everything also works from the [command line tool](automation.md#install-the-command-line-tool):

```sh
skydock chat new claude "Find out why the checkout test is flaky" --folder ~/Projects/shop --wait
skydock chat new gpt "Summarize the open TODOs" --model gpt-6-luna --title "TODO sweep"
skydock chat list                      # every chat, with its status
skydock chat model 3f2a9c1e            # the models this chat's agent offers
skydock chat model 3f2a9c1e sonnet     # switch it
skydock approvals                      # what's waiting for you
skydock approve 3f2a9c1e --session     # or: skydock deny 3f2a9c1e
skydock automation run "Nightly review" --input "Focus on payments"
skydock automation discard 9b1c42d0    # throw away a run's worktree
skydock chat new antigravity "Explain the build script" --folder ~/Projects/shop
skydock providers --check              # which agents are installed and signed in
skydock providers install              # install or update the agents SkyDock looks after
skydock providers install gpt --force  # reinstall one
skydock providers auto-install off     # install only when you ask
skydock providers model gpt gpt-6-luna # the model new GPT chats start with
skydock daemon status                  # the agent service
```

Run `skydock help` for the full list. To add an automation from a file:

```sh
skydock automation add review.json
```

```json
{
  "name": "Nightly review",
  "provider": "claude",
  "workspacePath": "/Users/you/Projects/shop",
  "promptTemplate": "Review today's commits in {{project}} and list anything risky.",
  "model": "sonnet",
  "trigger": "cron",
  "triggerConfig": { "expression": "0 18 * * 1-5" }
}
```

`model` is optional. Model names are the agent's own: `skydock providers model claude` lists
them.

## Your data

- Chats, automations and their runs stay on your Mac, in a database in
  `~/Library/Application Support/SkyDock`. Worktrees, the agents SkyDock installs, its
  Node.js (if it needed one) and the agent service's logs are in `~/.skydock`. Only your
  account can read either.
- Installing the agents downloads them from npm (registry.npmjs.org) and, if needed, Node.js
  from nodejs.org. Nothing about you is sent with those downloads.
- API keys and tokens live in your Keychain.
- SkyDock doesn't send your chats anywhere. Each agent talks to its own provider, as it does
  when you use it in Terminal, and a remote agent you add sees only the chats you start with
  it.
- [Uninstalling SkyDock](privacy.md#uninstall-skydock) stops the agent service and removes
  its chats, `~/.skydock` and SkyDock's Keychain items.

## If something isn't right

| You see | Try this |
|---|---|
| "The agent service isn't running" | **Settings → Agent Hub → Restart**. Still stuck? **Show Log**. |
| An agent shows **Not installed** | Click **Install** beside it. For Antigravity, [install it from Google](#install-antigravity), then click **Check**. |
| An install failed | Check your internet connection, then click **Try Again**. What npm said is in `~/.skydock/logs/adapters.log`. |
| Gemini says "This client is no longer supported" | Gemini CLI no longer takes a personal Google sign-in. Save a Gemini API key, or use Antigravity. |
| An agent **needs you to sign in** | Sign in from Terminal, or add an API key |
| An agent "runs with … which isn't there any more" | The program it needs (usually Node.js) moved or was removed. Click **Install** (or reinstall your own copy), then **Check**. |
| GPT answers that its model isn't supported, or a chat says it "didn't switch to the model" | That model isn't available to your account. Pick another one in the chat's model menu, and set a **Default model** in Settings. |
| An automation says it isn't in a git repository | Choose **The folder itself** under **Isolation**, or use a repository |

## Permissions

None. SkyDock asks for no extra macOS permission. macOS may ask you to allow it under **Login
Items** (see [Turn it on](#turn-it-on)).

---

← [AI usage & limits](ai-agents.md) · [User Guide](README.md) · [Automation](automation.md) →
