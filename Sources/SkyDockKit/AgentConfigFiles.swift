import Foundation

/// Writing coding agents' config files (`~/.claude/settings.json`, `~/.codex/hooks.json`,
/// `~/.cursor/hooks.json` and the others in `HookTarget.all`), which belong to the person and
/// to the agent, not to SkyDock.
public enum AgentConfigFile {
    public enum WriteError: Error, Equatable, CustomStringConvertible {
        /// The file changed between reading it and writing it back (the agent itself, an editor
        /// or a sync tool wrote it), so writing would undo that change.
        case changedWhileEditing(String)
        /// The first-time backup couldn't be made, so the original is left untouched.
        case backupFailed(path: String, reason: String)

        public var description: String {
            switch self {
            case let .changedWhileEditing(path):
                return "\(path) changed while SkyDock was editing it; nothing was written. Run the command again."
            case let .backupFailed(path, reason):
                return "Couldn't back up \(path) before changing it (\(reason)); nothing was written."
            }
        }
    }

    /// Replaces the file's text with `text`, but only if it still reads `original` (the text the
    /// change was made from; "" for a file that doesn't exist yet).
    ///
    /// * Writes through symlinks, so a dotfile manager's link survives the atomic replace, and
    ///   keeps the file's permissions.
    /// * Before SkyDock first changes a file, it copies it to `<file>.skydock-backup`. If that
    ///   copy fails, nothing is written: a change that can't be undone by hand isn't made.
    public static func write(_ text: String, to path: String, replacing original: String,
                             fileManager: FileManager = .default) throws {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let current = fileManager.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : nil
        guard (current ?? "") == original else { throw WriteError.changedWhileEditing(path) }

        let backup = path + ".skydock-backup"
        if current != nil, !fileManager.fileExists(atPath: backup) {
            do {
                try fileManager.copyItem(atPath: url.path, toPath: backup)
            } catch {
                throw WriteError.backupFailed(path: path, reason: error.localizedDescription)
            }
        }
        let permissions = (try? fileManager.attributesOfItem(atPath: url.path))?[.posixPermissions]
        try Data(text.utf8).write(to: url, options: .atomic)
        if let permissions { try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
    }
}

/// The agent config files `skydock install-hooks` has written to, kept in SkyDock's data
/// folder. The CLI runs in a shell, where `CLAUDE_CONFIG_DIR` or `CODEX_HOME` may point
/// somewhere else; the app runs from launchd without those variables, so without this record
/// uninstalling would miss hooks installed in a custom folder.
public enum AgentConfigRegistry {
    struct Entry: Codable, Equatable {
        var agent: String
        var path: String
    }

    public static func path(home: String) -> String {
        IPC.supportDirectory(home: home) + "/agent-configs.json"
    }

    /// The recorded configs. Entries that aren't one of the files `install-hooks` edits are
    /// ignored, so the record can't point the uninstaller at an arbitrary file.
    public static func load(home: String, fileManager: FileManager = .default) -> [Uninstaller.AgentConfig] {
        guard let data = fileManager.contents(atPath: path(home: home)), data.count <= 64 * 1024,
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries.compactMap { entry in
            guard let agent = AgentKind(rawValue: entry.agent), isConfigPath(entry.path, for: agent) else { return nil }
            return Uninstaller.AgentConfig(agent: agent, path: entry.path)
        }
    }

    /// Adds `config` to the record (once).
    public static func record(_ config: Uninstaller.AgentConfig, home: String, fileManager: FileManager = .default) throws {
        var configs = load(home: home, fileManager: fileManager)
        guard isConfigPath(config.path, for: config.agent), !configs.contains(config) else { return }
        configs.append(config)
        let folder = IPC.supportDirectory(home: home)
        if !fileManager.fileExists(atPath: folder) {
            try fileManager.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        }
        let data = try JSONEncoder().encode(configs.map { Entry(agent: $0.agent.rawValue, path: $0.path) })
        let url = URL(fileURLWithPath: path(home: home))
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func isConfigPath(_ path: String, for agent: AgentKind) -> Bool {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0 == ".." }) else { return false }
        if agent == .codex, path.hasSuffix("/config.toml") { return true }
        guard let target = HookTarget.target(for: agent) else { return false }
        return path.hasSuffix("/" + target.fileName)
    }
}
