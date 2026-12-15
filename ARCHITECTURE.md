# SkyDock architecture

For maintainers and contributors. What runs where, how the pieces talk, and which boundaries
keep each piece to its own job. The user guide is in [docs/](docs/README.md); how to report a
security issue, and what counts as one, is in [SECURITY.md](SECURITY.md).

## Processes

```
                    you
                     │  notch, windows, hotkeys, skydock:// links
                     ▼
┌─────────────────────────────────┐      ~/Library/Application Support/SkyDock/ipc.sock
│ SkyDock.app  (SkyDockApp)       │◀──── skydock CLI, Shortcuts, scripts (one JSON request
│ notch panel, SwiftUI island,    │      per connection)
│ services, Settings              │
└──────────────┬──────────────────┘
               │ ~/.skydock/daemon.sock  (JSON-RPC 2.0, requests + an event stream)
               ▼
┌─────────────────────────────────┐      the skydock CLI talks to it too (HubCommands.swift)
│ skydockd  (SkyDockDaemon)       │
│ LaunchAgent app.skydock.daemon  │──── ACP over stdio ───▶ claude-agent-acp, codex-acp,
│ SQLite store, agent pool,       │                         gemini --acp, agy acp
│ MCP + A2A servers, automations  │◀─── MCP (HTTP or stdio bridge) ── those agents, other apps
│                                 │──── A2A client ───────▶ remote agents
│                                 │◀─── A2A server, webhooks ── other machines, scripts
└─────────────────────────────────┘
```

- **SkyDock.app** is the menu bar app. It owns everything you see. It doesn't run agents: when
  the Agent Hub is on, it registers `skydockd` with `SMAppService` (the plist is
  `Resources/app.skydock.daemon.plist`, copied to `Contents/Library/LaunchAgents`) and streams
  chats, approvals and automations from it (`Sources/SkyDockApp/AgentHub`).
- **skydockd** is the Agent Hub's engine. Because it's a separate process, chats and
  automations keep running while the app quits, restarts or updates. `daemon.lock` (`flock`)
  keeps it to one copy per user.
- **The `skydock` CLI** (`Sources/SkyDockCLI`) talks to the app over the app's socket and to
  `skydockd` over the daemon socket. `skydock mcp` relays SkyDock's MCP tools over stdio.
- **Agents** are the providers' own ACP programs, one process per (provider, purpose, folder),
  where purpose is chat or automation (they may sign in differently), kept warm
  for 15 minutes after their last turn and started in their own process group, so stopping one
  stops everything it started. SkyDock installs Claude's, Codex's and Gemini CLI's adapters from
  pinned lockfiles (`Resources/Adapters`, `AdapterManager`); Antigravity comes from Google's
  installer.
- **The media bridge** (`Sources/SkyDockMediaBridge`) is a small Objective-C library the app
  loads into the system `/usr/bin/perl` (`Resources/media-bridge.pl`), the only way left to
  read system-wide Now Playing data on macOS 15.4 and later.

## Where things live in the source

| Folder | What | Tested |
|---|---|---|
| `Sources/SkyDockKit` | Logic without AppKit: the app's IPC protocol and sockets, preferences, timers, notch geometry, parsers, the uninstaller | `Tests/SkyDockKitTests`, on macOS and Linux |
| `Sources/SkyDockKit/ControlPlane` | The Agent Hub's protocols: JSON-RPC, ACP, MCP (`SkyDockMCP`, `MCPStdioBridge`), A2A, cron, the daemon protocol (`DaemonProtocol`), the data model (`ControlPlaneModels`, `SharedContext`), unattended permission policies, workspace path checks (`Templates.swift`), the HTTP server, transcript folding and the chat window's Markdown parser (`Transcript`, `Markdown`) | `Tests/SkyDockKitTests`, on macOS and Linux |
| `Sources/SkyDockDaemonCore` | `skydockd`'s engine: `Daemon` (the socket API), `Store`/`SQLite`, `Sessions` (chats, permissions, the event bus), `ACPDriver`/`ACPAgentDriver` (agents), `A2ADriver`/`A2AServer`, `MCPService`, `ContextService` with `Store+SharedContext` and `Daemon+Context` (notes, artifacts, handoffs), `Automations` (scheduler, folder watching, worktrees, webhooks, budgets), `AdapterManager`, `SystemServices` (Keychain, login shell, sleep, processes) | `Tests/SkyDockDaemonTests` |
| `Sources/SkyDockDaemon` | `skydockd`'s entry point: `run`, `mcp-stdio`, and the test agent (`mock-agent`) used by tests and the smoke test | `scripts/smoke-agent-service.sh` |
| `Sources/SkyDockApp` | The app: notch windows (`Notch/`), island tabs (`Views/`), services (`Services/`), Settings, the Command Bar, the Agent Hub UI (`AgentHub/`) | UI renders: `SkyDockApp --render-snapshots <dir>` |
| `Sources/SkyDockCLI` | The `skydock` command | |
| `Sources/SkyDockMediaBridge` | The Now Playing bridge library | `media-bridge.pl … test` in CI |

