import Foundation

/// Adds and removes SkyDock's hooks in coding agents' settings files without disturbing
/// anything else in them (key order, unrelated hooks, formatting of values). The person turns
/// them on and off in Settings → AI → Agents → Terminal (or with `skydock install-hooks`); SkyDock never
/// adds them on its own. When the app moves, hooks that are already on are pointed at the new
/// `skydock` so agents never call a missing program.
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

    /// Codex's `hooks.json` (0.124 and later). Codex reads matchers as patterns, so none is
    /// written: a group without one runs for every tool.
    public static let codexEvents: [(event: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("UserPromptSubmit", nil),
        ("PreToolUse", nil),
        ("PermissionRequest", nil),
        ("Stop", nil),
        ("SessionEnd", nil),
    ]

    /// Qwen Code and Droid take Claude Code's events; a group without a matcher runs for every tool.
    public static let claudeStyleEvents: [(event: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("UserPromptSubmit", nil),
        ("PreToolUse", nil),
        ("Notification", nil),
        ("Stop", nil),
        ("SessionEnd", nil),
    ]

    /// Antigravity (app, IDE and `agy`). It has no event for waiting on the person.
    public static let antigravityEvents: [(event: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("PreInvocation", nil),
        ("PreToolUse", "*"),
        ("Stop", nil),
    ]

    /// Quotes a path for use inside a shell command string.
    public static func shellQuote(_ s: String) -> String { Format.shellQuoted(s) }

    public static func hookCommand(cliPath: String, agent: AgentKind) -> String {
        "\(shellQuote(cliPath)) \(marker) \(agent.rawValue)"
    }

    /// The events SkyDock listens to in an agent's JSON settings.
    public static func events(for agent: AgentKind) -> [(event: String, matcher: String?)] {
        HookTarget.target(for: agent)?.events ?? claudeEvents
    }

    /// How long the agent waits for a hook. The CLI exits within 2 seconds, so this is a backstop.
    /// Gemini CLI reads hook timeouts in milliseconds, the others in seconds; Codex caps its
    /// session-end hooks at 3 seconds.
    static func timeout(for agent: AgentKind) -> String {
        switch agent {
        case .gemini: return "5000"
        case .codex: return "3"
        default: return "5"
        }
    }

    /// Returns true when the settings already contain a working SkyDock hook for every event.
    public static func isInstalled(in settings: JSONValue, events: [(event: String, matcher: String?)],
                                   agent: AgentKind) -> Bool {
        guard let hooks = settings["hooks"] else { return false }
        guard events.allSatisfy({ containsSkyDockHook(hooks[$0.event]) }) else { return false }
        return !needsRepair(settings, agent: agent)
    }

    /// True when SkyDock's hooks are present but the agent won't run them as written.
    /// SkyDock 1.0 gave Gemini CLI a 5 ms timeout and didn't turn its hooks on.
    public static func needsRepair(_ settings: JSONValue, agent: AgentKind) -> Bool {
        guard agent == .gemini, let hooks = settings["hooks"] else { return false }
        if hooks["enabled"] != .bool(true) || settings["tools"]?["enableHooks"] == .bool(false) { return true }
        for (event, _) in geminiEvents {
            for group in hooks[event]?.arrayValue ?? [] {
                for hook in group["hooks"]?.arrayValue ?? [] where isSkyDockHook(hook) {
                    if let ms = hook["timeout"]?.doubleValue, ms < 1_000 { return true }
                }
            }
        }
        return false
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
    /// Existing SkyDock hooks are replaced so the CLI path stays current. For Gemini CLI, which
    /// runs no hooks until they're switched on, this also sets `hooks.enabled` (and
    /// `tools.enableHooks`, which older versions need).
    public static func install(into settings: JSONValue, command: String,
                               events: [(event: String, matcher: String?)],
                               agent: AgentKind) -> JSONValue {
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
                    (key: "timeout", value: .number(timeout(for: agent))),
                ]),
            ])))
            groups.append(.object(group))
            hooks = hooks.setting(event, to: .array(groups))
        }
        var result = cleaned
        if agent == .gemini {
            hooks = hooks.setting("enabled", to: .bool(true))
            var tools = result["tools"] ?? .object([])
            if tools.objectValue == nil { tools = .object([]) }
            if tools["enableHooks"] != .bool(true) {
                result = result.setting("tools", to: tools.setting("enableHooks", to: .bool(true)))
            }
        }
        return result.setting("hooks", to: hooks)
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
        // Gemini's on switch was only there for SkyDock's hooks once no other hooks remain.
        if case let .object(pairs) = newHooks, pairs.count == 1, pairs[0].key == "enabled" {
            newHooks = .object([])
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
        guard let notify = codexNotify(in: config.components(separatedBy: "\n")),
              let items = notify.items, isSkyDockNotify(items) else { return nil }
        return items[0].isEmpty ? nil : items[0]
    }

    // MARK: Codex (~/.codex/config.toml `notify = [...]`)
    //
    // Codex runs one `notify` program and appends the event JSON as its last argument. When
    // another program already has that slot, SkyDock goes in front of it and passes every event
    // on: `notify = [skydock, "agent-hook", "codex", "--then", <their program and arguments>]`.
    // Removing SkyDock puts their line back as it was.

    public enum CodexResult: Equatable {
        case updated(String)
        /// `notify` is set to something SkyDock can't read (not an array of strings); left alone.
        case conflict(existing: String)
    }

    /// Separates SkyDock's own arguments from the program it passes Codex's events on to.
    public static let chainFlag = "--then"

    public static func codexNotifyLine(cliPath: String, chained: [String] = []) -> String {
        var items = [cliPath, marker, "codex"]
        if !chained.isEmpty { items += [chainFlag] + chained }
        return notifyLine(items)
    }

    static func notifyLine(_ items: [String]) -> String {
        "notify = [" + items.map(tomlString).joined(separator: ", ") + "]"
    }

    static func tomlString(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// The program SkyDock passes events on to, from SkyDock's own `notify` items.
    public static func chainedProgram(_ items: [String]) -> [String] {
        guard isSkyDockNotify(items), let flag = items.firstIndex(of: chainFlag) else { return [] }
        return Array(items[(flag + 1)...])
    }

    static func isSkyDockNotify(_ items: [String]) -> Bool {
        items.count >= 3 && items[1] == marker && items[0].lowercased().contains("skydock")
    }

    /// The top-level `notify` key: the lines it spans and its strings, or nil items when its
    /// value isn't a plain array of strings. Keys after the first `[table]` belong to that table.
    static func codexNotify(in lines: [String]) -> (lines: Range<Int>, items: [String]?)? {
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { return nil }
            guard isNotifyKey(line) else { continue }
            if let parsed = parseStringArray(lines: lines, from: index) {
                return (index..<(parsed.lastLine + 1), parsed.items)
            }
            return (index..<(index + 1), nil)
        }
        return nil
    }

    /// Reads `notify = [ "…", '…', … ]` starting on line `start`; the array may span lines and
    /// hold comments. Returns nil for anything else (multi-line strings, numbers, a bad escape).
    static func parseStringArray(lines: [String], from start: Int) -> (items: [String], lastLine: Int)? {
        var chars = Array(lines[start...].joined(separator: "\n"))
        chars.append("\n")
        var i = 0
        func skipSpace(newlines: Bool) {
            while i < chars.count {
                let c = chars[i]
                if c == " " || c == "\t" || c == "\r" || (newlines && c == "\n") { i += 1 }
                else if newlines, c == "#" { while i < chars.count, chars[i] != "\n" { i += 1 } }
                else { break }
            }
        }
        // `notify` `=` `[`
        while i < chars.count, chars[i] != "=" { i += 1 }
        i += 1
        skipSpace(newlines: false)
        guard i < chars.count, chars[i] == "[" else { return nil }
        i += 1
        var items: [String] = []
        while true {
            skipSpace(newlines: true)
            guard i < chars.count else { return nil }
            if chars[i] == "]" { i += 1; break }
            if chars[i] == "\"" {
                if i + 2 < chars.count, chars[i + 1] == "\"", chars[i + 2] == "\"" { return nil }
                i += 1
                var value = ""
                while true {
                    guard i < chars.count, chars[i] != "\n" else { return nil }
                    let c = chars[i]; i += 1
                    if c == "\"" { break }
                    if c != "\\" { value.append(c); continue }
                    guard i < chars.count else { return nil }
                    let e = chars[i]; i += 1
                    switch e {
                    case "\\": value.append("\\")
                    case "\"": value.append("\"")
                    case "n": value.append("\n")
                    case "t": value.append("\t")
                    case "r": value.append("\r")
                    case "b": value.append("\u{08}")
                    case "f": value.append("\u{0C}")
                    case "u", "U":
                        let width = e == "u" ? 4 : 8
                        guard i + width <= chars.count,
                              let code = UInt32(String(chars[i..<(i + width)]), radix: 16),
                              let scalar = Unicode.Scalar(code) else { return nil }
                        value.unicodeScalars.append(scalar)
                        i += width
                    default: return nil
                    }
                }
                items.append(value)
            } else if chars[i] == "'" {
                if i + 2 < chars.count, chars[i + 1] == "'", chars[i + 2] == "'" { return nil }
                i += 1
                var value = ""
                while true {
                    guard i < chars.count, chars[i] != "\n" else { return nil }
                    let c = chars[i]; i += 1
                    if c == "'" { break }
                    value.append(c)
                }
                items.append(value)
            } else {
                return nil
            }
            skipSpace(newlines: true)
            guard i < chars.count else { return nil }
            if chars[i] == "," { i += 1 } else if chars[i] != "]" { return nil }
        }
        // Only a comment may follow on the closing line.
        skipSpace(newlines: false)
        guard i < chars.count, chars[i] == "\n" || chars[i] == "#" else { return nil }
        let lastLine = start + chars[..<i].filter { $0 == "\n" }.count
        return (items, lastLine)
    }

    /// Inserts/updates the top-level `notify` key. TOML requires top-level keys to come
    /// before the first `[table]`, so a new line goes above the first table header.
    public static func installCodex(config: String, cliPath: String) -> CodexResult {
        var lines = config.components(separatedBy: "\n")
        if let notify = codexNotify(in: lines) {
            guard let items = notify.items else {
                return .conflict(existing: lines[notify.lines.lowerBound].trimmingCharacters(in: .whitespaces))
            }
            let chained = isSkyDockNotify(items) ? chainedProgram(items) : items
            let newLine = codexNotifyLine(cliPath: cliPath, chained: chained)
            if notify.lines.count == 1, lines[notify.lines.lowerBound] == newLine { return .updated(config) }
            lines.replaceSubrange(notify.lines, with: [newLine])
            return .updated(lines.joined(separator: "\n"))
        }
        let newLine = codexNotifyLine(cliPath: cliPath)
        if let firstTable = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") }) {
            lines.insert(contentsOf: [newLine, ""], at: firstTable)
        } else if let last = lines.last, last.isEmpty, lines.count > 1 {
            lines.insert(newLine, at: lines.count - 1)
        } else if lines == [""] {
            lines = [newLine, ""]
        } else {
            lines.append(newLine)
        }
        return .updated(lines.joined(separator: "\n"))
    }

    /// Removes SkyDock's `notify`, putting back the program it was passing events on to.
    public static func uninstallCodex(config: String) -> String {
        var lines = config.components(separatedBy: "\n")
        guard let notify = codexNotify(in: lines), let items = notify.items, isSkyDockNotify(items) else {
            return config
        }
        let chained = chainedProgram(items)
        lines.replaceSubrange(notify.lines, with: chained.isEmpty ? [] : [notifyLine(chained)])
        return lines.joined(separator: "\n")
    }

    public static func isCodexInstalled(config: String) -> Bool {
        guard let items = codexNotify(in: config.components(separatedBy: "\n"))?.items else { return false }
        return isSkyDockNotify(items)
    }

    static func isNotifyKey(_ trimmedLine: String) -> Bool {
        guard trimmedLine.hasPrefix("notify") else { return false }
        let rest = trimmedLine.dropFirst("notify".count).trimmingCharacters(in: .whitespaces)
        return rest.hasPrefix("=")
    }
}

extension HookInstaller {
    /// Whether `codex --version` output (`codex-cli 0.130.0`) names a Codex with hooks, which
    /// came in 0.124. Nil when there's no version in it.
    public static func codexVersionSupportsHooks(_ output: String) -> Bool? {
        for word in output.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
            let parts = word.trimmingCharacters(in: CharacterSet(charactersIn: "v")).split(separator: ".")
            guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { continue }
            return major > 0 || minor >= 124
        }
        return nil
    }

    /// True when SkyDock's Codex hook passes events on to another notify program.
    public static func codexKeepsOtherProgram(config: String) -> Bool {
        guard let items = codexNotify(in: config.components(separatedBy: "\n"))?.items else { return false }
        return !chainedProgram(items).isEmpty
    }
}
