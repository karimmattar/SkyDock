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
- Hand a piece of work from one agent to another with a short summary instead of the whole
  conversation, and let them share notes and files as they go.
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
- **You decide.** **Settings → AI → Agents** shows each agent's version and progress.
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

<p align="center"><img src="images/settings-agent-hub.png" width="680" alt="Settings, AI page, Agents: the service is running and Claude, GPT, Gemini and Antigravity are ready"></p>

1. Open **Settings → AI → Agents** and switch on **Run agents from SkyDock**.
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

### Sign in with your own account

When Claude, GPT or Antigravity shows **Needs sign-in or an API key**, click **Sign In…**
beside it. Terminal opens with the agent's own sign-in (`claude /login`, `codex login` or
`agy`). Sign in there, then click **Check**. From Terminal: `skydock providers sign-in claude`.

### Subscription or API key

Have both a plan (your Claude, ChatGPT or Google sign-in) and an API key? Once a key is saved,
two menus appear under that agent (every agent has them, for SkyDock's models):

| Menu | Choose |
|---|---|
| **Chats sign in with** | **API key if saved, else my sign-in** (the default), **My subscription sign-in**, **API key**, or **SkyDock's models** |
| **Automations sign in with** | The same choices, for runs nobody watches |
| **SkyDock model** | With **SkyDock's models**: where the agent's model requests go, such as `skydock/smart`; or the agent's own models |

For example, keep your chats on your plan and bill automations to the API key. With **My
subscription sign-in**, SkyDock doesn't pass the key, and also removes provider keys set in
your shell (such as `ANTHROPIC_API_KEY` or `OPENAI_API_KEY`), so the agent can't fall back to
one. With **API key**, nothing runs until a key is saved. From Terminal:
`skydock providers auth claude automations api-key`.

With **SkyDock's models**, the agent (Claude Code, Codex, Gemini CLI or Antigravity) sends its
model requests to your [LLM Gateway](gateway.md#claude-code-codex-gemini-cli-and-other-apps)
instead, so its chats use your routes, fallback, limits and usage log, and can run on any
provider you added. Turn on **Share with apps on this Mac** in **Settings → AI → Models** first.
Pick a **SkyDock model** (a route such as `skydock/smart`) to send everything there. Left
alone, Claude Code's and Codex's own models go to the providers that list them (a model you pick
in a chat still wins for that chat), and Gemini CLI and Antigravity use **Auto**, since they
also call internal models no provider lists. For Antigravity, SkyDock passes a copy of your
Antigravity settings with the Gemini API as its provider (in
`~/.gemini/antigravity-cli/skydock-models/`); your own settings file isn't changed. From
Terminal: `skydock providers auth gemini chats gateway --model skydock/smart`.

The New Chat sheet shows what the agent runs on (**Runs on**), so there's nothing to choose
again for each chat.

## Chats

### Start a chat

The Agents window opens on one box: **What should we work on?** Type, pick who answers from the
first chip under the box, and press **↵**.

<p align="center"><img src="images/agents-start.png" width="680" alt="The Agents window's start screen: a message box with the model chip, and three starters under it"></p>

- **A model through your [LLM Gateway](gateway.md)** (`Auto`, a route such as `smart`, or any
  provider's model): a chat with **no folder**, for questions, writing and explanations. It
  uses the providers, keys, routes and limits in **Settings → AI → Models**, whether or not the
  gateway's own address is switched on. Attach images or text files to ask about them. These
  chats are listed under **No folder**. By default they have no tools; to give one tools, see
  [Tools in chats with a model](#tools-in-chats-with-a-model). The folder chip reads **No
  folder**: choosing a folder from it switches to an agent (the folder's project's agent, or the
  one you last used in a folder), since a model can't work in a folder.
- **An agent** (Claude, GPT, Gemini or Antigravity): it works in the folder the second chip
  shows, and asks before it edits files or runs commands. **More Options…** in the first
  chip opens the full New Chat sheet below.

<p align="center"><img src="images/agents-gateway-chat.png" width="680" alt="A chat through the gateway: the model in the toolbar, the question and a Markdown answer with a table"></p>

The full sheet:

<p align="center"><img src="images/agents-new-chat.png" width="460" alt="New Chat: agent, what it runs on, folder, permissions, model, MCP tools and the first message"></p>

- **From the notch:** open the **Agents** tab, then click **New Chat** (the pencil).
- **From the Agents window:** press **⌘N** for the start screen.
- **From the [Command Bar](command-bar.md):** type `new agent chat`.

Then choose:

| Field | What it means |
|---|---|
| **Agent** | Claude, GPT, Gemini or Antigravity, or a [remote agent](#remote-agents) |
| **Runs on** | What the agent's chats use: its own sign-in, an API key, or **SkyDock's models** (with the **SkyDock model** you picked). You choose it once per agent in **Settings → AI → Agents**; **Change…** opens it ([more](#subscription-or-api-key)). |
| **Folder** | The project the agent works in. **Recent** lists the last ones you used. |
| **Permissions** | What the agent may do without asking, such as **Ask first**, **Accept edits** or **Plan only**. The choices come from the agent itself. |
| **Model** | Which model the agent uses. **Default** is the one you picked in Settings, or the agent's own. Listed once the agent has been checked, and hidden when a **SkyDock model** takes every request. |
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

<p align="center"><img src="images/agents-code-diff.png" width="600" alt="A coloured Swift code block, and an edit to checkout.test.ts shown as a diff with removed lines in red and added lines in green"></p>

Click a chat to open it in the **Agents window**. You see everything the agent does: its
answers with headings, lists, tables and code (coloured for Swift, TypeScript and JavaScript,
Python, Go, Rust, Kotlin and Java, C and C++, shell, Ruby, PHP, SQL, JSON and YAML; each code
block has **Copy**), its plan with what's done, and every request it made with your answer. The
steps in between (files it read, commands it ran, its thinking) fold into one line such as
**Read 3 files, ran 2 commands**; click it to see each step with its files and output. A file
the agent edited shows how many lines it added and removed (**+4 −1**); click it to see the
change, with removed lines in red and added ones in green. A request waiting for you shows in the
chat with **Deny**, **Allow Session** and **Allow Once**.

The chat's controls are in the window's toolbar. Under the chat's name it shows the agent, the
folder, what the agent is doing, and, when the agent reports them, how full its context is and
what the chat has cost so far. You type in the message box at the bottom of the chat.

| To… | Do this |
|---|---|
| Send a message | Type, then **↵** (also **⌘↵**). **⇧↵** starts a new line. |
| Bring back your last message | **↑** in an empty message box, or right-click a message → **Edit and Send Again** |
| Get a different answer (chats with a model) | **New Answer** under the last answer, or right-click it. The new answer replaces the old one in what the model remembers; the old one stays in the transcript. |
| Copy an answer | Hover over it and click the copy button, or **Copy** under the last answer |
| Try again after an error | **Try Again** on the error |
| Attach files | Drop them on the message box, paste them, or click the paper clip. A pasted screenshot is attached as an image. |
| Stop the agent | **Stop**, or **⌘.** |
| Change what it may do | The permissions menu in the toolbar |
| Switch models | The model menu in the toolbar. The next message uses the new model. |
| Hand the work to another agent | **Hand Off** in the toolbar ([below](#hand-off-to-another-agent)) |
| See what agents noted and saved | **Notes & Files** in the toolbar, the button with a panel on the right ([below](#notes-and-files-agents-share)) |
| Try another direction without losing this one | **⋯ → Fork** |
| Pick up a chat after a restart | **⋯ → Resume** |
| Keep a copy | **⋯ → Copy Transcript** or **Save Transcript…** (Markdown) |
| Rename, archive or show the folder | **⋯ → Rename…**, **Archive** or **Show Folder in Finder**, or right-click the chat in the list. A name you give stays, even when the agent suggests its own. |

Scrolled up to read? New output doesn't pull you down; **Jump to latest** takes you back.

Search, at the top of the list, finds chats by title, project, agent or last message, and
by words in your messages and the answers (from two letters, archived chats included).

Press **⌘K** anywhere in the window to search every chat (titles first, then projects, agents
and the words in each conversation) and run a command such as **New Chat**, **New
Automation**, **Quick Ask** or **LLM Gateway Settings**. Use **↑** and **↓** to choose,
**↵** to open, and **Esc** to close.

<p align="center"><img src="images/agents-search.png" width="560" alt="The ⌘K search: recent chats and commands"></p> The
list groups chats by project or by date; switch with the button beside **Chats** and
**Automations**. **⌘N** starts a new chat, or a new automation while you're in Automations.

**Deleting a chat** removes its transcript from your Mac, and asks the agent to delete its own
copy where the agent supports that.

### Quick Ask from any app

<p align="center"><img src="images/quick-ask.png" width="600" alt="Quick Ask under the notch: a question about 14 lines selected in Xcode, and the answer with code"></p>

Press <kbd>⌃⌥A</kbd> in any app to ask a model through your [LLM Gateway](gateway.md). Quick
Ask opens under the notch with the text you selected in that app (**Selected text from Xcode ·
14 lines**); click the **×** on it to ask without it. Pick the model from the chip on the
right, type, and press **↵**. The answer streams in under your question.

| To… | Do this |
|---|---|
| Copy the answer | **Copy**, or **⌘C** |
| Keep going in a full chat | **Continue in Agents**, or **⌘↵** |
| Close | **Esc**, or click anywhere else. The chat stays in the Agents window under **No folder**. |

- Reading the selection needs **Accessibility**. Without it, Quick Ask still works, without the
  selected text. Nothing is read from password fields.
- The selection is sent to the model only when you ask, and only if its chip is showing
  (up to 20,000 characters).
- Change or switch off the shortcut in **Settings → Shortcuts → Quick Ask**. It needs Agents
  turned on.

### Projects

<p align="center"><img src="images/agents-project.png" width="460" alt="Project Settings for web-dashboard: instructions, and new chats start with Claude, Sonnet and Accept Edits"></p>

A folder you work in can have **Project Settings**: open them from a chat's **⋯** menu, by
right-clicking a chat, from **⌘K**, or from the folder chip on the start screen.

- **Instructions**: every new chat in the folder sends them to the agent with its first
  message, such as how to build and test or the style to follow. The chat shows your message as
  you wrote it.
- **New chats start with**: an agent, and that agent's model and permissions. Picking the folder
  on the start screen switches to the project's agent unless you chose one yourself. Chats with
  another agent use that agent's own defaults (each agent names its models and modes its own
  way); the instructions apply to every agent.

**Clear All**, then **Save**, removes a project's settings. They are kept by SkyDock's agent
service on your Mac, not in the folder.

## Work across agents

### Hand off to another agent

<p align="center"><img src="images/agents-handoff.png" width="560" alt="Hand Off to Another Agent: pick Claude, GPT, Gemini or Antigravity, then say what it should do next"></p>

Let Claude plan and GPT review, or pass a stuck problem to Gemini. In a chat, click **Hand
Off**, pick the agent and say what it should do next (**Review**, **Write tests**, **Continue**
and **Explain** fill in common ones).

The new chat doesn't get the whole conversation. It gets a short summary that SkyDock builds
from what it already knows: what you set out to do, where the work got to, the folder's branch
and changed files, the last command and how it ended, open errors, and the notes and files
shared so far. **Preview what SkyDock sends** shows it before you start. The new chat opens in
the same folder, its first message shows where the work came from, and **Open Earlier Chat**
goes back. The two chats then form one task and share notes and files.

Hand off when the agent has finished its turn (stop it first if needed). From Terminal:
`skydock chat handoff 3f2a9c1e gemini "Review the changes so far" --preview`.

### Notes and files agents share

<p align="center"><img src="images/agents-window-notes.png" width="720" alt="A chat with Notes & Files open: pinned notes for this task and this folder, and notes for every chat"></p>

Agents remember what they learn in **notes**: decisions, conventions, how to run the tests,
what was tried. Longer results (a plan, a review, a log) they save as **files**. The next
agent finds them instead of starting from scratch. Click **Notes & Files** in the toolbar to
see what this chat can reach:

| Notes for | Who can read them | Who can write them |
|---|---|---|
| **This task** | The chats of one piece of work (a chat and the chats it handed off to) | You, and agents in those chats |
| **This folder** | Every chat in the project folder | You, and agents you're chatting with |
| **Every chat** | Every chat in every folder | You only |

- **Pin** a note to hand it to agents up front. **+** adds a note, **Edit** changes one (if an
  agent changed it meanwhile, SkyDock says so instead of overwriting), and **Delete** offers
  **Undo**. Deleted notes are kept for 30 days.
- Click a file to read it, copy it, or **Save As…**.
- Notes are for knowledge, not secrets. SkyDock refuses notes and files from agents that look
  like an API key or a private key, and the Agents window asks before saving one you write.
- From Terminal: `skydock memory list`, `skydock memory add "Test command" "npm test -- --runInBand" --pin`,
  `skydock artifacts list`.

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
  in the chat's toolbar.
- The shortcuts work from any app, and only while the card is showing.
- The Allow buttons wait a moment after the card appears, so a keystroke meant for something
  else can't approve anything.
- Several agents waiting? They queue up, oldest first, and the card shows **1 of 3**.
- Prefer clicking? Switch off **Answer with keyboard shortcuts** in **Settings → AI → Agents**.

## In the notch

<p align="center"><img src="images/activity-agent-hub.png" width="560" alt="One badge per agent at work and 2 running, 1 waiting; hovering shows the chat that needs you"></p>

While agents work, the notch shows one badge per agent: a spinning ring while it works, yellow
while it waits for you, and a count such as **2 running · 1 waiting**. Hover to see the chat
that matters most.

<p align="center"><img src="images/banner-agent-finished.png" width="560" alt="Claude finished: payments-api, with a View Output button"></p>

When a chat or an automation finishes, or fails, a banner says so for a few seconds. **View
Output** opens the chat. Turn it off with **Banner when an agent finishes** in **Settings →
AI → Agents**.

## Automations

<p align="center"><img src="images/agents-window-automation.png" width="720" alt="An automation that reviews commits on weekdays at 6:00 PM, with its last three runs"></p>

An automation is a prompt that runs by itself. Create one in the Agents window: choose
**Automations**, then **New Automation** in the toolbar.

Its runs are listed in the panel on the right, each with what the agent reported and a link to
its transcript, above the live output of a run in progress. **Runs** in the toolbar shows or
hides the panel, and **Run Now** starts a run (save your changes first).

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
- **Spending limit**: switch it on and set an amount, and a run is stopped once its agent
  reports spending that much. Agents that don't report cost aren't limited by it.
- **Can't start other agents**: an automation run can't start, hand off or delete chats, or run
  other automations, and it writes notes and files for its own run only.
- **Your Mac stays awake** while agents work, and can sleep again as soon as they finish.

## MCP tools

MCP servers give agents extra tools, such as your issue tracker or a database. Add them once in
**Settings → AI → Tools → MCP servers**, as a command or a web address. Then group them into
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
| `skydock_memory_search`, `skydock_memory_list` | Find [shared notes](#notes-and-files-agents-share) |
| `skydock_memory_write`, `skydock_memory_delete` | Save, update or delete a note for this task or this folder |
| `skydock_artifact_put`, `skydock_artifact_get`, `skydock_artifact_list` | Save a longer result as a file, and read files others saved, a page at a time |

Agents also find their pinned notes at `skydock://workspace/pinned`, and the task's notes and
files at `skydock://task/current`.

**What an agent can reach.** An agent in a SkyDock chat sees only the chats related to its own
(its task, its folder, the chats it started), reads and writes notes only for its own task and
folder, and can delete only chats it started. Reading chats, notes and files with SkyDock's
tools never asks you first; everything else follows the chat's permissions.

Other apps on your Mac can use these tools too: point them at `skydock mcp`, or at the
address and token shown under **SkyDock's MCP tools** in Settings. The address only answers on
this Mac, and only with the token. **New Token…** replaces it.

### Tools in chats with a model

A chat with a model through the gateway has no agent to run tools for it, so SkyDock runs them
itself. On the start screen, the chip next to the model says **No tools**; pick a profile there
and new chats with a model can use that profile's MCP servers. SkyDock starts the servers on
the chat's first message, offers their tools to the model, and **asks you before each call**:
**Allow**, **Always Allow** (that tool, for the rest of the chat) or **Don't Allow**. The
model is told when you decline, and carries on without it.

- Only the profile's own servers count. SkyDock's own tools work on a folder's chats and
  notes, so they stay with agents.
- Servers speak either version of MCP: the earlier ones that start with `initialize`, and the
  stateless `2026-07-28` revision.
- A server's command must start an MCP server, such as
  `npx -y @modelcontextprotocol/server-filesystem ~/Projects`. A plain command (`pwd`, `ls`)
  prints and exits, and the chat says the server quit before answering.
- A server's program gets only `HOME`, `PATH`, `USER` and a few other basics from SkyDock's
  environment, plus the variables and secrets you set for it. No provider key reaches it.
- A turn stops after 25 rounds of tool calls; send a message to let it carry on.
- Pick a model that can call tools. Local models through Ollama or LM Studio often can't.
- From Terminal: `skydock chat new gateway "…" --profile <profile id>`.

## Remote agents

SkyDock speaks A2A, the open protocol agents use to talk to each other.

- **Use a remote agent:** in **Settings → AI → Agents → Remote agents**, click **Add Remote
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
skydock chat new gateway "Explain QUIC in one paragraph" --model skydock/smart --wait   # no folder
skydock chat new gateway "File an issue for the crash" --profile 2c7e…   # with a profile's MCP tools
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
skydock providers sign-in claude       # the agent's own sign-in, in Terminal
skydock providers auth claude automations api-key   # bill automations to the API key
skydock chat handoff 3f2a9c1e gemini "Review the changes" --wait
skydock memory list --folder ~/Projects/shop        # shared notes
skydock memory add "Test command" "npm test -- --runInBand" --scope workspace --pin
skydock artifacts show art_6c1d…       # read a file an agent saved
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

- Chats, automations, their runs, and shared notes and files stay on your Mac, in a database
  in `~/Library/Application Support/SkyDock` (files over 64 KB beside it, readable only by
  you). Worktrees, the agents SkyDock installs, its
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
| "The agent service isn't running" | **Settings → AI → Agents → Restart**. Still stuck? **Show Log**. |
| An agent shows **Not installed** | Click **Install** beside it. For Antigravity, [install it from Google](#install-antigravity), then click **Check**. |
| An install failed | Check your internet connection, then click **Try Again**. What npm said is in `~/.skydock/logs/adapters.log`. |
| Gemini says "This client is no longer supported" | Gemini CLI no longer takes a personal Google sign-in. Save a Gemini API key, or use Antigravity. |
| An agent **needs you to sign in** | Click **Sign In…** beside it in Settings (or in the chat's error), sign in in Terminal, then click **Check**. Or add an API key. |
| An agent says it needs an API key, though you're signed in | **Chats sign in with** (or **Automations sign in with**) is set to **API key**. Choose **My subscription sign-in**. |
| An automation stopped "at its budget" | It reached its **Spending limit**. Raise it, or switch it off. |
| An agent "runs with … which isn't there any more" | The program it needs (usually Node.js) moved or was removed. Click **Install** (or reinstall your own copy), then **Check**. |
| A chat says the agent "can't use the model" or "didn't switch to the model" | That model isn't available to your account. Pick another one in the chat's model menu, and set a **Default model** in **Settings → AI → Agents**. |
| An automation says it isn't in a git repository | Choose **The folder itself** under **Isolation**, or use a repository |

## Permissions

None. SkyDock asks for no extra macOS permission. macOS may ask you to allow it under **Login
Items** (see [Turn it on](#turn-it-on)).

---

← [AI coding agents](ai-agents.md) · [User Guide](README.md) · [Automation](automation.md) →
