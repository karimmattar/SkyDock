import Foundation

/// Facts about this build of SkyDock, shared by the app, the CLI and the release tooling.
///
/// `version` and `build` are the single source of truth for the app's version. They are read
/// (with `sed`) by `scripts/build-app.sh`, `scripts/bump-version.sh` and the release job in
/// `.github/workflows/ci.yml`, so keep each on one line in the form `static let x = "…"`.
public enum SkyDockInfo {
    /// Product name, as shown to people. One word, capital S and D.
    public static let name = "SkyDock"
    public static let version = "2.1.1"
    public static let build = "6"
    public static let bundleIdentifier = "app.skydock.SkyDock"

    /// GitHub `owner/name` of the project. Every link below is derived from it.
    public static let repositorySlug = "karimmattar/SkyDock"
    public static let repositoryURL = "https://github.com/" + repositorySlug
    public static let releasesURL = repositoryURL + "/releases"
    public static let issuesURL = repositoryURL + "/issues"
    public static let changelogURL = repositoryURL + "/blob/main/CHANGELOG.md"
    public static let releasesAPI = "https://api.github.com/repos/" + repositorySlug + "/releases/latest"
}
