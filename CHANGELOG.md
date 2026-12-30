# Changelog

All notable changes to SkyDock are listed here. Versions follow [Semantic Versioning](https://semver.org).

## [Unreleased]

A new look for all of SkyDock, based on [AffectUI](https://github.com/flohoeller/affectui): calm
neutral surfaces, white cards with hairline edges, one solid button per view, and color only
where it means something.

### Changed
- **The island** has quiet gray tabs with the open one in white, one style of button, and sky blue
  for what's live. Parts no longer have a color each; album art, app icons and agents' marks keep
  theirs.
- **Chats** show each tool an agent runs as its own card, with its result and time. Steps fold
  into one line that shimmers while the agent works, plans have a progress bar, and an agent's
  request is a card with one clear **Allow Once**.
- **New Chat** opens on a start screen that also lists the requests waiting for you, with
  **Allow Once** and **Deny**, and the chats at work.
- **Settings** pages are cards with matching switches, menus, steppers and fields, under a sidebar
  with plain icons. Sheets, the automation editor and the welcome tour use the same controls.
- **The Command Bar and Quick Ask** are solid panels with key hints at the bottom, so they stay
  readable over any wallpaper.
- "Needs you" is orange everywhere, and red is only for errors and for buttons that remove things.

## [3.1.0] - 2026-12-23

Every agent can now run on the models you've added to SkyDock: Gemini CLI and Antigravity join
Claude Code and Codex. Settings is down to seven pages with one switch per feature, new installs
start with five tabs, and chats move on when a model is busy, retired or out of credits.

### Changed
- **Gemini CLI and Antigravity can run on SkyDock's models**, like Claude Code and Codex: set
  **Chats sign in with** to **SkyDock's models** in Settings → AI → Agents. The LLM Gateway now
  speaks Google's Gemini API (`/v1beta/models/<model>:generateContent`, streaming and
  `:countTokens`), so any Gemini client can use it with `GOOGLE_GEMINI_BASE_URL`.
- **Settings has seven pages instead of sixteen**: General, Island, Features, AI, Shortcuts,
  Privacy & Data and About.
  - **Features** has one switch per feature, the same as the welcome tour's. It turns the whole
    feature on or off: its tab, what it shows around the notch and the work it does in the
    background. Click a feature for its options, which now include the old Clipboard,
    Developer, Timers and Quick Actions pages, and its own tab and live activity switches.
  - **Island** brings together Appearance, Island Behavior, the tab order, Displays and
    banners. Tabs, Live Activities and Storage are gone as separate pages, so each switch is
    in one place only.
  - **AI** has three parts: Agents, Models and Tools. Agents you run in a terminal, and the
    notifications and usage every agent shares, are now in **Agents**, under the agents SkyDock
    runs. The notification switches appear once instead of twice.
  - **Check for updates automatically** is only on the About page now, not on General as well.
- **New installs start with fewer tabs**: Home, Shelf, Clipboard, Timer and Agents (the new
  **Essentials** set in the welcome tour). Developer Tools, Quick Actions, System Monitor,
  Notes and Mirror are a switch away in **Settings → Features**. Existing setups don't change.
  **Essentials** replaces the tour's **Light** set.
- **The LLM Gateway is now called “Models” in the app.** Providers, routes and usage come
  first. The address for other apps is under **Let other apps use these models**, off until
  you turn on **Share with apps on this Mac**. **Choose Default Model…** in a provider's menu
  picks its default from a searchable list, so you don't have to edit a list of hundreds of
  OpenRouter models.

### Fixed
- **Codex on SkyDock's models can use its tools.** Codex 2.15 declares its tools inside the
  request (`additional_tools`, grouped in namespaces), and the gateway dropped them, so Codex
  wrote commands as text instead of running them. Tools now reach the model, and calls go back
  under their own name and namespace.
- **Tool calls with Gemini models keep working after the first step.** Gemini 3 needs each
  tool call's thought signature back on the next turn. For Codex the gateway keeps it in the
  call's id; for a client that lost it, Google gets its documented stand-in instead of
  refusing with “Function call is missing a thought_signature”.
- **Gemini CLI and Antigravity can write files on SkyDock's models.** An answer that was only
  a tool call counted as empty, and Antigravity's tool results (which it sends in a model
  turn) were dropped, so Google refused with “Requests ending with a model turn are not
  supported”.
- **One busy Gemini model no longer blocks the rest.** Google limits each model on its own, so
  a rate limit (429) now pauses only that model, and a route can move on to another Gemini.
- Google in Models starts with its current Flash (`gemini-flash-latest`) instead of a speech
  model, and leaves out models that can't chat (speech, embeddings, images, video, music), so
  **Auto** answers.
- The New Chat sheet shows what the agent runs on (its sign-in, or SkyDock's models and which
  one), with **Change…** to Settings, instead of offering only the agent's own model list.
  Changing an agent's sign-in now restarts its idle agents, so the next turn uses it; before,
  a warm agent kept the old sign-in for up to 15 minutes.
