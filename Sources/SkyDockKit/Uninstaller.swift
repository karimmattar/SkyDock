import Foundation

/// What SkyDock leaves on a Mac, and the portable pieces that remove it.
///
/// Removal runs in two phases:
/// 1. While the app still runs it undoes its integrations: Open at Login, the `skydock`
///    link, coding-agent hooks, shell setup lines and privacy permissions. The macOS-only
///    steps live in the app; the file edits are here so they can be tested anywhere.
/// 2. `cleanupCommand` starts a detached script that waits for the app to quit, then deletes
///    the data folders and the preferences domain, so nothing the app saves on its way out
///    survives.
public enum Uninstaller {

    // MARK: Data on disk

    /// A file or folder that only SkyDock uses.
    public struct DataLocation: Equatable {
        public enum Kind: String, CaseIterable {
            case appData, preferences, caches, networkStorage, windowState, webData, crashReports, agentBackups, agentHub

            public var title: String {
                switch self {
                case .appData: return "Clipboard history, shelf, notes and agent chats"
                case .preferences: return "Settings"
                case .caches: return "Caches"
                case .networkStorage: return "Network cache"
                case .windowState: return "Window positions"
                case .webData: return "Web data"
                case .crashReports: return "Crash reports"
                case .agentBackups: return "Agent settings backups"
                case .agentHub: return "The agents SkyDock runs, their worktrees and logs"
                }
            }
        }

        public let kind: Kind
        public let path: String
        public let bytes: Int64

        public init(kind: Kind, path: String, bytes: Int64) {
            self.kind = kind
            self.path = path
            self.bytes = bytes
        }
    }

    /// The fixed locations, whether or not they exist yet.
    public static func standardLocations(home: String, bundleIdentifier: String) -> [(kind: DataLocation.Kind, path: String)] {
        let library = home + "/Library"
        return [
            (.appData, library + "/Application Support/" + IPC.directoryName),
            (.preferences, library + "/Preferences/" + bundleIdentifier + ".plist"),
            (.caches, library + "/Caches/" + bundleIdentifier),
            (.networkStorage, library + "/HTTPStorages/" + bundleIdentifier),
            (.networkStorage, library + "/HTTPStorages/" + bundleIdentifier + ".binarycookies"),
            (.windowState, library + "/Saved Application State/" + bundleIdentifier + ".savedState"),
            (.webData, library + "/WebKit/" + bundleIdentifier),
            (.agentHub, home + "/" + SkyDockHome.directoryName),
            // Antigravity's settings for runs on SkyDock's models (its own settings stay).
            (.agentHub, home + "/.gemini/antigravity-cli/" + ProviderProfile.antigravitySettingsFolder),
        ]
    }

    static func crashReportsDirectory(home: String) -> String {
        home + "/Library/Logs/DiagnosticReports"
    }

    /// Crash reports are named after the process: `SkyDock-2026-12-09-101500.ips`.
    static func isCrashReportName(_ name: String) -> Bool {
        let prefix = "SkyDock"
        guard name.hasPrefix(prefix), name.count > prefix.count else { return false }
        let next = name[name.index(name.startIndex, offsetBy: prefix.count)]
        return next == "-" || next == "_" || next == "."
    }

    /// Every SkyDock location that exists, with its size on disk. Only locations that pass
    /// `isSafeToDelete` are listed (a backup next to an agent config kept outside the home
    /// folder, for example, is not), so the cleanup never refuses what the person was shown.
    public static func dataLocations(home: String, bundleIdentifier: String, agentConfigs: [AgentConfig],
                                     fileManager: FileManager = .default) -> [DataLocation] {
        var found: [DataLocation] = []
        for (kind, path) in standardLocations(home: home, bundleIdentifier: bundleIdentifier) where exists(path, fileManager) {
            found.append(DataLocation(kind: kind, path: path, bytes: size(of: path, fileManager)))
        }
        let reports = crashReportsDirectory(home: home)
        for name in ((try? fileManager.contentsOfDirectory(atPath: reports)) ?? []).sorted() where isCrashReportName(name) {
            let path = reports + "/" + name
            found.append(DataLocation(kind: .crashReports, path: path, bytes: size(of: path, fileManager)))
        }
        for config in agentConfigs where exists(config.backupPath, fileManager) {
            found.append(DataLocation(kind: .agentBackups, path: config.backupPath, bytes: size(of: config.backupPath, fileManager)))
        }
        return found.filter {
            isSafeToDelete($0.path, home: home, bundleIdentifier: bundleIdentifier)
                && !passesThroughSymlink($0.path, home: home)
        }
    }

