import Foundation

/// An agent adapter SkyDock installs for people and keeps at the version this release was
/// tested with. The version and a lockfile for each live in `Resources/Adapters/<provider>`
/// (see `scripts/update-adapters.sh`): `npm ci` installs exactly that tree, every package
/// checked against its integrity hash, with install scripts off.
public struct ManagedAdapter: Sendable, Equatable {
    public let provider: AgentProvider
    /// The npm package.
    public let package: String
    /// The package's `bin` entry SkyDock runs (with Node.js, so its `#!` line doesn't matter).
    public let bin: String
    /// Arguments that put it in ACP mode.
    public let arguments: [String]
    /// The oldest Node.js major version it runs on.
    public let minimumNodeMajor: Int
    /// Roughly what installing it downloads, for the person to see.
    public let approximateSize: String
}

public enum AdapterCatalog {
    /// nil: SkyDock doesn't install this provider's agent (Antigravity's CLI installs and updates itself).
    public static func adapter(for provider: AgentProvider) -> ManagedAdapter? {
        switch provider {
        case .claude:
            return ManagedAdapter(provider: .claude, package: "@agentclientprotocol/claude-agent-acp", bin: "claude-agent-acp",
                                  arguments: [], minimumNodeMajor: 22, approximateSize: "380 MB")
        case .gpt:
            return ManagedAdapter(provider: .gpt, package: "@agentclientprotocol/codex-acp", bin: "codex-acp",
                                  arguments: [], minimumNodeMajor: 22, approximateSize: "380 MB")
        case .gemini:
            return ManagedAdapter(provider: .gemini, package: "@google/gemini-cli", bin: "gemini",
                                  arguments: ["--acp"], minimumNodeMajor: 22, approximateSize: "100 MB")
        case .antigravity:
            return nil
        }
    }

    // MARK: Node.js

    /// The Node.js SkyDock downloads when the Mac has none it can use: the current LTS, checked
    /// against these SHA-256 sums (from nodejs.org's SHASUMS256.txt) before it's unpacked.
    public static let nodeVersion = "26.15.0"
    public static let nodeChecksums: [String: String] = [
        "arm64": "6de622de10ad1bd66a25d6d5d9cef09aafc9b9985a79e83dfa0d52f0c93be406",
        "x64": "4cb7bb2d4757f21159359588d340a77df31c6055af4948e0891de910474f7f06",
    ]

    /// `node-v26.15.0-darwin-arm64`: the archive's top folder.
    public static func nodeFolderName(arch: String) -> String { "node-v\(nodeVersion)-darwin-\(arch)" }

    public static func nodeArchiveURL(arch: String) -> URL {
        URL(string: "https://nodejs.org/dist/v\(nodeVersion)/\(nodeFolderName(arch: arch)).tar.gz")!
    }

    /// The major version in `node --version` output (`v24.14.1` → 24).
    public static func nodeMajor(_ output: String) -> Int? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("v"), let major = text.dropFirst().split(separator: ".").first else { return nil }
        return Int(major)
    }

    // MARK: Packages

    /// The script a package.json's `bin` names: `{"bin": {"gemini": "bundle/gemini.js"}}`, or a
    /// plain string for a package with one command. Paths that leave the package are refused.
    public static func binScript(packageJSON: JSONValue, bin: String) -> String? {
        let script = packageJSON["bin"]?[bin]?.stringValue ?? packageJSON["bin"]?.stringValue
        guard let script, !script.isEmpty, !script.hasPrefix("/"),
              !script.split(separator: "/").contains("..") else { return nil }
        return script.hasPrefix("./") ? String(script.dropFirst(2)) : script
    }

    /// The version a SkyDock adapter manifest (`Resources/Adapters/<provider>/package.json`) pins.
    public static func pinnedVersion(manifest: JSONValue, package: String) -> String? {
        manifest["dependencies"]?[package]?.stringValue
    }
}

/// Which program SkyDock runs for a provider, and the state of the adapter it installs.
public struct AdapterStatus: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// The adapter SkyDock installed and keeps up to date.
        case skydock
        /// A command set for this provider (Settings, or a test override).
        case custom
        /// A program the person put in `~/.skydock/bin`.
        case pinned
        /// One found on the login shell's PATH.
        case system
    }

    public enum State: String, Codable, Sendable {
        case idle, installing, failed
    }

    /// What runs now (nil: nothing found).
    public var source: Source?
    /// The version SkyDock installed, if it did.
    public var installedVersion: String?
    /// The version this release was tested with.
    public var testedVersion: String?
    public var state: State
    /// Why the last install failed, or what an install is doing.
    public var detail: String?
    /// Roughly what installing downloads.
    public var size: String?

    public init(source: Source? = nil, installedVersion: String? = nil, testedVersion: String? = nil, state: State = .idle,
                detail: String? = nil, size: String? = nil) {
        self.source = source
        self.installedVersion = installedVersion
        self.testedVersion = testedVersion
        self.state = state
        self.detail = detail
        self.size = size
    }

    /// SkyDock's install is missing or older than the tested version.
    public var needsInstall: Bool {
        guard let testedVersion else { return false }
        return installedVersion != testedVersion
    }
}