## The store

`skydockd` owns one SQLite database, `~/Library/Application Support/SkyDock/skydock.db`
(0600, in WAL mode, foreign keys on, `secure_delete` on, `trusted_schema` off). It is the single source of truth for the Agent Hub: a
provider's own session files are never read back. Tables:

| Table | Holds |
|---|---|
| `sessions` | One row per chat: provider, transport (ACP or A2A), the provider's session id, folder, mode, model, MCP profile, status, origin (you, the CLI, an automation, or an agent through MCP), parent chat, task |
| `session_events` | Everything that happened in a chat, in order: prompts, answers, thoughts, tool calls and results, plans, permission requests and answers, errors, turn ends |
| `mcp_servers`, `mcp_profiles` | MCP servers registered once, grouped into profiles |
| `automations`, `automation_runs` | Automations, their triggers and rules, and each run with its result and kept worktree |
| `a2a_agents` | Remote agents and their Agent Card details |
| `provider_settings`, `kv` | Per-provider defaults, including where chats and automations get their sign-in; small settings (ports, server switches, cached model lists) |
| `tasks` | Goals several chats work on together (a chat and the chats it handed off to) |
| `memory_entries`, `memory_fts` | Shared notes by scope (global, workspace, task) and key, versioned, with tombstones; an FTS5 index (porter stemming) kept in step by triggers |
| `artifacts` | Longer results agents leave for each other: inline up to 64 KB, otherwise a 0600 file in `artifacts/` beside the database, checked against its SHA-256 when read |
| `handoffs` | Each handoff's capsule and the chat it started |

Migrations run in one transaction and check foreign keys before they commit. Everything else
the Agent Hub keeps is under `~/.skydock` (0700): the sockets and lock, `logs/`, `adapters/`
and `runtime/` (the adapters and Node.js SkyDock installs), `bin/` (adapters you pin),
`sign-in/` (the Terminal scripts **Sign In…** opens) and `worktrees/` (automation runs).

All of `skydockd`'s state is touched on one serial queue, `DaemonQueue.state`; async work hops
back to it with `DaemonQueue.run`.

## Shared context (memory, artifacts, handoffs)

What lets several agents work on one piece of work without each starting from scratch. The
model is in `SharedContext.swift`; storage in `Store+SharedContext.swift`; the rules in
`ContextService.swift`; the agents' side is SkyDock's MCP server and the person's side the
daemon socket (`Daemon+Context.swift`).

- **Tasks** group chats. A chat gets a task the first time it needs one (a task-scoped note, a
  handoff, a dispatched child), and chats it hands off to or dispatches join it.
- **Notes** (`memory_entries`) live in a place: `(global, "global")`, `(workspace, <folder>)`
  or `(task, <task id>)`. A key is unique per place; writing it again bumps `version`, and
  `expectedVersion` turns a stale write into a conflict instead of a lost update. Deleting
  leaves a tombstone, purged after 30 days. Search ranks with `bm25` (key weighted over
  content), boosted for the task scope and for pinned notes, and falls back to `LIKE` where
  SQLite lacks FTS5.
- **Artifacts** pass longer results by reference: agents get an id and a summary, and read the
  body a page of lines at a time (`skydock_artifact_get`).
- **Reach.** Every call resolves the caller's chat to a reach: its task, and its folder (for an
  automation run with a worktree, the automation's folder, so runs share notes with chats in
  that project). Agents read their task, folder and global notes; write task and folder notes
  (automation runs: task only); never write global notes. The person (the app and the CLI) can
  use every scope. Content matching a credential format (`SecretScanner`) is refused from agents.
- **Handoffs.** `sessions.handoff` builds a `HandoffCapsule` from facts SkyDock already has (the
  first and latest prompts, the latest answer, the last `execute` tool call and its status,
  errors and denied requests, pinned and recent notes, artifacts, and `git` branch, `diff
  --stat` and untracked files, each with a timeout) and renders it as the new chat's first
  message, aiming at 500–1,500 tokens. The prompt carries a `handoff` meta object, which the app
  shows as a card instead of the raw capsule.
