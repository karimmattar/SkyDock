import Foundation

/// The hooks SkyDock 1.0 and 2.0 put in coding agents' settings (`skydock agent-hook <agent>`),
/// which reported terminal sessions to the notch. SkyDock no longer installs them: the Agent Hub
/// runs agents itself. This finds and removes them, at launch and when uninstalling, without
/// disturbing anything else in those files (key order, other hooks, formatting of values).
public enum LegacyAgentHooks {
    /// The command word that marks SkyDock's hooks.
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

    /// The events SkyDock's hooks were added to in an agent's JSON settings.
    public static func events(for agent: AgentKind) -> [(event: String, matcher: String?)] {
        agent == .gemini ? geminiEvents : claudeEvents
    }

    /// True when the settings still have one of SkyDock's hooks.
    public static func isInstalled(in settings: JSONValue, events: [(event: String, matcher: String?)]) -> Bool {
        guard let hooks = settings["hooks"] else { return false }
        return events.contains { containsSkyDockHook(hooks[$0.event]) }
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

    // MARK: Codex (~/.codex/config.toml `notify = [...]`)
    //
    // Codex runs one `notify` program and appends the event JSON as its last argument. When
    // another program already had that slot, SkyDock went in front of it and passed every event
    // on: `notify = [skydock, "agent-hook", "codex", "--then", <their program and arguments>]`.
    // Removing SkyDock puts their line back as it was.

    /// Separates SkyDock's own arguments from the program it passes Codex's events on to.
    public static let chainFlag = "--then"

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