- The New Chat sheet no longer starts with an empty folder when your last chat was with a model.
- New Chat keeps the folder chip when a model is picked. It reads **No folder**, and choosing a
  folder switches to an agent, which can work in it; before, the chip disappeared.
- A chat's MCP server that quits without a word (a command such as `pwd`, which isn't an MCP
  server) now says it quit before answering, with its exit status and an example of a real
  server, in place of "Connection closed".
- **Chats and Quick Ask with OpenRouter no longer fail on a small balance.** SkyDock's chats
  now ask for answers of up to 8,192 tokens. Without a limit, OpenRouter set aside a model's
  whole maximum output (often 131,072 tokens) from your credits and refused with “requires
  more credits” even for a short question.
- **Out of credits moves on.** When a provider answers that it needs more credits (402), the
  gateway tries the next model in the route, as it does when a provider is busy. If nobody
  answers, the chat says to add credits or choose another model, and on OpenRouter mentions
  the models ending in “:free”.
- **One busy OpenRouter model no longer blocks the rest.** A rate limit (429) used to pause
  all of OpenRouter, for up to an hour, so a free model at its daily limit also stopped every
  paid one. Now only the model that hit the limit waits.
- **OpenRouter's default model.** The first **Refresh Models** used to make OpenRouter's newest
  model the default, often a paid one released that week. SkyDock now starts with OpenRouter's
  Auto router.
- A model whose answer hit the limit before any text now says so, instead of “sent an empty
  answer”. VoiceOver reads why a Quick Ask question got no answer.
- **A route moves on when a provider no longer has a model.** If a provider answers 404, for
  example for a model it retired, the route's next model answers instead of the request failing.
- OpenRouter's `:batch` models are no longer listed: its chat API refuses them, so a chat with
  one could never answer.
- Apps that use SkyDock's MCP tools from outside its chats can now save notes and artifacts.
  The tools didn't list the `workspace_path` argument these apps need, so strict clients
  couldn't send it.
- `skydock gateway usage` works again: it rejected every call, with or without `24h`, `7d` or
  `30d`.
- `skydock chat show` marks a step you denied, or one that failed, with ✕ instead of ✓. Asking
  for a mode an agent doesn't have now lists the modes it has.
- Names like `openai/gpt-4o` reach OpenRouter when your own OpenAI provider is turned off.
  OpenAI's newer models get `max_completion_tokens` from any client.

## [3.0.0] - 2026-12-19

Run Claude, GPT, Gemini and Antigravity from SkyDock: chats in any project, approvals in the
notch, and agents that work for you on a schedule. A local LLM gateway puts all your AI
providers behind one address on your Mac, with fallback, limits and a usage dashboard, and
Quick Ask (⌃⌥A) asks a model about the text you selected in any app.

### Added
- **Agent Hub.** Start chats with **Claude**, **GPT** (Codex), **Gemini** and **Antigravity** in
  any project folder, from the Agents tab, the new Agents window (⌘N) or the Command Bar. See everything an
  agent does: its answers, plan, each tool it uses and every request it makes. Fork, resume,
  stop, archive, rename and delete chats, and find them by project, date or search. Deleting a
  chat also deletes the agent's own copy where the agent supports it. Switch it on in
  **Settings → AI → Agents**.
- **Choose the model.** Pick a model per chat from the chat's toolbar, set a default model for
  each agent in **Settings → AI → Agents**, or give an automation its own. The choices come
  from the agent itself. When an agent answers that it can't use its model (as Codex does
  when your plan doesn't include it), the chat says so and how to pick another, and an
  automation's run counts as failed.
- **Approvals in the notch.** When an agent wants to run a command or edit a file, the notch
  shows who's asking, in which project, and what for. Answer from any app with **⌘↵** (Allow
  Once), **⇧⌘↵** (Allow Session) or **⌘⌫** (Deny). The buttons wait a moment after the card
  appears, so a stray keystroke can't approve anything.
- **Agents at a glance.** While agents work, the notch shows one badge per agent and how many
  are running or waiting. A banner with **View Output** says when one finishes or fails.
- **Drop to ask.** Drop files, screenshots or a folder on the notch with the Agents tab open
  to start a chat with them, on a chat to add them to it, or on **Ask an Agent** from the
  Shelf.
- **Automations.** Prompts that run on a schedule, a keyboard shortcut, when files in a folder
  change, from a webhook, or by hand, with `{{date}}`, `{{input}}`, `{{changed_files}}` and
  more. Each run works in its own git worktree, under rules you choose (read only, allowed
  commands, ask me, or refuse everything) and a time limit. See the last run at a glance, run
  or pause from the notch, and follow a run as it happens. Schedules read as plain English
  ("Weekdays at 6:00 PM").
