import Foundation

/// Where SkyDock puts its hook for each agent, and in which of the three shapes agents use.
/// Every target runs `skydock agent-hook <agent>`, and `HookInstaller` edits the file without
/// touching anything else in it.
public struct HookTarget: Sendable {
    public enum Format: Equatable, Sendable {
        /// `{"hooks": {"Event": [{"matcher": …, "hooks": [{"type", "command", "timeout"}]}]}}`:
        /// Claude Code, Gemini CLI, Qwen Code, Droid and Codex's `hooks.json`.
        case matcherGroups
        /// Antigravity: hooks are named blocks at the top level, so SkyDock owns one block.
        case namedBlock
        /// `{"version": 1, "hooks": {"event": [{"command": …}]}}`: Cursor, Copilot CLI, Windsurf.
        case flatList(FlatStyle)
    }

    /// How a flat list writes one hook.
    public struct FlatStyle: Equatable, Sendable {
        /// Writes `"version": 1` at the top, as Cursor and Copilot CLI expect.
        public var version: Bool
        /// The key that holds the shell command.
        public var commandKey: String
        /// The key that holds the timeout in seconds, if the agent has one.
        public var timeoutKey: String?
        /// Fields written before the command, such as Copilot's `"type": "command"`.
        public var leading: [String: String]
        /// Fields written after the command, such as Windsurf's `"show_output": false`.
        public var trailing: [String: Bool]
        /// The payload may not say which event it is, so the command passes `--event <name>`.
        public var passesEventName: Bool
    }

    public let agent: AgentKind
    public let format: Format
    public let events: [(event: String, matcher: String?)]
    /// Environment variable that moves the agent's folder, as the agent itself reads it.
    public let directoryVariable: String?
    /// The agent's folder, relative to the home folder.
    public let directory: String
    public let fileName: String
    /// The file holds only SkyDock's hooks: it's written whole and deleted on removal.
    public let ownsFile: Bool
    /// A folder, relative to home, that exists once the agent has run; nil means `directory`.
    public var presenceDirectory: String? = nil

    public func directoryPath(home: String, environment: [String: String]) -> String {
        if let variable = directoryVariable, let value = environment[variable], !value.isEmpty { return value }
        return home + "/" + directory
    }

    public func path(home: String, environment: [String: String]) -> String {
        directoryPath(home: home, environment: environment) + "/" + fileName
    }

    /// The folder SkyDock looks for to tell whether the agent is installed: one the agent
    /// makes the first time it runs.
    public func presencePath(home: String, environment: [String: String]) -> String {
        presenceDirectory.map { home + "/" + $0 } ?? directoryPath(home: home, environment: environment)
    }
}

extension HookTarget {
    public static let claude = HookTarget(agent: .claude, format: .matcherGroups, events: HookInstaller.claudeEvents,
                                          directoryVariable: "CLAUDE_CONFIG_DIR", directory: ".claude",
                                          fileName: "settings.json", ownsFile: false)
    public static let gemini = HookTarget(agent: .gemini, format: .matcherGroups, events: HookInstaller.geminiEvents,
                                          directoryVariable: nil, directory: ".gemini",
                                          fileName: "settings.json", ownsFile: false)
    /// Codex 0.124 and later. Older versions only have `notify` (see `HookInstaller.installCodex`).
    public static let codex = HookTarget(agent: .codex, format: .matcherGroups, events: HookInstaller.codexEvents,
                                         directoryVariable: "CODEX_HOME", directory: ".codex",
                                         fileName: "hooks.json", ownsFile: false)
    public static let qwen = HookTarget(agent: .qwen, format: .matcherGroups, events: HookInstaller.claudeStyleEvents,
                                        directoryVariable: nil, directory: ".qwen",
                                        fileName: "settings.json", ownsFile: false)
    public static let droid = HookTarget(agent: .droid, format: .matcherGroups, events: HookInstaller.claudeStyleEvents,
                                         directoryVariable: nil, directory: ".factory",
                                         fileName: "settings.json", ownsFile: false)
    /// One file for the Antigravity app, its IDE and the `agy` CLI.
    public static let antigravity = HookTarget(agent: .antigravity, format: .namedBlock,
                                               events: HookInstaller.antigravityEvents,
                                               directoryVariable: nil, directory: ".gemini/config",
                                               fileName: "hooks.json", ownsFile: false,
                                               presenceDirectory: ".gemini/antigravity")
    /// The Cursor editor's agent and `cursor-agent`.
    public static let cursor = HookTarget(
        agent: .cursor,
        format: .flatList(FlatStyle(version: true, commandKey: "command", timeoutKey: "timeout",
                                    leading: [:], trailing: [:], passesEventName: false)),
        events: ["sessionStart", "beforeSubmitPrompt", "preToolUse", "stop", "sessionEnd"].map { ($0, nil) },
        directoryVariable: nil, directory: ".cursor", fileName: "hooks.json", ownsFile: false)
    /// Copilot CLI reads every file in `~/.copilot/hooks`, so SkyDock's hooks get a file of their own.
    public static let copilot = HookTarget(
        agent: .copilot,
        format: .flatList(FlatStyle(version: true, commandKey: "bash", timeoutKey: "timeoutSec",
                                    leading: ["type": "command"], trailing: [:], passesEventName: true)),
        events: ["sessionStart", "userPromptSubmitted", "preToolUse", "permissionRequest", "notification",
                 "agentStop", "errorOccurred", "sessionEnd"].map { ($0, nil) },
        directoryVariable: "COPILOT_HOME", directory: ".copilot", fileName: "hooks/skydock.json", ownsFile: true)
    /// Windsurf's Cascade (now Devin Desktop, which still reads this file).
    public static let windsurf = HookTarget(
        agent: .windsurf,
        format: .flatList(FlatStyle(version: false, commandKey: "command", timeoutKey: nil,
                                    leading: [:], trailing: ["show_output": false], passesEventName: false)),
        events: ["pre_user_prompt", "pre_read_code", "pre_write_code", "pre_run_command", "pre_mcp_tool_use",
                 "post_cascade_response"].map { ($0, nil) },
        directoryVariable: nil, directory: ".codeium/windsurf", fileName: "hooks.json", ownsFile: false)