    /// True when a folder between the home folder and `path` is a symbolic link. Deleting
    /// through one would reach outside the locations SkyDock checked (`~/Library/Caches` linked
    /// to another disk, say), so such paths are left alone. The path itself may be a link: `rm`
    /// removes the link, not what it points to.
    public static func passesThroughSymlink(_ path: String, home: String) -> Bool {
        guard path.hasPrefix(home + "/") else { return true }
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > home.count, folder.hasPrefix(home + "/") {
            var info = stat()
            if lstat(folder, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK) { return true }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    /// `fileExists` follows symlinks; a dangling link still has to go, so check the link itself too.
    static func exists(_ path: String, _ fileManager: FileManager) -> Bool {
        fileManager.fileExists(atPath: path) || (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil
    }

    /// Bytes used by a file, or by every regular file inside a folder.
    public static func size(of path: String, _ fileManager: FileManager = .default) -> Int64 {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { return 0 }
        func fileSize(_ p: String) -> Int64 {
            guard let attributes = try? fileManager.attributesOfItem(atPath: p),
                  attributes[.type] as? FileAttributeType == .typeRegular else { return 0 }
            return (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard isDirectory.boolValue else { return fileSize(path) }
        var total: Int64 = 0
        if let enumerator = fileManager.enumerator(atPath: path) {
            while let relative = enumerator.nextObject() as? String {
                total += fileSize(path + "/" + relative)
            }
        }
        return total
    }

    /// The cleanup script deletes only paths that pass this check: a SkyDock location inside
    /// `~/Library` or a `.skydock-backup` file inside the home folder. Anything else, including
    /// the home folder or `~/Library` themselves, is refused.
    public static func isSafeToDelete(_ path: String, home: String, bundleIdentifier: String) -> Bool {
        guard home.hasPrefix("/"), home.count > 1, !home.hasSuffix("/"),
              !bundleIdentifier.isEmpty, !bundleIdentifier.contains("/"),
              path.hasPrefix(home + "/"), !path.hasSuffix("/"), !path.contains("//") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0 == "." || $0 == ".." }) else { return false }
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent

        if name.hasSuffix(".skydock-backup"), name.count > ".skydock-backup".count { return true }
        if parent == crashReportsDirectory(home: home) { return isCrashReportName(name) }
        return standardLocations(home: home, bundleIdentifier: bundleIdentifier).contains { $0.path == path }
    }

    // MARK: Coding-agent hooks

    /// A coding agent's config file that SkyDock may have added hooks to.
    public struct AgentConfig: Equatable {
        public let agent: AgentKind
        public let path: String

        public init(agent: AgentKind, path: String) {
            self.agent = agent
            self.path = path
        }

        /// The copy `skydock install-hooks` keeps of the file as it was before SkyDock first changed it.
        public var backupPath: String { path + ".skydock-backup" }
    }

    /// The files `skydock install-hooks` edits, as `environment` places them. An empty
    /// variable counts as unset, as in the agents themselves.
    public static func defaultAgentConfigs(home: String, environment: [String: String]) -> [AgentConfig] {
        func dir(_ variable: String, _ fallback: String) -> String {
            if let value = environment[variable], !value.isEmpty { return value }
            return home + "/" + fallback
        }
        var configs = [
            AgentConfig(agent: .claude, path: dir("CLAUDE_CONFIG_DIR", ".claude") + "/settings.json"),
            // Codex before 0.124 had only `notify`, in config.toml.
            AgentConfig(agent: .codex, path: dir("CODEX_HOME", ".codex") + "/config.toml"),
            AgentConfig(agent: .gemini, path: home + "/.gemini/settings.json"),
        ]
        for target in HookTarget.all {
            let config = AgentConfig(agent: target.agent, path: target.path(home: home, environment: environment))
            if !configs.contains(config) { configs.append(config) }
        }
        return configs
    }

    /// Every config file SkyDock may have added hooks to: the ones `environment` places, plus
    /// any `install-hooks` recorded from a shell whose environment pointed elsewhere.
    public static func agentConfigs(home: String, environment: [String: String],
                                    fileManager: FileManager = .default) -> [AgentConfig] {
        var configs = defaultAgentConfigs(home: home, environment: environment)
        for recorded in AgentConfigRegistry.load(home: home, fileManager: fileManager) where !configs.contains(recorded) {
            configs.append(recorded)
        }
        return configs
    }

    /// The config text without SkyDock's hooks, or nil when it has none (or can't be read as JSON).
    /// "" means the file held only SkyDock's hooks and can go. `path` tells Codex's two files
    /// apart; without it, Codex means config.toml.
    public static func removingHooks(from text: String, agent: AgentKind, path: String? = nil) -> String? {
        if agent == .codex, path.map({ $0.hasSuffix(".toml") }) ?? true {
            let updated = HookInstaller.uninstallCodex(config: text)
            return updated == text ? nil : updated
        }
        guard let target = HookTarget.target(for: agent),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let document = try? JSONParser.parse(text) else { return nil }
        let updated = target.removing(from: document)
        guard updated != document else { return nil }
        return target.isEmptyAfterRemoval(updated) ? "" : JSONFormatter.string(from: updated) + "\n"
    }

    // MARK: Shell setup lines

    /// Files where people paste the `skydock shell-init` line.
    public static func shellConfigPaths(home: String) -> [String] {
        [".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".config/fish/config.fish"]
            .map { home + "/" + $0 }
    }

    /// SkyDock lines found in one shell file.
    public struct ShellSetup: Equatable {
        public let path: String
        /// Lines that load SkyDock's shell integration; uninstalling removes them.
        public let lines: [String]
        /// Other lines that mention `skydock shell-init`, left alone because they do more than
        /// load it (for example `[ -x … ] && eval …`). Shown so the person can tidy them up.
        public let otherMentions: [String]

        public init(path: String, lines: [String], otherMentions: [String]) {
            self.path = path
            self.lines = lines
            self.otherMentions = otherMentions
        }
    }

    /// Splits a shell file into the text without SkyDock's setup lines, the lines removed and
    /// the lines that mention it but were kept.
    public static func removingShellSetup(from text: String) -> (text: String, removed: [String], kept: [String]) {
        var output: [Substring] = []
        var removed: [String] = []
        var kept: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let lower = line.lowercased()
            guard lower.contains("skydock"), lower.contains("shell-init") else { output.append(line); continue }
            if isShellSetupLine(String(line)) {
                removed.append(String(line).trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                kept.append(String(line).trimmingCharacters(in: .whitespacesAndNewlines))
                output.append(line)
            }
        }
        return (output.joined(separator: "\n"), removed, kept)
    }

    /// True for the forms SkyDock's settings suggest (optionally followed by a comment):
    /// `eval "$(skydock shell-init zsh)"`, `source <(skydock shell-init bash)` and
    /// `skydock shell-init fish | source`, plus comment lines that mention it.
    static func isShellSetupLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") { return true }
        var code = trimmed
        if let comment = code.range(of: " #") { code = String(code[..<comment.lowerBound]) }
        code = code.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        if code.hasSuffix(";") { code.removeLast(); code = code.trimmingCharacters(in: .whitespaces) }

        /// `skydock shell-init zsh`, with the tool named by a bare or quoted path, and nothing else.
        func loadsSkyDock(_ inner: Substring) -> Bool {
            guard let words = shellWords(inner), words.count == 2 || words.count == 3 else { return false }
            let tool = words[0].lowercased()
            guard tool == "skydock" || tool.hasSuffix("/skydock"), words[1] == "shell-init" else { return false }
            return words.count == 2 || ShellIntegration.Shell(rawValue: words[2]) != nil
        }
        for (open, close) in [("eval \"$(", ")\""), ("source <(", ")"), (". <(", ")")]
        where code.hasPrefix(open) && code.hasSuffix(close) && code.count > open.count + close.count {
            return loadsSkyDock(code.dropFirst(open.count).dropLast(close.count))
        }
        if code.hasSuffix(" | source") {
            return loadsSkyDock(code.dropLast(" | source".count))
        }
        return false
    }

    /// Splits a simple command into words, honoring single and double quotes. Returns nil when
    /// it holds anything that makes it more than one plain command (`;`, `&`, `|`, `$`, `` ` ``,
    /// redirections) or an unterminated quote.
    static func shellWords(_ text: Substring) -> [String]? {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
                continue
            }
            switch character {
            case "'", "\"":
                quote = character
                inWord = true
            case " ", "\t":
                if inWord { words.append(current); current = ""; inWord = false }
            case ";", "&", "|", "$", "`", "<", ">", "(", ")":
                return nil
            default:
                current.append(character)
                inWord = true
            }
        }
        guard quote == nil else { return nil }
        if inWord { words.append(current) }
        return words
    }

    // MARK: Command-line links

    public static func commandLineLinkCandidates(home: String) -> [String] {
        ["/usr/local/bin/skydock", "/opt/homebrew/bin/skydock", home + "/.local/bin/skydock"]
    }

    /// A symlink that points at the `skydock` tool inside a SkyDock app bundle.
    public static func isSkyDockLink(_ path: String, fileManager: FileManager = .default) -> Bool {
        guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: path) else { return false }
        return destination.hasSuffix("Contents/Helpers/skydock")
    }

