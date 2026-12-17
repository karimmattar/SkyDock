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
  island or a tab other than Mirror, opening the Command Bar (without typing into it) or
  reporting agent status. Link requests can't use icons from files or other apps, "Open"
  buttons, sounds or haptics. Their agent status carries no project folder and stays apart from
  sessions the hooks reported, and their text loses control and text-direction characters.
  They can't add files or uninstall.
- **Agent hooks and shell integration**: SkyDock's edits to `~/.claude/settings.json`,
  `~/.codex/config.toml`, `~/.gemini/settings.json` and shell startup files changing anything
  other than its own entries, or a hook blocking or misleading the agent.
- **Stored data**: clipboard history, shelf and notes readable by another account, or
  concealed/transient pasteboard items (password managers) being stored.
- **Settings import**: an imported file running commands without the confirmation that lists
  new Quick Actions.
- **Update check**: the "Download" link leading anywhere but this repository's releases.
- **The media bridge** (`Sources/SkyDockMediaBridge`), loaded into the system `/usr/bin/perl`.
- **Release integrity**: a published build that doesn't match its provenance attestation.

Out of scope: anything that already requires running code as your user (it could edit
SkyDock's files directly), and issues in macOS itself.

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
