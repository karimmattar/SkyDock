# Security policy

## Reporting a vulnerability

Please report security issues **privately** through GitHub:
[**Report a vulnerability**](https://github.com/karimmattar/SkyDock/security/advisories/new)
(Security tab → Advisories → Report a vulnerability). Don't open a public issue.

Include what an attacker can do, the steps or a proof of concept, and the SkyDock and macOS
versions you tested. You'll get an acknowledgement within a week. Fixes ship in a new release
with a security advisory that credits you, unless you'd rather not be named.

## Supported versions

Only the [latest release](https://github.com/karimmattar/SkyDock/releases/latest) receives
security fixes. SkyDock checks for updates once a day (Settings → About).

## What counts

SkyDock runs with your account's permissions and can be granted Accessibility, Calendars,
Reminders, Camera, Screen Recording and Automation access, so these are in scope:

- **The control socket** (`~/Library/Application Support/SkyDock/ipc.sock`): another user
  account connecting to it, or any process making SkyDock act beyond the documented commands.
- **`skydock://` links**, which any web page can open: anything beyond showing a banner or a
  live activity, starting a timer or Keep Awake (for up to a day), opening or closing the
  island or a tab other than Mirror, or opening the Command Bar (without typing into it). Link
  requests can't use icons from files or other apps, "Open" buttons, sounds or haptics, and
  their text loses control and text-direction characters. They can't add files or uninstall.
- **Shell integration and agent hooks**: SkyDock's edits to shell startup files, or the hooks
  it adds to and removes from agents' settings files (`~/.claude/settings.json`,
  `~/.codex/hooks.json` and `config.toml`, `~/.gemini/settings.json`, `~/.gemini/config/hooks.json`,
  `~/.cursor/hooks.json`, `~/.codeium/windsurf/hooks.json`, `~/.qwen/settings.json`,
  `~/.factory/settings.json`, and its own `~/.copilot/hooks/skydock.json`) when you switch
  Terminal Sessions on or off, changing anything other than its own entries. Hooks are only added from Settings or `skydock install-hooks`,
  and agent events are accepted only over SkyDock's own socket, never from `skydock://` links.
- **Stored data**: clipboard history, shelf and notes readable by another account, or
  concealed/transient pasteboard items (password managers) being stored.
- **Settings import**: an imported file running commands without the confirmation that lists
  new Quick Actions.
- **Update check**: the "Download" link leading anywhere but this repository's releases.
- **The media bridge** (`Sources/SkyDockMediaBridge`), loaded into the system `/usr/bin/perl`
  by `Resources/media-bridge.pl`, which loads only the library bundled next to it in the same
  app (`Contents/Frameworks/libSkyDockMediaBridge.dylib`, not writable by other users), and
  in particular any way to make it load another library.
- **Release integrity**: a published build that doesn't match its provenance attestation.

The Agent Hub adds a background service, `skydockd`, which the app registers as a
LaunchAgent. It runs with your account's rights (no App Sandbox, so agents can work in your
project folders) and owns the chat database, the agent processes, the MCP and A2A servers and
the automation scheduler. These are in scope too:

- **The agent service's socket** (`~/.skydock/daemon.sock`, 0600 in a 0700 folder, peer UID
  checked): another user account connecting, or anything reaching it from a web page.
- **SkyDock's MCP endpoint** (Streamable HTTP on 127.0.0.1, bearer token): a call accepted
  without the current token or from a non-loopback `Origin` (DNS rebinding), or a tool reaching
  further than documented. An agent in a SkyDock chat is bound to its chat: it lists and reads
  only related chats (same task, same folder or inside it, its own parents and children),
  deletes only chats descended from it, and starts chats only inside its own folder. A run of
  an automation can't create, dispatch or delete chats or run automations. Reaching past any of
  these is in scope.
- **Shared context** (notes, artifacts, handoffs): an agent reading or writing notes or
  artifacts outside its chat's task and folder, an agent changing global notes, an automation
  run writing anything but its own task's notes, a note or artifact that matches a known
  credential format being accepted from an agent, or an artifact file (`<database
  folder>/artifacts`, 0600) being served when it no longer matches its recorded SHA-256.
- **Automatic approval**: SkyDock answers permission requests for its own read-only tools
  (`skydock_list_chats`, `skydock_get_chat`, `skydock_memory_search`, `skydock_memory_list`,
  `skydock_artifact_get`, `skydock_artifact_list`) itself. Any other tool, or another server's
  tool with one of these names, being approved this way is in scope.