- **MCP surface.** `skydock_memory_*` and `skydock_artifact_*` tools, and the resources
  `skydock://workspace/pinned` and `skydock://task/current`. The read-only tools are answered by
  SkyDock itself when an agent asks permission to use them (`ToolAllowlist.isSkyDockReadOnly`),
  matched on both server and tool name.
- **Events.** Writes publish `context.updated` (`area`, `scope`, `scopeID`); the app's Notes &
  Files panel reloads on them.

### Sign-in routing and budgets

`ProviderSettings.chatAuth` and `automationAuth` (`auto`, `subscription`, `api_key`) decide each
launch in `Daemon.launchSpec(for:purpose:)`: `subscription` passes no key and strips provider
key variables inherited from the login shell; `api_key` refuses to start without a saved key.
Because the purpose is part of the process pool's key, a chat and an automation in the same
folder never share a process signed in the wrong way. ACP `usage_update` reports flow into
`ChatUsage` (shown in the chat header and sent as `session.usage`); `Automations` stops a run
whose reported cost passes its `maxCostUSD`.

## Trust boundaries

What each boundary allows, and what enforces it. [SECURITY.md](SECURITY.md) lists what counts
as a vulnerability.

| Boundary | Who can cross | Enforced by |
|---|---|---|
| The app's socket (`ipc.sock`) | Your user account | 0600 socket in a 0700 folder, and the peer's user id checked on every connection (`UnixSocketServer`) |
| `skydock://` links | Any app or web page that opens a link | `CommandRouter` treats link origin as untrusted: links can't play sounds, use file or app icons, add Open buttons or files, or uninstall |
| The daemon socket (`daemon.sock`) | Your user account | 0600 in the 0700 `~/.skydock`, peer user id checked (`DaemonProtocol.swift`) |
| SkyDock's MCP endpoint (`http://127.0.0.1:<port>/mcp`) | Agents SkyDock started, and tools you give the main token | Loopback only; a bearer token on every call (each chat's agent gets its own, so a call always names the chat it came from; the main token is in the Keychain); browser `Origin` must be local; per-caller rate limits and a dispatch depth limit (`MCPService`, `SkyDockMCP`) |
| The stdio MCP bridge (`skydockd mcp-stdio`, `skydock mcp`) | Agents and apps on this Mac | Relays over the daemon socket, carrying the chat's token |
| Webhooks (`POST /hooks/<automation id>`) | Anyone who has that automation's token | Per-automation bearer token in the Keychain, compared in constant time; unknown automations and wrong tokens get the same answer; body capped and passed only as `{{input}}` |
| The A2A server | Off by default; on, anyone with its token | Loopback by default; bearer token in the Keychain; only automations you mark as offered |
| Remote agents (A2A client) | The agents you add | Their token goes only to their own endpoint; an Agent Card can't point SkyDock at another site, downgrade to `http`, or reach a private address from a public card, and redirects stay on the site (`A2A.endpointProblem`, `A2ADriver`) |
| Agent file access (ACP `fs/read_text_file`, `fs/write_text_file`) | The chat's agent | The opened file's real path (`F_GETPATH`) must be inside the chat's folder; regular files only; writes go to an `O_EXCL` temporary file renamed into place with `renameat`; files you attach are also readable (`ACPDriver`) |
| Shared context (notes, artifacts) | Agents within their chat's reach; you everywhere | `ContextService.reach` and `place(for:writer:reach:)`: task and folder only for agents, task only for automation runs, global for you only; credential-shaped content refused from agents |
| Agents calling SkyDock's tools | The chat's agent | Bound to its chat: related chats only, deletes only its descendants, new chats inside its folder; automation runs can't create, dispatch or delete chats or run automations (`MCPService`) |
| Agent actions (commands, edits) | You decide | Permission requests come to the notch; unattended runs answer them by the automation's policy, in their own git worktree, with a hard time limit |
| Secrets | `skydockd` | The Keychain (service `app.skydock.secrets`, this device only); an API key reaches only its own provider's agents, as an environment variable (Gemini and Antigravity share the Gemini key), and not at all when that purpose is set to the subscription sign-in; MCP servers only `user.*` secrets, A2A agents only `a2a.<id>` or `user.*` |
| Adapters SkyDock installs | npm and nodejs.org | `npm ci --ignore-scripts` from committed lockfiles (every package's integrity hash); Node.js archives checked against pinned SHA-256 digests |

An agent's own permission prompts are advice, not a sandbox: an agent in an unrestricted mode
can do anything your account can. That's why unattended runs get a worktree and a time limit,
and why agents started by other agents never get a mode that allows more than their parent's.

## Design records

Lasting decisions and why they were made are in [docs/adr](docs/adr/):

- [0001: The Agent Hub as a control plane](docs/adr/0001-agent-control-plane.md)
