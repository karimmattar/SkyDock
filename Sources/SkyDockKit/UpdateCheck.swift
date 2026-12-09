import Foundation

/// The newest published release of SkyDock, as reported by GitHub's "latest release" API
/// (`SkyDockInfo.releasesAPI`). The update check asks for nothing else and sends nothing.
public struct ReleaseInfo: Equatable {
    /// The release tag, e.g. `v1.3.0`.
    public let tag: String
    public let version: SemanticVersion
    /// The release's page on GitHub. Always inside `SkyDockInfo.releasesURL`.
    public let pageURL: URL

    public init(tag: String, version: SemanticVersion, pageURL: URL) {
        self.tag = tag
        self.version = version
        self.pageURL = pageURL
    }

    /// Parses the API's JSON. Returns nil for drafts, prereleases, tags that aren't versions,
    /// and pages outside `releasesURL`: the app opens this link when someone clicks "Download",
    /// so it must never point anywhere but SkyDock's own releases.
    public static func parse(_ data: Data, releasesURL: String = SkyDockInfo.releasesURL) -> ReleaseInfo? {
        guard data.count <= 1_048_576,
              let json = try? JSONParser.parse(String(decoding: data, as: UTF8.self)),
              let tag = json["tag_name"]?.stringValue, tag.count <= 64,
              let version = SemanticVersion(tag), version.prerelease == nil,
              json["draft"]?.boolValue != true, json["prerelease"]?.boolValue != true,
              let page = json["html_url"]?.stringValue, isReleasePage(page, releasesURL: releasesURL),
              let pageURL = URL(string: page) else { return nil }
        return ReleaseInfo(tag: tag, version: version, pageURL: pageURL)
    }

    /// True when this release is newer than `currentVersion` (for example `SkyDockInfo.version`).
    public func isNewer(than currentVersion: String) -> Bool {
        guard let current = SemanticVersion(currentVersion) else { return false }
        return current < version
    }

    /// `https://github.com/<owner>/<repo>/releases/…` with nothing that could change the host.
    static func isReleasePage(_ text: String, releasesURL: String) -> Bool {
        guard text.hasPrefix(releasesURL + "/"), !text.contains(".."), !text.contains("@"),
              let url = URL(string: text), url.scheme == "https", url.host == "github.com" else { return false }
        return true
    }
}