- **MCP tools.** Add MCP servers once, group them into profiles, and choose a profile per chat
  or automation, with tokens kept in your Keychain. Agents also get SkyDock's own tools to list
  chats, hand a task to another agent, run an automation or show a card in the notch, and
  other apps can use them through `skydock mcp`.
- **Remote agents (A2A).** Chat with agents on other machines, and let them start the
  automations you choose.
- **LLM Gateway.** One OpenAI-compatible address on your Mac (`http://127.0.0.1:4141/v1`) in
  front of your own OpenAI, Anthropic, Gemini, Groq, OpenRouter, Mistral, Cerebras, DeepSeek,
  Ollama, LM Studio or other OpenAI-compatible accounts. Named routes such as `skydock/fast`
  try several providers in order and move on when one is busy, at a limit or down, before any
  text arrives. Set requests, tokens and budgets per provider. Keys stay in your Keychain, one
  per provider; the log keeps token counts and costs, never what was said. Off until you turn
  it on in **Settings → AI → Gateway** or with `skydock gateway on`. [Guide](docs/gateway.md)
- **Claude Code through the gateway.** The gateway also speaks Anthropic's Messages API
  (`/v1/messages`), so Claude Code and other Anthropic apps can use it with
  `ANTHROPIC_BASE_URL=http://127.0.0.1:4141`. Claude models get requests exactly as sent; other
  providers get them translated, and their answers come back in Anthropic's format. In
  **Settings → AI → Agents**, Claude chats and automations can sign in with **SkyDock
  gateway** too, optionally sending every model to one route (`skydock providers auth claude
  chats gateway --model skydock/smart`).
- **Gateway usage.** **Settings → AI → Gateway → Usage** shows requests, tokens, cost and speed
  for the last 24 hours, 7 days or 30 days, with a bar for each hour or day and a line for each
  provider. The last 24 hours' cost also shows next to the menu bar icon (switch it off under
  **Usage**). Also `skydock gateway usage [24h|7d|30d]`.
- **Tools in chats with a model.** Pick an MCP profile from the chip next to the model on the
  start screen, and chats with a model can use its servers: SkyDock runs them, offers their
  tools to the model and asks you before each call (Allow, Always Allow for the chat, or Don't
  Allow). Works with servers on either version of MCP, over a command or a web address. Also
  `skydock chat new gateway "…" --profile <id>`.
- **Codex through the gateway.** The gateway also speaks OpenAI's Responses API
  (`/v1/responses`), which Codex uses: OpenAI gets requests as sent, other providers (Claude
  included) get them translated. Codex chats and automations in the Agent Hub can sign in with
  **SkyDock gateway** like Claude's.
