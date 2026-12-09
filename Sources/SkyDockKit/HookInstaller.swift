import Foundation

/// Adds/removes SkyDock hooks in coding-agent config files without disturbing
/// anything else in them (key order, unrelated hooks, formatting of values).
public enum HookInstaller {
    /// Marker used to recognize hooks we installed.
    public static let marker = "agent-hook"

    // MARK: Claude Code / Gemini CLI (JSON settings with matcher groups)

    public static let claudeEvents: [(event: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("UserPromptSubmit", nil),
        ("PreToolUse", "*"),
        ("Notification", nil),
        ("Stop", nil),
        ("SessionEnd", nil),
    ]

    public static let geminiEvents: [(event: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("BeforeAgent", nil),
        ("BeforeTool", "*"),
        ("Notification", nil),
        ("AfterAgent", nil),
        ("SessionEnd", nil),
    ]

    /// Quotes a path for use inside a shell command string.
    public static func shellQuote(_ s: String) -> String {
        if s.allSatisfy({ $0.isLetter || $0.isNumber || "/._-+:@".contains($0) }) && !s.isEmpty { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func hookCommand(cliPath: String, agent: AgentKind) -> String {
        "\(shellQuote(cliPath)) \(marker) \(agent.rawValue)"
    }

    /// Returns true when the settings already contain a SkyDock hook for every event.
    public static func isInstalled(in settings: JSONValue, events: [(event: String, matcher: String?)]) -> Bool {
        guard let hooks = settings["hooks"] else { return false }
        return events.allSatisfy { containsSkyDockHook(hooks[$0.event]) }
    }

    static func containsSkyDockHook(_ groups: JSONValue?) -> Bool {
        guard let groups = groups?.arrayValue else { return false }
        return groups.contains { group in
            group["hooks"]?.arrayValue?.contains { isSkyDockHook($0) } ?? false
        }
    }

    static func isSkyDockHook(_ hook: JSONValue) -> Bool {
        guard let command = hook["command"]?.stringValue else { return false }
        return command.contains(" \(marker) ") && command.lowercased().contains("skydock")
    }

    /// Installs (idempotently) SkyDock hooks into a Claude/Gemini style settings document.
    /// Existing SkyDock hooks are replaced so the CLI path stays current.
    public static func install(into settings: JSONValue, command: String,
                               events: [(event: String, matcher: String?)]) -> JSONValue {
        var root = settings
        if case .null = root { root = .object([]) }
        guard case .object = root else { return settings }
        let cleaned = uninstall(from: root, events: events)
        var hooks = cleaned["hooks"] ?? .object([])
        if hooks.objectValue == nil { hooks = .object([]) }

        for (event, matcher) in events {
            var groups = hooks[event]?.arrayValue ?? []
            var group: [(key: String, value: JSONValue)] = []
            if let matcher { group.append((key: "matcher", value: .string(matcher))) }
            group.append((key: "hooks", value: .array([
                .object([
                    (key: "type", value: .string("command")),
                    (key: "command", value: .string(command)),
                    (key: "timeout", value: .number("5")),
                ]),
            ])))
            groups.append(.object(group))
            hooks = hooks.setting(event, to: .array(groups))
        }
        return cleaned.setting("hooks", to: hooks)
    }

    /// Removes every SkyDock hook (and any matcher group left empty) from the document.
    public static func uninstall(from settings: JSONValue, events: [(event: String, matcher: String?)]) -> JSONValue {
        guard let hooks = settings["hooks"], hooks.objectValue != nil else { return settings }
        var newHooks = hooks
        let eventNames = Set(events.map(\.event))
        for (event, value) in hooks.objectValue ?? [] where eventNames.contains(event) {
            guard let groups = value.arrayValue else { continue }
            var kept: [JSONValue] = []
            for group in groups {
                guard let inner = group["hooks"]?.arrayValue else { kept.append(group); continue }
                let remaining = inner.filter { !isSkyDockHook($0) }
                if remaining.count == inner.count {
                    kept.append(group)
                } else if !remaining.isEmpty {
                    kept.append(group.setting("hooks", to: .array(remaining)))
                }
            }
            newHooks = kept.isEmpty ? newHooks.removing(event) : newHooks.setting(event, to: .array(kept))
        }
        if case let .object(pairs) = newHooks, pairs.isEmpty {
            return settings.removing("hooks")
        }
        return settings.setting("hooks", to: newHooks)
    }

    // MARK: Repairing hooks after the app moves

    /// The `skydock` executable that SkyDock's hooks in `settings` call, or nil when it has none.
    /// The app compares it with the file system on launch: hooks that point at a copy that no
    /// longer exists (the app was moved or renamed) are reinstalled.
    public static func installedHookExecutable(in settings: JSONValue,
                                               events: [(event: String, matcher: String?)]) -> String? {
        guard let hooks = settings["hooks"] else { return nil }
        for (event, _) in events {
            for group in hooks[event]?.arrayValue ?? [] {
                for hook in group["hooks"]?.arrayValue ?? [] where isSkyDockHook(hook) {
                    if let command = hook["command"]?.stringValue, let path = executable(ofHookCommand: command) {
                        return path
                    }
                }
            }
        }
        return nil
    }

    /// The executable of a command built by `hookCommand`: the (possibly quoted) first word.
    static func executable(ofHookCommand command: String) -> String? {
        guard let range = command.range(of: " \(marker) ") else { return nil }
        let word = String(command[..<range.lowerBound])
        if word.count >= 2, word.hasPrefix("'"), word.hasSuffix("'") {
            return String(word.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
        }
        return word.isEmpty ? nil : word
    }

    /// The executable in SkyDock's Codex `notify` line, or nil when there is none.
    public static func installedCodexExecutable(config: String) -> String? {
        for line in config.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard isNotifyKey(t), t.contains(marker), t.lowercased().contains("skydock"),
                  let open = t.firstIndex(of: "\"") else { continue }
            // First TOML basic string: read up to the next unescaped quote.
            var value = ""
            var escaped = false
            for character in t[t.index(after: open)...] {
                if escaped { value.append(character); escaped = false; continue }
                if character == "\\" { escaped = true; continue }
                if character == "\"" { return value.isEmpty ? nil : value }
                value.append(character)
            }
        }
        return nil
    }

    // MARK: Codex (~/.codex/config.toml `notify = [...]`)

    public enum CodexResult: Equatable {
        case updated(String)
        /// A different `notify` program is configured; we do not overwrite user choices.
        case conflict(existing: String)
    }

    public static func codexNotifyLine(cliPath: String) -> String {
        "notify = [\(tomlString(cliPath)), \"\(marker)\", \"codex\"]"
    }

    static func tomlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Inserts/updates the top-level `notify` key. TOML requires top-level keys to come
    /// before the first `[table]`, so the line goes above the first table header.
    public static func installCodex(config: String, cliPath: String) -> CodexResult {
        var lines = config.components(separatedBy: "\n")
        let newLine = codexNotifyLine(cliPath: cliPath)
        var firstTable: Int?
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { firstTable = firstTable ?? i; break }
            if isNotifyKey(line) {
                if line.lowercased().contains("skydock") || line.contains(marker) {
                    lines[i] = newLine
                    return .updated(lines.joined(separator: "\n"))
                }
                return .conflict(existing: line)
            }
        }
        if let firstTable {
            lines.insert(contentsOf: [newLine, ""], at: firstTable)
        } else {
            if let last = lines.last, last.isEmpty, lines.count > 1 {
                lines.insert(newLine, at: lines.count - 1)
            } else if lines == [""] {
                lines = [newLine, ""]
            } else {
                lines.append(newLine)
            }
        }
        return .updated(lines.joined(separator: "\n"))
    }

    public static func uninstallCodex(config: String) -> String {
        config.components(separatedBy: "\n")
            .filter { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return !(isNotifyKey(t) && t.contains(marker) && t.lowercased().contains("skydock"))
            }
            .joined(separator: "\n")
    }

    public static func isCodexInstalled(config: String) -> Bool {
        config.components(separatedBy: "\n").contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return isNotifyKey(t) && t.contains(marker) && t.lowercased().contains("skydock")
        }
    }

    static func isNotifyKey(_ trimmedLine: String) -> Bool {
        guard trimmedLine.hasPrefix("notify") else { return false }
        let rest = trimmedLine.dropFirst("notify".count).trimmingCharacters(in: .whitespaces)
        return rest.hasPrefix("=")
    }
}
