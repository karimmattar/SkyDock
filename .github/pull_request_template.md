## What and why

<!-- What does this change, and what problem does it solve? Link the issue if there is one. -->

## How it was tested

<!-- `swift test`, a manual check in the app, new UI snapshots (`SkyDock --render-snapshots <dir>`)… -->

## Checklist

- [ ] `swift test` passes
- [ ] New logic in `SkyDockKit` has tests
- [ ] UI changes follow [docs/DesignSystem.md](../docs/DesignSystem.md) and work in Light and Dark Mode
- [ ] User-visible changes are in the `Unreleased` section of [CHANGELOG.md](../CHANGELOG.md)
- [ ] No new network access, permissions, or data stored outside `~/Library/Application Support/SkyDock`
      (or it is explained above)
