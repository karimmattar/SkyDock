# Releasing SkyDock

For maintainers: how a version goes from a branch to a published release, and the one-time setup
behind it. Contributing a change? Start with [CONTRIBUTING.md](CONTRIBUTING.md).

## Releasing a new version

1. **Start the version.** `scripts/bump-version.sh 2.1.0` sets the version, raises the build
   number and adds a `## [2.1.0] - Unreleased` section to [CHANGELOG.md](CHANGELOG.md).
2. **Describe it.** Fill in that section as you work. Its text becomes the release notes.
3. **Date it.** When it's ready, replace `Unreleased` with the date (`2026-12-24`), check with
   `scripts/check-release.sh 2.1.0`, and merge the pull request into `main`.
4. **Tag it.** On the merged commit on `main`:
   ```sh
   git switch main && git pull --ff-only
   scripts/check-release.sh 2.1.0
   git tag -s v2.1.0 -m "SkyDock 2.1.0"      # -a instead of -s if you don't sign tags
   git push origin v2.1.0
   ```
5. **Approve it.** CI builds and tests on Linux, Apple silicon and Intel, then the release
   job waits for your approval (Actions → the run → **Review deployments**). It publishes
   the DMG, ZIP, checksums, a build provenance attestation and the Homebrew cask
   (`skydock.rb`). With the Developer ID secrets set, it signs and notarizes them first.
6. **Update Homebrew.** Copy `skydock.rb` from the release to `Casks/skydock.rb` in your tap
   repository (below), so `brew upgrade` finds the new version.

Release tags can't be moved or deleted once pushed, so a mistake means a new patch version.
The release job stops without publishing if the tagged commit isn't on `main`, the version
already has a release, the tag doesn't match the app's version, or the CHANGELOG section is
missing, still marked Unreleased, or has empty bullets. Installed copies find the new version
through the update check (Settings → About → Check Now).

## Refresh the pictures and the demo

After a UI change, redraw the User Guide's pictures, the README's and the demo video from the
app's own views (sample data, no screen recording). Do it after `scripts/bump-version.sh`, since
Settings shows the version:

```sh
scripts/build-app.sh
"dist/SkyDock.app/Contents/MacOS/SkyDock" --render-showcase /tmp/showcase
python3 scripts/docs/make-media.py all /tmp/showcase   # needs Pillow and Xcode's command line tools; no ffmpeg
```

The two wide pictures in the README are arranged from the ones in `docs/images`, so
`python3 scripts/docs/make-media.py readme` remakes just those, on any system.

## Signing and notarization

Without an Apple Developer account, releases are ad-hoc signed: they work, but macOS asks people
to confirm the first launch in System Settings, and permissions may need granting again after an
update. With a Developer ID certificate the release job signs the app with hardened runtime and
has Apple notarize it, so it opens like any App Store app. Add five secrets to the `release`
environment (only the approved release job can read them):

```sh
# Developer ID Application certificate and private key, exported from Keychain Access as .p12
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERTIFICATE --env release
gh secret set DEVELOPER_ID_CERTIFICATE_PASSWORD --env release   # the .p12 export password
gh secret set NOTARY_APPLE_ID --env release     # the Apple Account of the developer team
gh secret set NOTARY_TEAM_ID --env release      # 10-character Team ID (developer.apple.com → Membership)
gh secret set NOTARY_PASSWORD --env release     # an app-specific password from account.apple.com
```

The job re-signs the very app the smoke tests ran (nothing is rebuilt), notarizes the DMG,
staples the ticket to the DMG and the app, and checks the result with `spctl` before
publishing. To build a signed copy on your own Mac instead:
`SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=<notarytool profile> scripts/build-app.sh`.

## Homebrew

Each release carries a ready-made cask, `skydock.rb` (written by `scripts/make-cask.sh`).
Publish it once from a tap repository named `homebrew-tap`:

```sh
gh repo create homebrew-tap --public --description "Homebrew casks for SkyDock"
git clone https://github.com/<you>/homebrew-tap && cd homebrew-tap && mkdir Casks
gh release download v2.0.0 --repo <you>/SkyDock --pattern skydock.rb --dir Casks
git add Casks && git commit -m "skydock 2.0.0" && git push
```

People then install and update with `brew install --cask <you>/tap/skydock` and `brew upgrade`.
The cask also links the `skydock` command, stops the Agent Hub's background service on
`brew uninstall`, and removes SkyDock's files (including `~/.skydock`) on `brew uninstall --zap`.
API keys the Agent Hub saved in the Keychain are removed by SkyDock's own uninstaller, which a
cask can't run for you.
Builds that aren't notarized show a short note about the first launch.

## Repository protection

The rules for `main` and release tags are kept in [`.github/rulesets`](.github/rulesets).
After creating the repository on GitHub and pushing `main`, apply them (and the merge,
Actions, environment and security settings) once with the GitHub CLI as an admin:

```sh
scripts/setup-github.sh            # or: scripts/setup-github.sh owner/repo
```

| Rule | Effect |
|---|---|
| main: pull requests with passing CI | No direct pushes, force pushes or deletion; linear history; CI on Linux, Apple silicon and Intel must pass on an up-to-date branch. Applies to admins too. |
| main: code owner review | One approving review from a code owner ([CODEOWNERS](.github/CODEOWNERS)), re-requested after new pushes. Admins may merge their own pull requests (still with passing CI). |
| Release tags: maintainers only | Only admins can create `v*` tags. |
| Release tags: immutable | Nobody can move or delete a `v*` tag. |
| `release` environment | Only `v*` tags can deploy, and a maintainer approves every release. |