- **Chats with a model, no folder needed.** The Agents window now opens on **What should we
  work on?**: one box where you ask a model through your gateway (`Auto`, a route or any
  provider's model) or give an agent a task in a folder. Chats with a model have no tools
  unless you give them some (below), send the conversation and any attached images or text files to the gateway, show what they
  cost, and are listed under **No folder**. Also `skydock chat new gateway "…"`.
- **Quick Ask.** Press **⌃⌥A** in any app to ask a model through your gateway, with the text
  you selected there. The answer streams in under the notch; copy it (**⌘C**) or continue in
  the Agents window (**⌘↵**). Reading the selection needs Accessibility; nothing is read from
  password fields. Change the shortcut in **Settings → Shortcuts**.
- **New Answer and Try Again.** Under the last answer of a chat with a model: ask for a
  different answer (it replaces the old one in what the model remembers), or try again after an
  error. Copy any answer from its hover button.
- **Search inside conversations.** The chat list's search also finds words in your messages and
  in the answers.
- **⌘K in the Agents window.** Search every chat, including the words in it, and run commands
  (New Chat, New Automation, Quick Ask, Gateway settings) from the keyboard.
- **Projects.** Give a folder instructions that every new chat there sends to the agent with its
  first message, and the agent, model and permissions new chats start with. Open **Project
  Settings…** from a chat's menu, ⌘K or the start screen's folder chip.
- **Coloured code and diffs.** Code blocks in answers are coloured for the languages agents write most, and a file an
  agent edits shows the lines it added and removed, as a diff with line numbers.
- **Chats keep running when SkyDock restarts.** Agents run in SkyDock's agent service, which
  starts at login once you allow it in Login Items. It keeps your Mac awake only while agents
  work.
- **SkyDock installs your agents.** Turn on the Agent Hub and SkyDock installs Claude Code,
  Codex and Gemini CLI at the versions this release was tested with, and updates them when
  you update SkyDock. Every package is checked against its fingerprint and none runs an install
  script. SkyDock uses your Node.js 22 or later, or downloads its own. See each agent's version
  and progress in **Settings → AI → Agents**, with **Install**, **Update** and **Try Again**, or
  switch off **Install and update agents for me** to install only when you ask.
- **Antigravity.** Chat with Google's Antigravity CLI using your Google account, with its
  models and its plan, default, accept-edits and auto modes.
- **Clearer Gemini sign-in.** When Google turns down a personal Google sign-in for Gemini CLI,
  SkyDock says so and offers a Gemini API key or Antigravity. Gemini and Antigravity share the
  key.
- **Hand off between agents.** Pass a chat's work to Claude, GPT, Gemini or Antigravity with
  **Hand Off**. The next agent gets a short summary SkyDock builds (the goal, where the work got
  to, the folder's branch and changed files, open errors, shared notes and files) instead of
  the whole conversation, and you can preview it first.
- **Shared notes and files.** Agents keep decisions, conventions and findings as notes for
  their task, their folder or (yours only) every chat, and save longer results such as plans
  and reviews as files, so the next agent doesn't start from scratch. See, search, pin, edit
  and delete them in the chat's **Notes & Files** panel. Pinned notes are handed to agents up
  front.
- **A better chat window.** Answers show headings, lists, tables and code blocks with
  **Copy**. The steps in between fold into one line such as "Read 3 files, ran 2 commands".
  Approvals appear in the chat too. Press **↵** to send and **⇧↵** for a new line, **↑** to
  bring back your last message, and paste screenshots to attach them. New output no longer
  pulls you down while you read; **Jump to latest** takes you back. The toolbar shows how full
  the agent's context is and what the chat has cost, and **Save Transcript…** keeps a copy.
- **The Agents window works like Mail.** Each chat's name, details, model, permissions and
  actions are in the window's toolbar, search sits at the top of the list, and **Notes &
  Files** opens as an inspector on the right, as does an automation's list of runs (**Runs**
  in the toolbar), so its settings keep the whole height. On macOS 26 the toolbar, the message
  box and the automation editor's Save bar use Liquid Glass, buttons are capsules, and plans,
  steps, requests, notes and code share one card style. **⌘N** starts a chat, or an
  automation while you're in Automations.
- **Sign in from Settings.** **Sign In…** opens Claude's, Codex's or Antigravity's own sign-in
  in Terminal.
- **Subscription or API key.** With both, choose which one chats use and which one automations
  use, for example your plan for chats and the API key for automations.
- **Spending limit.** Stop an automation run once its agent reports spending the amount you set.
- `skydock chat`, `skydock approvals`, `skydock approve`/`deny`, `skydock automation`,
  `skydock providers`, `skydock mcp` and `skydock daemon` in Terminal, including
  `skydock chat model` and `skydock providers model` to choose models, and
  `skydock providers install [agent|all] [--force]` and `skydock providers auto-install on|off`.
- `skydock chat handoff`, `skydock memory`, `skydock artifacts`, `skydock providers sign-in` and
  `skydock providers auth` in Terminal.
- **VoiceOver in the Agent Hub.** Every icon button in chats, the context panel, routes and
  Settings says what it does. Buttons that only appear on hover in the island (Stop, Run Now,
  Pause, Resume, the run's output) are VoiceOver actions too, and Quick Ask reads the start of
  its answer out when it's in.
- **Long chats stay smooth.** A long reply streams without slowing down as it grows: only the
  paragraph being written is read again. Chats longer than the latest 400 events have
  **Show Earlier** at the top, which loads up to 2,000 and keeps your place.

- **Follow more agents in the notch.** Terminal Sessions now covers **Copilot CLI**, **Qwen
  Code**, **Droid**, **Antigravity** (its app, IDE and `agy`, from one switch), **Cursor** (the
  editor and `cursor-agent`) and **Windsurf**, beside Claude Code, Codex and Gemini CLI. Only
  agents that have run on your Mac get a switch. Also `skydock install-hooks <agent>`.
  [Guide](docs/ai-agents.md#follow-agents-in-your-terminal)
- **Claude's Cowork tasks in the notch.** Cowork runs hooks only from plugins, so SkyDock
  makes one: click **Make Plugin…** in **Settings → AI → Terminal** (or run
  `skydock cowork-plugin`), then upload the zip once in Claude under **Customize → Plugins**.
  [Guide](docs/ai-agents.md#claudes-cowork-tasks)
- **Codex shows what it's doing.** With Codex 0.124 or later (and in the Codex app), SkyDock
  uses Codex's hooks, so the notch shows when it's working, which tool it's using and when it
  needs your approval, not only finished turns. Turning the switch on again moves an older
  `notify` hook over and puts back any program you had there.

### Changed
- **Settings → AI** holds everything AI on one page, with **Agents**, **Gateway**, **Tools**
  and **Terminal** in a picker at the top, instead of three pages (AI Agents, Agent Hub and LLM
  Gateway). MCP servers, profiles and secrets have their own **Tools** part. Links to a page
  from elsewhere in SkyDock open the right part.
- Uninstalling SkyDock, and **Erase All Data**, also stop the agent service and remove its
  chats, `~/.skydock`, the agents SkyDock installed and SkyDock's Keychain items.
- The Agents tab shows your Agent Hub chats and automations beside AI usage and limits, and
  your terminal sessions on a **Terminal** page once their hooks are on.
- **Terminal sessions are turned on in Settings only.** The switches for Claude Code, Codex
  and Gemini CLI moved from the Agents tab to **Settings → AI → Terminal → Terminal Sessions**,
  so the notch never changes your agents' settings. `skydock install-hooks` works as before.
- The Agents tab's Terminal page doesn't list agents the Agent Hub runs: those are chats.
- `skydock status` also reports `agentChats` (Agent Hub chats) beside `agentSessions`.
- **Homebrew.** `brew uninstall` also stops the agent service, and `brew uninstall --zap`
  removes `~/.skydock` and the rest of SkyDock's files too.
- macOS's Automation prompt now says what SkyDock asks System Events, Finder, Music and
  Spotify to do.
- SkyDock lets agents read chats, notes and files with its own tools without asking you each
  time. Everything else still asks.
- **New Token…**, deleting an MCP server or profile, removing a remote agent and discarding an
  automation run's changes now ask first.
- **Sound when an agent asks** is now **Alert when an agent needs your input**.
- Tokens copied from Settings are marked private, so clipboard managers (SkyDock's clipboard
  history included) don't keep them.
- On macOS 26, buttons in Settings and its sheets are capsules, matching Liquid Glass and the
  rest of SkyDock, and a sheet's Cancel and main buttons are large, like the system's dialogs.
- With **Increase Contrast** on, the notch's hover and selection highlights, button presses,
  color swatch outlines, the Shelf's drop zone and the track under the playing song are
  stronger, like the rest of the island.

### Removed
- The `skydock://agent` link. Terminal sessions report through their hooks only, so a web page
  can't make an agent look like it needs you.

### Security
- An agent in a SkyDock chat sees only the chats related to its own, can delete only chats it
  started, and reads and writes notes only for its own task and folder. Automation runs can't
  start, hand off or delete chats, or run other automations.
- Files an agent reads or writes through SkyDock are checked where they really are, so a link
  can't lead it outside the project, and writes replace a file in one step.
- Notes and files that look like an API key or a private key are refused from agents.
- A remote agent can't send SkyDock to another site, from `https` to `http`, or into your local
  network, and its token goes only to it. MCP servers get only the secrets you saved for them.
- SkyDock's local web endpoints close requests that stall, and the agent service's database
  overwrites what you delete.

### Fixed
- The time beside a terminal session in the Agents tab no longer gets cut off; it reads
  "10 min ago", like chats.
- The `skydock` command no longer crashes when it can't start the agent service.
- A `git` command or a tool that hangs during an automation, or while installing agents, is
  stopped instead of holding up the run.
- SkyDock no longer stops responding at launch while macOS asks whether it may use your
  Downloads folder. The island, the `skydock` command and everything else start straight away,
  and download tracking begins once you answer.

## [2.1.1] - 2026-12-17

Fixes and safeguards for 2.1: timers that keep time through sleep, Undo for clearing, clearer
permissions, and tighter rules for `skydock://` links.

### Added
- **Undo after clearing.** Clearing clipboard history or the Shelf shows a message with
  **Undo** for a few seconds.
- **Pick from clipboard history with the keyboard:** after ⌃⌥V, use ↑ and ↓ to choose an item
  and Return to use it.
- **SkyDock asks first** before **Reset to Defaults**, deleting a quick action, or restoring the
  default quick actions.
- **A message when something can't be saved.** If notes, the Shelf or clipboard history can't be
  written to disk (for example when the disk is full), SkyDock says so instead of failing
  silently, and keeps trying.
- **VoiceOver reads out messages** as they appear in the island, and every switch, stepper,
  slider and menu in Settings now has a name.

### Changed
- **A permission you turned down now shows Open System Settings** in place of an **Allow…** button
  that couldn't ask again. This covers Settings → Permissions, the welcome tour and the Calendar
  card on Home.
- **Easier-to-read small text** in the island (times, counts and details) with higher contrast.
- What an agent needs from you, and long track titles, now get two lines instead of being cut
  off.
- **Clearer privacy wording:** your data is kept from other accounts on the Mac, and album art
  for Spotify comes from Spotify. The docs also explain that macOS may ask for permissions again
  after an update.

### Fixed
- **Timers, Keep Awake and Clear the clipboard after… now keep time across sleep.** Before, time
  the Mac spent asleep didn't count, so they could end late.
- **Meeting alerts:** each meeting of a repeating series gets its own alert, alerts are checked
  again when the Mac wakes, and SkyDock does less work in the background while it waits.
- **Quick Actions that start something in the background no longer leave SkyDock waiting.** When
  a command times out, everything it started is stopped too.
- **A failed update check is tried again later**, instead of waiting a day.
- The camera no longer turns on if you leave the Mirror tab before allowing camera access.
- Settings imported from a file are brought into the allowed ranges, very long timer durations
  are refused, and a malformed version number can no longer crash SkyDock.
- A rare timing issue in the System monitor's process list.
- The island does less work as you move the pointer around the screen.

### Security
- **SkyDock is now built with the hardened runtime**, so other programs can't load their code
  into SkyDock to use the permissions you gave it.
- **`skydock://` links are more limited.** A link can't play sounds or haptics, open the Mirror
  tab, or keep the Mac awake for more than a day. It can use only a small set of icons. Agent
  status from a link carries no project folder and can't change a session your hooks reported.
  Text from a link loses control and text-direction characters, and a Command Bar opened by a
  link needs a key press or click before Return does anything.
- **Show folder** and **Open in editor** on an agent session open only a real project folder.

## [2.1.0] - 2026-12-17

Safer, more predictable clipboard history and uninstall.

### Added
- **Clipboard storage limits** in **Settings → Clipboard → Storage**: a total size (500 MB by
  default, pinned items included), a pinned-item limit (50), and **Delete items after 30 days**
  (on for new installs, off after updating so nothing you have is deleted). Choose what happens
  at a limit: delete the oldest items, or keep everything and show a message. Pinned items are
  never deleted to make room.

### Changed
- **Pausing clipboard recording now lasts until you resume it**, even across restarts.
- **Clearer privacy wording:** SkyDock skips passwords that password managers mark as secret and
  apps you exclude. It can't recognise a password copied from an app that doesn't mark it, and
  the docs and Settings now say so.
- Copied images in formats other than PNG and TIFF (JPEG, HEIC…) are converted off the main
  thread instead of through an extra conversion on it.

### Fixed
- **Clipboard changes made just before quitting could be lost:** history was saved in the
  background and the app could exit before the save finished. Saves now run one at a time, in
  order, and quitting waits for the last one.
- Uninstalling no longer writes clipboard history back to disk on its way out.
- **Uninstall cleanup hardening:** the cleanup that runs after SkyDock quits uses a fixed system
  `PATH`, calls its tools by full path and gets only a minimal environment. It refuses paths
  that go through a symbolic link folder, and checks again just before deleting each one.
- **Agent hooks never overwrite a change you just made:** `skydock install-hooks` writes a
  config only if it hasn't changed since it was read, and doesn't write at all if the first
  backup (`.skydock-backup`) can't be made.
- **Uninstalling finds hooks in a custom folder:** hooks installed where `CLAUDE_CONFIG_DIR` or
  `CODEX_HOME` pointed are recorded, so the app removes them too, although it doesn't see those
  variables. An empty variable now counts as unset everywhere, as in the agents.

### Security
- `skydock://` links that give the same parameter twice with different values are refused
  instead of one value winning silently.
- The control socket serves at most 200 requests a second; past that, clients are told it is
  busy. Requests carry a protocol version, and the app refuses one newer than it understands.
- Every build is checked before packaging: both architectures in every executable, valid
  signatures, no entitlements beyond `Resources/SkyDock.entitlements`, never `get-task-allow`,
  and the hardened runtime on Developer ID builds (`scripts/verify-app.sh`).

## [2.0.0] - 2026-12-15

A new look built for macOS 26, a faster way to get things done, a clear view of what your AI
agents cost, and more privacy for everything you copy.

### Added
- **A new welcome tour** in four short steps: where SkyDock lives, what it should do, the
  permissions your choices need, and launch at login with the shortcuts to remember. It asks
  only for the permissions your choices use, keeps the rest under **Other permissions** for
  later, and says where to approve launch at login if macOS asks.
- **Choose what SkyDock does:** start from Everything, Developer or Light, then switch any part
  on or off. A part you switch off doesn't run at all, so SkyDock stops the work behind it too,
  such as recording what you copy or watching your Downloads folder.
- **Command Bar** (⌃⌥K): open apps and tabs, run Mac commands (Lock Screen, Sleep Displays,
  Dark Mode, Empty Trash, Eject All Disks, hide desktop icons, show hidden files, quit apps,
  mute the microphone, switch the sound output), find clipboard items, and get instant sums and
  unit conversions. Type `timer 10m tea` or `awake 2h` to start one. Recently used commands come
  first; commands that can't be undone ask twice.
- **Screen tools:** copy text from any part of the screen, scan QR codes and barcodes, and pick
  a color. Recognition runs on your Mac; the capture is deleted straight away. Also a new row
  of one-click Mac tools at the top of the Actions tab.
- **AI usage and limits** in the Agents tab: today's tokens and their value at API prices, a
  7-day chart, Claude's 5-hour window and Codex's 5-hour and weekly limits, with a banner at
  90%. Read from the agents' own logs on your Mac: no sign-in, no API key. In Terminal:
  `skydock usage` (`--days`, `--json`).
- **Clipboard privacy:** remove tracking tags (`utm_`, `fbclid`, `gclid` and more) from copied
  links, clear the clipboard after 1, 5 or 15 minutes or an hour, or when the screen locks, and a Remove
  Tracking tool for links already in your history.
- **Paste as plain text** (⌃⌥⇧V, off until you switch it on).
- **Mac health alerts:** a banner when memory runs low, the Mac runs hot or the disk is
  nearly full.
- **Permissions page:** each permission lists the features that use it, and flags one that
  nothing you use needs any more. Screen Recording joins the list for the screen tools.
- `skydock bar [search]` and `skydock://commandbar` open the Command Bar. Links can't type
  into it.
- Releases can be signed with a Developer ID and notarized by Apple automatically, and each
  release includes a Homebrew cask.

### Changed
- **Liquid Glass on macOS 26.** Settings, the welcome tour and the Command Bar now use macOS
  26's design: the floating glass sidebar, glass buttons and bars, and the system's new
  sections, switches and buttons throughout Settings. The island stays black, as part of the
  notch. On macOS 13–15, SkyDock keeps its familiar look.
- **A cleaner island.** Smoother corners that blend into the notch, cards with even spacing
  and matching corners, round tab buttons that match the tool buttons, with the open tab easy
  to spot, and rounded buttons throughout. A tighter shadow no longer leaves a dark halo
  around the island on dark wallpapers. The tabs sit evenly on both sides of the camera,
  and the Settings gear is gone from the tab bar: open Settings from the menu bar icon, the
  Command Bar or ⌘,. Every tab now fills the island: larger album art on Home, more processes
  in System, full-size tiles in Actions, and no more cut-off rows in Dev or cut-off battery
  details.
- **Every part has its own color.** Home is pink, the Shelf blue, the Clipboard teal, Developer
  tools mint, AI agents violet, Timers orange, System purple, Quick Actions cyan, Notes brown and
  Mirror indigo: in the island, its alerts, the Command Bar, Settings and the tour. Keep Awake
  takes Developer tools' mint and opens that tab. Red, yellow and green are kept for errors,
  warnings and success, so warnings (an agent that needs you, a port open to your network)
  are now yellow rather than orange. The accent color and album-art settings are gone; Now
  Playing always takes the album art's colors.
- **AI agents look like themselves.** In the violet Agents tab, Claude Code, Codex, Gemini CLI
  and Cursor appear in their own colors, with the real app icon when the maker's Mac app
  (Claude, Codex or ChatGPT, Gemini, or Cursor) is installed.
- The tour and Settings share one **Allow…** button for each permission. Once a permission is
  on, it shows a green checkmark and **Allowed**. Status updates as soon as you come back to
  SkyDock, so the Refresh button is gone.
- The Sleep Display, Dark Mode and Color Meter quick actions are now the built-in **Sleep
  Displays**, **Toggle Dark Mode** and **Pick a Color** tools, so new installs start with fewer
  Quick Actions. Actions you already have are kept.
- Switching off a live activity, or the part of SkyDock it belongs to, also stops its alerts
  and sounds. A part you switch off stops its background work right away: Now Playing, the
  port scan for new dev servers and the HUD's key interception included.
- Clipboard history pauses while the screen is locked.

### Fixed
- After an update, Accessibility, Screen Recording and Automation could stay switched on in
  System Settings yet not work, and SkyDock couldn't ask again. On the first launch after an
  update, SkyDock now clears its own entries that no longer work, so **Allow…** brings back the
  macOS prompt.
- Brightness changes show in the notch without any permission, just like volume. Before, they
  showed only with **Replace the system HUD** turned on.
- The Codex switch turns on even when Codex already sends its updates to another app. SkyDock
  passes every update on to that app, and puts Codex's setting back when you switch it off.
- Gemini CLI hooks work. SkyDock now switches Gemini's hooks on and gives them time to run.
  Hooks set up with SkyDock 1.0 are fixed the first time you open 2.0.
- When SkyDock turned down a request from the `skydock` command (for example one that was
  too large), the command could report a broken connection instead of SkyDock's answer.
- Building SkyDock from source works with newer Swift versions, which keep every processor
  type's build in one folder.

## [1.0.0] - 2026-12-09

The first public release. SkyDock turns the MacBook notch into a live island: activities
around the camera while it's closed, and a ten-tab dock when you hover it or press ⌃⌥Space.
It's free and open source, and one universal app runs natively on Apple silicon and Intel
Macs with macOS 13 Ventura or later.

### For everyone
- **Now Playing:** artwork, scrubber and controls for Music, Spotify, browsers and any app
  that reports Now Playing, including on macOS 15.4 and later. Live audio bars by the notch.
- **File Shelf:** drop files on the notch, drag them out into any app. AirDrop zone,
  compress, copy, Quick Look thumbnails, and *Add to Shelf* for finished downloads.
- **Clipboard history:** search, pin, images and files. Passwords and other concealed items
  are never stored.
- **Calendar & Reminders:** next meetings with one-click Join (Zoom, Meet, Teams, Webex,
  FaceTime, Slack), a heads-up before they start, and reminders due today.
- **Timers:** presets, natural input (`90s`, `1h30m`), Pomodoro and a stopwatch with laps.
- **Battery and HUD:** charging and low-battery activities, and a volume/brightness HUD in
  the notch, optionally replacing the system one.
- **Quick Actions, Notes and Mirror:** launch apps, folders, URLs, Shortcuts or shell
  commands; a self-saving scratchpad; a camera check before calls.

### For developers and engineers
- **AI coding agents:** live status for Claude Code, Codex CLI and Gemini CLI (working,
  needs you, done, error) with one-click hook install. Other agents work through
  `skydock agent-hook`. Hooks finish within 2 seconds and never block the agent.
- **Long-running commands:** `eval "$(skydock shell-init zsh)"` (also bash and fish) shows
  when a slow command finishes while you're in another app.
- **Ports and dev servers:** listening ports with their project folders, read straight from
  the kernel. Open, copy the URL or stop the process, with a warning when a server is
  exposed to the network.
- **Clipboard dev tools:** format and minify JSON, decode JWTs, Base64 and URLs, convert
  timestamps and colors, hash, change case.
- **SSH hosts** from `~/.ssh/config`, **Keep Awake**, and a **system monitor**.
- **`skydock` CLI and `skydock://` URL scheme:** `notify`, `run`, `progress`, `timer`,
  `awake`, `shelf`, `open`, `status`.

### Design and accessibility
- Follows Apple's Human Interface Guidelines ([docs/DesignSystem.md](https://github.com/karimmattar/SkyDock/blob/main/docs/DesignSystem.md)):
  macOS text styles, a 4-point spacing grid, continuous corners, system status colors, and
  Settings laid out like System Settings.
- Light and Dark Mode throughout, a "System" accent color that follows System Settings, and
  a welcome tour that explains every optional permission.
- Reduce Motion cross-fades instead of springing, Increase Contrast strengthens text and
  separators, and headers, tabs and badges are announced by VoiceOver.

### Customization
Tab order and visibility, island size, animation style, accent color, hover and close
delays, per-activity toggles, displays (built-in, main or all, with a virtual notch on
screens without one), hide in full screen, global shortcuts, quick actions, timer presets
and clipboard rules. Settings can be exported and imported as JSON.

### Privacy and security
- No accounts, no analytics, and no network access except an optional daily update check
  that only ever links to this repository's releases.
- Clipboard history, shelf and notes stay in `~/Library/Application Support/SkyDock`,
  readable only by you. The control socket only accepts your own user account.
- `skydock://` links, which any web page can open, are limited to harmless commands.
- Importing settings that add Quick Actions asks first and lists every new command.
- **Settings → Storage** shows everything SkyDock keeps and everything it added to your Mac.
  **Uninstall SkyDock…** removes all of it (hooks, shell setup, the `skydock` link,
  permissions) and moves the app to the Trash; **Erase All Data…** starts over.

### Help and documentation
- A [User Guide](https://github.com/karimmattar/SkyDock/blob/main/docs/README.md) with a page for every feature: what it's for, how to turn
  it on, and which permission it needs, if any. Pictures throughout.
- A 30-second tour video, made from SkyDock's own screens.

### Install
1. Download `SkyDock-1.0.0.dmg` below, open it and drag **SkyDock** into **Applications**.
2. This build is not notarized yet, so macOS asks once before opening it:
   - **macOS 15 and later:** open it, click **Done**, then **System Settings → Privacy &
     Security → Open Anyway**.
   - **macOS 13–14:** right-click the app → **Open** → **Open**.
   - Or: `xattr -dr com.apple.quarantine "/Applications/SkyDock.app"`
3. Every permission is optional, and the welcome tour can set SkyDock to launch at login.
   Step by step: [Getting started](https://github.com/karimmattar/SkyDock/blob/main/docs/getting-started.md).

### Known limitations
- The app is ad-hoc signed, not notarized. After an update, macOS may ask you to turn
  Accessibility back on (only needed for the HUD replacement and paste-on-select).

[3.1.0]: https://github.com/karimmattar/SkyDock/releases/tag/v3.1.0
[3.0.0]: https://github.com/karimmattar/SkyDock/releases/tag/v3.0.0
[2.1.1]: https://github.com/karimmattar/SkyDock/releases/tag/v2.1.1
[2.1.0]: https://github.com/karimmattar/SkyDock/releases/tag/v2.1.0
[2.0.0]: https://github.com/karimmattar/SkyDock/releases/tag/v2.0.0
[1.0.0]: https://github.com/karimmattar/SkyDock/releases/tag/v1.0.0
