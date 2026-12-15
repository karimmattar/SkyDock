## What and why

<!-- What does this change, and what problem does it solve? Link the issue if there is one. -->

## How it was tested

<!-- `swift test`, a manual check in the app, new UI snapshots (`SkyDock --render-snapshots <dir>`)… -->

## Checklist

- [ ] `swift test` passes (and, for Agent Hub changes, `scripts/smoke-agent-service.sh`)
- [ ] New logic in `SkyDockKit` has tests
- [ ] UI changes follow [docs/DesignSystem.md](https://github.com/karimmattar/SkyDock/blob/main/docs/DesignSystem.md)
      and work in Light and Dark Mode
- [ ] User-visible changes are in the `Unreleased` section of [CHANGELOG.md](https://github.com/karimmattar/SkyDock/blob/main/CHANGELOG.md)
- [ ] No new network access, permissions, or data stored outside SkyDock's own places
      (`~/Library/Application Support/SkyDock`, `~/.skydock`, and the Keychain items of service
      `app.skydock.secrets`), or it is explained above
- [ ] Anything that crosses a trust boundary (sockets, the MCP and A2A endpoints, webhooks, agent
      file access, `skydock://` links) still matches [SECURITY.md](https://github.com/karimmattar/SkyDock/blob/main/SECURITY.md)