    // MARK: Inventory

    /// Everything SkyDock has left on this Mac.
    public struct Inventory: Equatable {
        public var data: [DataLocation]
        public var agentHooks: [AgentConfig]
        public var shellSetup: [ShellSetup]
        public var commandLineLinks: [String]

        public init(data: [DataLocation] = [], agentHooks: [AgentConfig] = [], shellSetup: [ShellSetup] = [],
                    commandLineLinks: [String] = []) {
            self.data = data
            self.agentHooks = agentHooks
            self.shellSetup = shellSetup
            self.commandLineLinks = commandLineLinks
        }

        public var dataBytes: Int64 { data.reduce(0) { $0 + $1.bytes } }

        /// Paths the cleanup script deletes after the app quits.
        public var pathsToDelete: [String] { data.map(\.path) }
    }

    public static func scan(home: String, environment: [String: String], bundleIdentifier: String,
                            linkCandidates: [String]? = nil, fileManager: FileManager = .default) -> Inventory {
        let configs = agentConfigs(home: home, environment: environment, fileManager: fileManager)
        var inventory = Inventory()
        inventory.data = dataLocations(home: home, bundleIdentifier: bundleIdentifier, agentConfigs: configs, fileManager: fileManager)
        inventory.agentHooks = configs.filter { config in
            guard let text = try? String(contentsOfFile: config.path, encoding: .utf8) else { return false }
            return removingHooks(from: text, agent: config.agent, path: config.path) != nil
        }
        inventory.shellSetup = shellConfigPaths(home: home).compactMap { path in
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            let result = removingShellSetup(from: text)
            guard !result.removed.isEmpty || !result.kept.isEmpty else { return nil }
            return ShellSetup(path: path, lines: result.removed, otherMentions: result.kept)
        }
        inventory.commandLineLinks = (linkCandidates ?? commandLineLinkCandidates(home: home))
            .filter { isSkyDockLink($0, fileManager: fileManager) }
        return inventory
    }