- **Tools in chats with a model** (SkyDock as an MCP client): a tool call running without
  the person allowing it (once, or for that tool in that chat), a server outside the chat's
  chosen profile being started, SkyDock's own tools being offered to these chats, or a
  server's program inheriting more of SkyDock's environment than `HOME`, `LOGNAME`, `PATH`,
  `SHELL`, `TERM`, `USER`, `LANG` and `TMPDIR` plus what its own settings name.
- **Automation webhooks** (`POST /hooks/<id>` on 127.0.0.1, a token per automation): starting
  an automation without its token.
- **The LLM gateway** (off by default; 127.0.0.1 only, its own bearer token): a request
  accepted without the token or from a non-loopback `Origin` or `Host` (DNS rebinding),
  listening beyond loopback, a provider's key sent anywhere but that provider's own address
  (or over plain `http` to anything but this Mac, or after a redirect to another site), or a
  message or answer written to the database or logs (the request log keeps metadata only).
- **The A2A server** (off by default): exposing an automation that isn't marked for it,
  accepting a request without the token, or listening beyond loopback while **Reachable from
  other devices on your network** is off.
- **Secrets**: API keys and MCP secrets leaving the Keychain other than as environment
  variables or headers for the one agent or server they belong to, when it starts, or showing
  up in the database, logs or transcripts. MCP servers can use only secrets named `user.*`; a
  remote agent's token only `a2a.<its id>` or `user.*`. With sign-in set to **My subscription
  sign-in**, an agent being started with an API key (SkyDock's or one inherited from the
  shell) is in scope.
- **Remote agents (A2A client)**: SkyDock following an Agent Card to an endpoint on another
  site, downgrading from `https` to `http`, reaching a loopback or private-network address
  from a public card, following a redirect off the site, or sending a remote agent's token
  anywhere else.
- **Unattended automations**: a run doing more than its approval policy allows (an edit under
  **Read only**, a command not on its allowlist, a change outside its worktree, an **Ask me**
  request approved without a person), or running past its time limit or, once its agent
  reports cost, its spending limit.
- **File access agents ask SkyDock for** (ACP `fs/read_text_file` and `fs/write_text_file`):
  reaching outside the chat's folder (or the attachments you sent it). SkyDock checks the path
  of the file it actually opened, reads only regular files, and writes through a temporary
  file renamed into place; a symbolic link, a race between the check and the open, or a
  special file defeating that is in scope.
- **Agents SkyDock installs**: Claude Code, Codex and Gemini CLI come from npm, pinned by the
  lockfiles in `Resources/Adapters` and installed with `npm ci --ignore-scripts`, so each
  package must match its `sha512` integrity hash and no install script runs. When the Mac has
  no Node.js 22 or later, SkyDock downloads a pinned Node.js release from nodejs.org and checks
  its SHA-256 before unpacking it. Installing anything other than the pinned packages, running
  a package's install script, or using a Node.js download that fails its check is in scope.
  Antigravity comes from Google's own installer; SkyDock only runs `agy acp` and never reads its
  credentials.

Out of scope: anything that already requires running code as your user (it could edit
SkyDock's files directly), issues in macOS itself, and what an agent does with permissions you
granted it, in its own tools, or at its provider.

## Verifying a download

Every release lists SHA-256 checksums and has a signed
[build provenance attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations)
that ties each file to the exact commit and CI run that built it:

```sh
shasum -a 256 -c SHA256SUMS.txt --ignore-missing
gh attestation verify SkyDock-<version>.dmg --repo karimmattar/SkyDock
```

## How releases are protected

- `main` only changes through pull requests that pass CI on Linux, Apple silicon and Intel.
  Changes from outside contributors also need a code owner's approval. Force pushes and
  deleting `main` are blocked.
- Release tags (`v*`) can only be created by maintainers, and can never be moved or deleted.
- A release is built by CI from the tagged commit, which must be on `main`, and is published
  only after a maintainer approves the `release` environment. Published releases are immutable.
- Workflows run with a read-only token. GitHub Actions are pinned to commit SHAs and updated
  by Dependabot. CodeQL scans the Swift code and the workflows.
- When the maintainer has added a Developer ID certificate, the approved release job signs the
  exact app the smoke tests ran, with hardened runtime, and has Apple notarize it. The
  certificate and notary credentials are secrets of the `release` environment, so no other job
  and no pull request can read them, and they live in a temporary keychain that is deleted when
  the job ends. Check a notarized copy with `spctl -a -vv /Applications/SkyDock.app`.

The rules live in [`.github/rulesets`](.github/rulesets) and are applied with
[`scripts/setup-github.sh`](scripts/setup-github.sh).
