# ADR 0001: The Agent Hub as a control plane

- **Status:** accepted, implemented in the Agent Hub (Unreleased, after 2.0.0)
- **Date:** 2026-12-15

## Context

People run several coding agents (Claude, GPT through Codex, Gemini, Antigravity) side by
side, each in its own terminal with its own config files, sign-in and history. SkyDock already
sits in the notch, where it can show what's happening and ask for a decision without taking
over the screen. The goal: list, start, continue and delete chats with any of these agents,
answer their permission requests from the notch, hand work from one agent to another, and run
agents unattended on a schedule or a trigger, all from SkyDock.

Three open protocols cover the boundaries involved:

- **ACP** (Agent Client Protocol): a client drives a local coding agent over JSON-RPC on stdio
  (sessions, prompts, streamed updates, permission requests, file access through the client).
- **MCP** (Model Context Protocol): agents call tools. A client can hand an agent the MCP
  servers to use when it opens a session.
- **A2A** (Agent2Agent): one agent delegates long-running tasks to another over HTTP, found
  through its Agent Card.

Consumer web chats (the providers' websites) have no supported API, so they're out of scope.

## Decision

1. **A separate service, not the app.** `skydockd` is a LaunchAgent (`SMAppService`) that owns
   the agents, the database, the MCP and A2A servers and the scheduler. SkyDock.app is a view
   onto it over a Unix socket (`~/.skydock/daemon.sock`, JSON-RPC with an event stream). Chats
   keep running while the app quits or updates.
2. **Swift, no third-party packages.** The service is Swift like the rest of SkyDock, with
   its own small implementations of JSON-RPC, ACP, MCP, A2A, HTTP and SQLite access. One
   language and toolchain, nothing to vet or update outside the repository, and it shares the
   data model with the app and the CLI through `SkyDockKit`.
3. **SQLite is the source of truth.** Every chat has a SkyDock id mapped to its provider,
   transport and the provider's own session id. Events are normalized into one log
   (`session_events`). Deleting a chat removes SkyDock's record at once and asks the provider to
   forget it where it can.
4. **ACP for local agents.** One warm process per (provider, folder), reaped after 15 idle
   minutes, each in its own process group. The agents' capabilities are read from `initialize`
   rather than assumed, and both mode APIs (`session/set_mode` and config options) are
   supported.
5. **MCP in both directions.** SkyDock injects a chat's MCP profile into its session, so servers
   are set up once for every agent. SkyDock also serves its own tools (list and read chats,
   start or dispatch a chat to another agent, run an automation, notify the notch) over loopback
   HTTP with a per-chat token, and over a stdio bridge for agents that prefer it.
6. **A2A for remote agents**, as a client (remote agents appear next to local ones) and as an
   optional server (off by default) that offers chosen automations to other machines.
7. **Approvals in the notch**: Allow Once (⌘↵), Allow Session (⇧⌘↵), Deny (⌘⌫), armed after a
   short delay so a keystroke already in flight can't approve.
8. **Unattended runs are contained by SkyDock, not by the agent.** An agent's permission
   prompts are advice. Automations run in their own git worktree, answer permissions by a policy
   (read only by default), honor a command allowlist, and stop at a hard time limit; the Mac
   stays awake while they run.
9. **Your sign-in, or your API key.** SkyDock runs the providers' own programs with whatever
   sign-in they already have, and never reads or stores their login tokens. API keys you add go
   to the Keychain and reach an agent only as an environment variable when it starts.
10. **SkyDock installs the agents it can.** Claude's, Codex's and Gemini CLI's adapters are
    installed from committed lockfiles (`npm ci --ignore-scripts`), with Node.js downloaded and
    checked against a pinned digest when the Mac has none. Gemini CLI stopped accepting personal
    Google sign-ins, so Antigravity (`agy acp`) is a fourth provider; it comes from Google's own
    installer.

## Consequences

- One more process to install, start, upgrade and uninstall (the app registers and removes the
  LaunchAgent; the uninstaller and the Homebrew cask clean up `~/.skydock`).
- No App Sandbox: agents must work in your project folders. The trust boundaries this creates
  (sockets, loopback endpoints, tokens, worktrees, file access) are listed in
  [ARCHITECTURE.md](../../ARCHITECTURE.md#trust-boundaries) and in scope in
  [SECURITY.md](../../SECURITY.md).
- Writing the protocols ourselves means following their revisions ourselves: ACP adapters
  change fields between versions, and MCP's 2026 revision replaced `initialize`; SkyDock speaks
  both MCP eras and both A2A card locations.
- Adapter versions are pinned and tested per release; updating one is a deliberate step
  (`scripts/update-adapters.sh`) followed by a live check with each agent.
- Subscription plans limit usage over rolling windows, so heavy unattended use is better
  served by an API key.

## Not done yet

- **Shared context between agents**: a memory store with full-text search, artifacts passed by
  reference, and a compact handoff summary when work moves from one agent to another.
- **Container isolation** for unattended runs, as an alternative to worktrees.
- **Routing and budgets**: choosing subscription or API key per chat or automation, and a cost
  cap per unattended run.
- **Sign in from SkyDock**: a button that opens Terminal with the provider's login command when
  an agent needs a sign-in.