    /// Every agent SkyDock can add its hook to, in `AgentKind.hookable` order.
    public static let all: [HookTarget] = [.claude, .codex, .gemini, .copilot, .qwen, .droid, .antigravity, .cursor, .windsurf]

    public static func target(for agent: AgentKind) -> HookTarget? {
        all.first { $0.agent == agent }
    }
}

// MARK: - Editing a target's document

extension HookTarget {
    /// The document with SkyDock's hook added (or brought up to date).
    public func installing(into document: JSONValue, cliPath: String) -> JSONValue {
        let command = HookInstaller.hookCommand(cliPath: cliPath, agent: agent)
        switch format {
        case .matcherGroups:
            return HookInstaller.install(into: document, command: command, events: events, agent: agent)
        case .namedBlock:
            return HookInstaller.installNamedBlock(into: document, command: command, events: events)
        case let .flatList(style):
            return HookInstaller.installFlat(into: document, command: command, events: events.map(\.event), style: style)
        }
    }

    /// The document without SkyDock's hook.
    public func removing(from document: JSONValue) -> JSONValue {
        switch format {
        case .matcherGroups: return HookInstaller.uninstall(from: document, events: events)
        case .namedBlock: return HookInstaller.uninstallNamedBlock(from: document)
        case let .flatList(style): return HookInstaller.uninstallFlat(from: document, style: style)
        }
    }

    public func isInstalled(in document: JSONValue) -> Bool {
        switch format {
        case .matcherGroups: return HookInstaller.isInstalled(in: document, events: events, agent: agent)
        case .namedBlock: return HookInstaller.isNamedBlockInstalled(document, events: events)
        case let .flatList(style): return HookInstaller.isFlatInstalled(document, events: events.map(\.event), style: style)
        }
    }

    /// The `skydock` the hook calls, so the app can repoint hooks after it moves.
    public func installedExecutable(in document: JSONValue) -> String? {
        switch format {
        case .matcherGroups:
            return HookInstaller.installedHookExecutable(in: document, events: events)
        case .namedBlock:
            return HookInstaller.commands(inNamedBlock: document).lazy.compactMap(HookInstaller.executable(ofHookCommand:)).first
        case let .flatList(style):
            return HookInstaller.commands(inFlat: document, style: style).lazy.compactMap(HookInstaller.executable(ofHookCommand:)).first
        }
    }

    /// True when a document holds nothing but what SkyDock wrote, so removing the hook can
    /// delete the file. Only for files SkyDock owns.
    public func isEmptyAfterRemoval(_ document: JSONValue) -> Bool {
        guard ownsFile else { return false }
        switch document {
        case .null: return true
        case let .object(pairs):
            return pairs.allSatisfy { pair in
                pair.key == "version" || (pair.key == "hooks" && (pair.value.objectValue?.isEmpty ?? true))
            }
        default: return false
        }
    }
}

// MARK: - Antigravity and flat lists

extension HookInstaller {
    /// The name of SkyDock's block in Antigravity's `hooks.json`.
    public static let namedBlockKey = "skydock"

    /// Events whose entries hold matcher groups in Antigravity; the rest hold handlers directly.
    static let antigravityToolEvents: Set<String> = ["PreToolUse", "PostToolUse"]

    static func handler(command: String, timeout: String) -> JSONValue {
        .object([
            (key: "type", value: .string("command")),
            (key: "command", value: .string(command)),
            (key: "timeout", value: .number(timeout)),
        ])
    }