    // MARK: Editing files in place

    /// Removes SkyDock's hooks from each agent config. Returns the files that could not be changed.
    @discardableResult
    public static func removeAgentHooks(_ configs: [AgentConfig]) -> [(path: String, error: Error)] {
        var failures: [(path: String, error: Error)] = []
        for config in configs {
            do {
                let text = try String(contentsOfFile: config.path, encoding: .utf8)
                guard let updated = removingHooks(from: text, agent: config.agent, path: config.path) else { continue }
                if updated.isEmpty {
                    try FileManager.default.removeItem(atPath: config.path)
                } else {
                    try replaceContents(ofFileAt: config.path, with: updated)
                }
            } catch {
                failures.append((config.path, error))
            }
        }
        return failures
    }

    /// Removes SkyDock's setup lines from each shell file. Returns the files that could not be changed.
    @discardableResult
    public static func removeShellSetup(_ setups: [ShellSetup]) -> [(path: String, error: Error)] {
        var failures: [(path: String, error: Error)] = []
        for setup in setups where !setup.lines.isEmpty {
            do {
                let text = try String(contentsOfFile: setup.path, encoding: .utf8)
                let result = removingShellSetup(from: text)
                guard !result.removed.isEmpty else { continue }
                try replaceContents(ofFileAt: setup.path, with: result.text)
            } catch {
                failures.append((setup.path, error))
            }
        }
        return failures
    }

