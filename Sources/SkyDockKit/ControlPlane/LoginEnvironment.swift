import Foundation

/// The environment agents need, as a Terminal window would have it.
///
/// Apps and LaunchAgents don't read `~/.zshrc`, so Homebrew, `node`, `uv` and the agents'
/// own CLIs are missing from their `PATH`. The daemon runs the person's login shell once
/// (`$SHELL -ilc`, then `-lc` if that fails), reads its environment, and puts SkyDock's pinned
/// adapters (`~/.skydock/bin`) first.
public enum LoginEnvironment {
    /// Printed before `env -0`, so anything a shell prints at startup is skipped.
    public static let marker = "__SKYDOCK_ENV_7c1e__"

    /// Arguments that print the shell's environment after the marker. `interactive` also reads
    /// `.zshrc`/`.bashrc`, where many people set `PATH` (nvm, pyenv).
    public static func captureArguments(shell: String, interactive: Bool) -> [String] {
        let script = "printf '%s\\0' '\(marker)'; /usr/bin/env -0"
        let isFish = (shell as NSString).lastPathComponent == "fish"
        if isFish {
            return interactive ? ["-i", "-l", "-c", script] : ["-l", "-c", script]
        }
        return [interactive ? "-ilc" : "-lc", script]
    }

    /// Environment for the capture itself: no auto-updates or prompts from shell frameworks.
    public static func captureEnvironment(base: [String: String]) -> [String: String] {
        var env = base
        env["DISABLE_AUTO_UPDATE"] = "true"        // oh-my-zsh
        env["ZSH_DISABLE_COMPFIX"] = "true"
        env["SKYDOCK_ENV_CAPTURE"] = "1"           // lets people skip slow setup in their rc files
        env["TERM"] = env["TERM"] ?? "dumb"
        return env
    }

    /// Reads `KEY=value` entries separated by NUL bytes after the marker.
    public static func parse(_ output: Data) -> [String: String]? {
        let bytes = [UInt8](output)
        let markerBytes = Array(marker.utf8) + [0]
        guard let start = find(markerBytes, in: bytes) else { return nil }
        var result: [String: String] = [:]
        var index = start + markerBytes.count
        while index < bytes.count {
            let end = bytes[index...].firstIndex(of: 0) ?? bytes.count
            let entry = String(decoding: bytes[index..<end], as: UTF8.self)
            if let eq = entry.firstIndex(of: "="), eq != entry.startIndex {
                result[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
            }
            index = end + 1
        }
        return result.isEmpty ? nil : result
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        var i = 0
        while i <= haystack.count - needle.count {
            if haystack[i] == needle[0], Array(haystack[i..<i + needle.count]) == needle { return i }
            i += 1
        }
        return nil
    }

    /// Folders where developer tools usually live, added when the shell doesn't name them.
    public static func wellKnownPaths(home: String) -> [String] {
        [
            "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
            home + "/.local/bin", home + "/.npm-global/bin", home + "/.bun/bin", home + "/.volta/bin",
            home + "/.cargo/bin", home + "/Library/pnpm",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
    }

    /// Variables that describe the capturing shell rather than the person's setup.
    static let dropped: Set<String> = ["_", "PWD", "OLDPWD", "SHLVL", "SKYDOCK_ENV_CAPTURE", "DISABLE_AUTO_UPDATE",
                                       "ZSH_DISABLE_COMPFIX", "TERM_SESSION_ID", "CLAUDECODE"]

    /// The environment agents get: the shell's (or, without one, the daemon's own), with
    /// SkyDock's pinned adapters first on the `PATH` and the usual tool folders at the end.
    public static func merge(captured: [String: String]?, current: [String: String], home: String,
                             pinnedBin: String) -> [String: String] {
        var env = captured ?? current
        for key in dropped { env.removeValue(forKey: key) }
        env["HOME"] = env["HOME"] ?? home
        var entries = [pinnedBin]
        entries += (env["PATH"] ?? current["PATH"] ?? "").split(separator: ":").map(String.init)
        entries += wellKnownPaths(home: home)
        var seen = Set<String>()
        env["PATH"] = entries.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    /// Finds `name` on `path` (a `PATH` value). Absolute paths are checked as they are.
    public static func resolve(_ name: String, path: String,
                               isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        if name.contains("/") {
            return name.hasPrefix("/") && isExecutable(name) ? name : nil
        }
        for dir in path.split(separator: ":") where !dir.isEmpty {
            let candidate = String(dir) + "/" + name
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }
}