    public static func installNamedBlock(into document: JSONValue, command: String,
                                         events: [(event: String, matcher: String?)]) -> JSONValue {
        var root = document
        if case .null = root { root = .object([]) }
        guard case .object = root else { return document }
        var block: [(key: String, value: JSONValue)] = []
        for (event, matcher) in events {
            let handler = handler(command: command, timeout: "5")
            if antigravityToolEvents.contains(event) {
                block.append((key: event, value: .array([.object([
                    (key: "matcher", value: .string(matcher ?? "*")),
                    (key: "hooks", value: .array([handler])),
                ])])))
            } else {
                block.append((key: event, value: .array([handler])))
            }
        }
        return root.setting(namedBlockKey, to: .object(block))
    }

    public static func uninstallNamedBlock(from document: JSONValue) -> JSONValue {
        guard document[namedBlockKey] != nil else { return document }
        return document.removing(namedBlockKey)
    }

    public static func isNamedBlockInstalled(_ document: JSONValue, events: [(event: String, matcher: String?)]) -> Bool {
        guard let block = document[namedBlockKey], block["enabled"] != .bool(false) else { return false }
        let commands = commands(inNamedBlock: document)
        return events.allSatisfy { block[$0.event] != nil } && !commands.isEmpty && commands.allSatisfy(isSkyDockCommand)
    }

    static func commands(inNamedBlock document: JSONValue) -> [String] {
        guard let block = document[namedBlockKey]?.objectValue else { return [] }
        var commands: [String] = []
        for (_, entries) in block {
            for entry in entries.arrayValue ?? [] {
                if let command = entry["command"]?.stringValue { commands.append(command) }
                for inner in entry["hooks"]?.arrayValue ?? [] {
                    if let command = inner["command"]?.stringValue { commands.append(command) }
                }
            }
        }
        return commands
    }

    static func isSkyDockCommand(_ command: String) -> Bool {
        command.contains(" \(marker) ") && command.lowercased().contains("skydock")
    }

    public static func installFlat(into document: JSONValue, command: String, events: [String],
                                   style: HookTarget.FlatStyle) -> JSONValue {
        var root = document
        if case .null = root { root = .object([]) }
        guard case .object = root else { return document }
        root = uninstallFlat(from: root, style: style, keepEmpty: true)
        if style.version, root["version"] == nil {
            root = .object([(key: "version", value: .number("1"))] + (root.objectValue ?? []))
        }
        var hooks = root["hooks"] ?? .object([])
        if hooks.objectValue == nil { hooks = .object([]) }
        for event in events {
            var entry: [(key: String, value: JSONValue)] = style.leading.sorted { $0.key < $1.key }
                .map { (key: $0.key, value: .string($0.value)) }
            let full = style.passesEventName ? "\(command) --event \(event)" : command
            entry.append((key: style.commandKey, value: .string(full)))
            if let timeoutKey = style.timeoutKey { entry.append((key: timeoutKey, value: .number("5"))) }
            entry += style.trailing.sorted { $0.key < $1.key }.map { (key: $0.key, value: .bool($0.value)) }
            let list = (hooks[event]?.arrayValue ?? []) + [.object(entry)]
            hooks = hooks.setting(event, to: .array(list))
        }
        return root.setting("hooks", to: hooks)
    }

    public static func uninstallFlat(from document: JSONValue, style: HookTarget.FlatStyle) -> JSONValue {
        uninstallFlat(from: document, style: style, keepEmpty: false)
    }

    static func uninstallFlat(from document: JSONValue, style: HookTarget.FlatStyle, keepEmpty: Bool) -> JSONValue {
        guard let hooks = document["hooks"], let pairs = hooks.objectValue else { return document }
        var newHooks = hooks
        for (event, value) in pairs {
            guard let list = value.arrayValue else { continue }
            let kept = list.filter { entry in
                !((entry[style.commandKey]?.stringValue).map(isSkyDockCommand) ?? false)
            }
            guard kept.count != list.count else { continue }
            newHooks = kept.isEmpty ? newHooks.removing(event) : newHooks.setting(event, to: .array(kept))
        }
        if !keepEmpty, newHooks.objectValue?.isEmpty == true {
            // Nothing left but the `version` SkyDock wrote: back to an empty document.
            let rest = document.removing("hooks")
            if case let .object(pairs) = rest, pairs.count == 1, pairs[0].key == "version" { return .object([]) }
            return rest
        }
        return document.setting("hooks", to: newHooks)
    }

    public static func isFlatInstalled(_ document: JSONValue, events: [String], style: HookTarget.FlatStyle) -> Bool {
        guard let hooks = document["hooks"] else { return false }
        return events.allSatisfy { event in
            hooks[event]?.arrayValue?.contains { ($0[style.commandKey]?.stringValue).map(isSkyDockCommand) ?? false } ?? false
        }
    }

    static func commands(inFlat document: JSONValue, style: HookTarget.FlatStyle) -> [String] {
        guard let hooks = document["hooks"]?.objectValue else { return [] }
        return hooks.flatMap { $0.value.arrayValue ?? [] }
            .compactMap { $0[style.commandKey]?.stringValue }
            .filter(isSkyDockCommand)
    }
}