    /// Rewrites a text file in place. Follows symlinks, so a dotfile manager's link survives,
    /// and keeps the file's permissions.
    public static func replaceContents(ofFileAt path: String, with text: String) throws {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let fileManager = FileManager.default
        let permissions = (try? fileManager.attributesOfItem(atPath: url.path))?[.posixPermissions]
        try Data(text.utf8).write(to: url, options: .atomic)
        if let permissions { try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
    }

    // MARK: Cleanup after the app quits

    public enum CleanupError: Error, Equatable, CustomStringConvertible {
        case unsafePath(String)

        public var description: String {
            switch self {
            case let .unsafePath(path): return "Refusing to delete \(path): it isn't one of SkyDock's locations"
            }
        }
    }

    /// The system tools the cleanup runs, by absolute path, so nothing earlier in a `PATH` can
    /// stand in for them. Tests point them at stand-ins.
    public struct CleanupTools: Equatable {
        public var defaults: String
        public var open: String

        public init(defaults: String, open: String) {
            self.defaults = defaults
            self.open = open
        }

        public static let system = CleanupTools(defaults: "/usr/bin/defaults", open: "/usr/bin/open")
    }

    /// The only environment the cleanup gets: a fixed system `PATH` and who it runs for. The
    /// app's own environment (anything a shell or launchd passed in) is not inherited.
    public static func cleanupEnvironment(home: String, user: String?) -> [String: String] {
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home]
        if let user, !user.isEmpty {
            environment["USER"] = user
            environment["LOGNAME"] = user
        }
        return environment
    }

    /// Arguments: <pid> <preferences domain> <app to reopen, or ""> <home> <defaults> <open> <paths…>.
    /// Waits up to 30 s for the app to quit (then stops it), deletes the preferences domain
    /// through `defaults` so the preferences daemon forgets its cached copy, deletes the paths,
    /// and does both once more a second later in case anything was flushed late.
    ///
    /// `PATH` is replaced, not extended, and every tool is named by its full path (`kill` is
    /// built into the shell). Just before each deletion the script checks again that no folder
    /// between the home folder and the path has become a symbolic link since the app checked.
    public static let cleanupScript = """
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH
    pid=$1 domain=$2 reopen=$3 home=$4 defaults_tool=$5 open_tool=$6
    shift 6
    inside_home() {
      dir=${1%/*}
      while [ "$dir" != "$home" ]; do
        case "$dir" in "$home"/*) ;; *) return 1 ;; esac
        if [ -L "$dir" ]; then return 1; fi
        dir=${dir%/*}
      done
      return 0
    }
    waited=0
    while kill -0 "$pid" 2>/dev/null; do
      if [ "$waited" -ge 300 ]; then kill -9 "$pid" 2>/dev/null; /bin/sleep 1; break; fi
      /bin/sleep 0.1
      waited=$((waited + 1))
    done
    for pass in 1 2; do
      "$defaults_tool" delete "$domain" >/dev/null 2>&1
      for path in "$@"; do
        if inside_home "$path"; then /bin/rm -rf -- "$path"; fi
      done
      if [ "$pass" = 1 ]; then /bin/sleep 1; fi
    done
    if [ -n "$reopen" ] && [ -d "$reopen" ]; then "$open_tool" "$reopen"; fi
    exit 0
    """

    /// The command that runs `cleanupScript`. Every path must pass `isSafeToDelete` and must not
    /// pass through a symbolic link.
    public static func cleanupCommand(waitingFor pid: Int32, bundleIdentifier: String, home: String,
                                      reopening appPath: String?, deleting paths: [String],
                                      tools: CleanupTools = .system) throws -> [String] {
        for path in paths where !isSafeToDelete(path, home: home, bundleIdentifier: bundleIdentifier)
            || passesThroughSymlink(path, home: home) {
            throw CleanupError.unsafePath(path)
        }
        return ["/bin/sh", "-c", cleanupScript, "skydock-cleanup", String(pid), bundleIdentifier, appPath ?? "", home,
                tools.defaults, tools.open] + paths
    }

    // MARK: Presentation

    /// `/Users/me/.zshrc` → `~/.zshrc`.
    public static func abbreviatingHome(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
