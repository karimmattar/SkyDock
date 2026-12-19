import Foundation
import Testing
@testable import SkyDockKit

/// The hook files of every agent SkyDock can follow: adding, finding and removing SkyDock's
/// hook without touching anything else, and reading what each agent sends.
@Suite struct HookTargetTests {
    let cli = "/Applications/SkyDock.app/Contents/MacOS/skydock"

    @Test func everyTargetInstallsOnceAndRemovesCleanly() throws {
        for target in HookTarget.all {
            let once = target.installing(into: .object([]), cliPath: cli)
            #expect(target.isInstalled(in: once), "\(target.agent)")
            #expect(target.installedExecutable(in: once) == cli, "\(target.agent)")
            #expect(target.installing(into: once, cliPath: cli) == once, "installing twice changes nothing: \(target.agent)")
            let removed = target.removing(from: once)
            #expect(!target.isInstalled(in: removed), "\(target.agent)")
            if target.ownsFile {
                #expect(target.isEmptyAfterRemoval(removed), "\(target.agent)")
            } else if target.agent == .gemini {
                // Gemini's older `tools.enableHooks` switch stays on, as it always has.
                #expect(removed["hooks"] == nil)
            } else {
                #expect(removed == .object([]), "removing leaves the file as it was: \(target.agent)")
            }
            #expect(target.installedExecutable(in: removed) == nil, "\(target.agent)")
        }
    }

    @Test func movingTheAppRepointsTheHook() {
        for target in HookTarget.all {
            let old = target.installing(into: .null, cliPath: "/Old Place/skydock")
            let moved = target.installing(into: old, cliPath: cli)
            #expect(target.installedExecutable(in: moved) == cli, "\(target.agent)")
            #expect(!JSONFormatter.string(from: moved).contains("Old Place"), "\(target.agent)")
        }
    }

    @Test func pathsFollowEachAgentsFolder() {
        let home = "/Users/me"
        func path(_ target: HookTarget, _ env: [String: String] = [:]) -> String { target.path(home: home, environment: env) }
        #expect(path(.antigravity) == "/Users/me/.gemini/config/hooks.json")
        #expect(path(.cursor) == "/Users/me/.cursor/hooks.json")
        #expect(path(.copilot) == "/Users/me/.copilot/hooks/skydock.json")
        #expect(path(.copilot, ["COPILOT_HOME": "/cfg/copilot"]) == "/cfg/copilot/hooks/skydock.json")
        #expect(path(.windsurf) == "/Users/me/.codeium/windsurf/hooks.json")
        #expect(path(.qwen) == "/Users/me/.qwen/settings.json")
        #expect(path(.droid) == "/Users/me/.factory/settings.json")
        #expect(path(.codex, ["CODEX_HOME": ""]) == "/Users/me/.codex/hooks.json")
        #expect(HookTarget.antigravity.presencePath(home: home, environment: [:]) == "/Users/me/.gemini/antigravity")
        #expect(HookTarget.copilot.presencePath(home: home, environment: [:]) == "/Users/me/.copilot")
    }

    // MARK: Shapes

    @Test func antigravityGetsABlockOfItsOwn() throws {
        let theirs = try JSONParser.parse(#"{"my-linter-hook":{"PostToolUse":[{"matcher":"run_command","hooks":[{"command":"./lint.sh","timeout":10}]}]}}"#)
        let installed = HookTarget.antigravity.installing(into: theirs, cliPath: cli)
        #expect(installed["my-linter-hook"] == theirs["my-linter-hook"])
        let block = try #require(installed["skydock"])
        // Tool events hold matcher groups; the others hold handlers directly.
        #expect(block["PreToolUse"]?.arrayValue?.first?["matcher"]?.stringValue == "*")
        #expect(block["PreToolUse"]?.arrayValue?.first?["hooks"]?.arrayValue?.first?["timeout"] == .number("5"))
        #expect(block["Stop"]?.arrayValue?.first?["command"]?.stringValue == "\(HookInstaller.shellQuote(cli)) agent-hook antigravity")
        #expect(HookTarget.antigravity.removing(from: installed) == theirs)

        // Switched off in the file (`"enabled": false`) counts as off.
        let disabled = installed.setting("skydock", to: block.setting("enabled", to: .bool(false)))
        #expect(!HookTarget.antigravity.isInstalled(in: disabled))
    }

    @Test func cursorKeepsTheirHooksAndVersion() throws {
        let theirs = try JSONParser.parse(#"{"version":1,"hooks":{"afterFileEdit":[{"command":"./hooks/format.sh"}],"stop":[{"command":"say done"}]}}"#)
        let installed = HookTarget.cursor.installing(into: theirs, cliPath: cli)
        #expect(installed["version"] == .number("1"))
        #expect(installed["hooks"]?["stop"]?.arrayValue?.count == 2)
        #expect(installed["hooks"]?["stop"]?.arrayValue?.first?["command"]?.stringValue == "say done")
        #expect(installed["hooks"]?["sessionStart"]?.arrayValue?.first?["timeout"] == .number("5"))
        #expect(HookTarget.cursor.removing(from: installed) == theirs)
    }

    @Test func copilotWritesItsOwnFileAndNamesEachEvent() throws {
        let installed = HookTarget.copilot.installing(into: .null, cliPath: cli)
        let text = JSONFormatter.string(from: installed)
        #expect(text.hasPrefix("{\n  \"version\": 1"))
        let stop = try #require(installed["hooks"]?["agentStop"]?.arrayValue?.first)
        #expect(stop["type"]?.stringValue == "command")
        #expect(stop["bash"]?.stringValue == "\(HookInstaller.shellQuote(cli)) agent-hook copilot --event agentStop")
        #expect(stop["timeoutSec"] == .number("5"))
        #expect(HookInstaller.executable(ofHookCommand: stop["bash"]?.stringValue ?? "") == cli)
    }

    @Test func windsurfHooksStayQuiet() throws {
        let installed = HookTarget.windsurf.installing(into: .null, cliPath: cli)
        #expect(installed["version"] == nil)
        let hook = try #require(installed["hooks"]?["post_cascade_response"]?.arrayValue?.first)
        #expect(hook["show_output"] == .bool(false))
        #expect(hook["timeout"] == nil)
    }

    @Test func codexHooksHaveNoMatcherAndAShortTimeout() throws {
        let installed = HookTarget.codex.installing(into: .null, cliPath: cli)
        let group = try #require(installed["hooks"]?["PreToolUse"]?.arrayValue?.first)
        #expect(group["matcher"] == nil)
        #expect(group["hooks"]?.arrayValue?.first?["timeout"] == .number("3"))
        #expect(installed["hooks"]?["PermissionRequest"] != nil)
    }

    @Test func codexVersions() {
        #expect(HookInstaller.codexVersionSupportsHooks("codex-cli 0.130.0\n") == true)
        #expect(HookInstaller.codexVersionSupportsHooks("codex-cli 0.124.0") == true)
        #expect(HookInstaller.codexVersionSupportsHooks("codex-cli 0.98.2") == false)
        #expect(HookInstaller.codexVersionSupportsHooks("codex 1.0.0") == true)
        #expect(HookInstaller.codexVersionSupportsHooks("v0.123.4") == false)
        #expect(HookInstaller.codexVersionSupportsHooks("unknown") == nil)
    }

    // MARK: Uninstalling SkyDock

    @Test func uninstallerRemovesEveryTarget() throws {
        let copilot = JSONFormatter.string(from: HookTarget.copilot.installing(into: .null, cliPath: cli))
        #expect(Uninstaller.removingHooks(from: copilot, agent: .copilot, path: "/Users/me/.copilot/hooks/skydock.json") == "",
                "Copilot's file held only SkyDock's hooks, so it goes")

        let cursor = JSONFormatter.string(from: HookTarget.cursor.installing(into: try JSONParser.parse(#"{"hooks":{"stop":[{"command":"say hi"}]}}"#), cliPath: cli))
        let cleaned = try #require(Uninstaller.removingHooks(from: cursor, agent: .cursor, path: "/Users/me/.cursor/hooks.json"))
        #expect(!cleaned.contains("skydock") && cleaned.contains("say hi"))

        let codexHooks = JSONFormatter.string(from: HookTarget.codex.installing(into: .null, cliPath: cli))
        #expect(Uninstaller.removingHooks(from: codexHooks, agent: .codex, path: "/Users/me/.codex/hooks.json") == "{}\n")
        #expect(Uninstaller.removingHooks(from: codexHooks, agent: .codex) == nil, "without a path, Codex means config.toml")
    }

    @Test func uninstallerDeletesCopilotsFile() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("skydock-hooks-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: home) }
        let path = HookTarget.copilot.path(home: home, environment: [:])
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try JSONFormatter.string(from: HookTarget.copilot.installing(into: .null, cliPath: cli)).write(toFile: path, atomically: true, encoding: .utf8)
        let neighbor = (path as NSString).deletingLastPathComponent + "/theirs.json"
        try "{}".write(toFile: neighbor, atomically: true, encoding: .utf8)

        let failures = Uninstaller.removeAgentHooks([.init(agent: .copilot, path: path)])
        #expect(failures.isEmpty)
        #expect(!fm.fileExists(atPath: path))
        #expect(fm.fileExists(atPath: neighbor))
    }

    @Test func registryAcceptsOnlyEachAgentsFile() {
        #expect(AgentConfigRegistry.isConfigPath("/Users/me/.cursor/hooks.json", for: .cursor))
        #expect(!AgentConfigRegistry.isConfigPath("/Users/me/.cursor/settings.json", for: .cursor))
        #expect(AgentConfigRegistry.isConfigPath("/cfg/copilot/hooks/skydock.json", for: .copilot))
        #expect(!AgentConfigRegistry.isConfigPath("/cfg/copilot/hooks/other.json", for: .copilot))
        #expect(AgentConfigRegistry.isConfigPath("/Users/me/.codex/config.toml", for: .codex))
        #expect(AgentConfigRegistry.isConfigPath("/Users/me/.codex/hooks.json", for: .codex))
        #expect(!AgentConfigRegistry.isConfigPath("/Users/me/.aider/settings.json", for: .aider))
    }
}

/// What each new agent sends, as its docs describe it.
@Suite struct NewAgentPayloadTests {
    @Test func antigravity() {
        let tool = #"{"conversationId":"c1","cwd":"/Users/k/shop","hookEventName":"PreToolUse","toolCall":{"id":"t","name":"run_command","args":{"CommandLine":"npm test"}},"stepIdx":3}"#
        let e1 = AgentHookParser.parse(agent: .antigravity, payload: tool)
        #expect(e1?.state == .working && e1?.sessionID == "c1" && e1?.projectName == "shop")
        #expect(e1?.message == "$ npm test" && e1?.tool == "run_command")

        let thinking = #"{"conversationId":"c1","workspacePaths":["/Users/k/shop"],"hookEventName":"PreInvocation","invocationNum":2}"#
        let e2 = AgentHookParser.parse(agent: .antigravity, payload: thinking)
        #expect(e2?.state == .working && e2?.cwd == "/Users/k/shop")

        let stop = #"{"conversationId":"c1","hookEventName":"Stop","terminationReason":"done","error":"","fullyIdle":true}"#
        #expect(AgentHookParser.parse(agent: .antigravity, payload: stop)?.state == .done)
        let failed = #"{"conversationId":"c1","hookEventName":"Stop","terminationReason":"error","error":"quota exceeded"}"#
        let e3 = AgentHookParser.parse(agent: .antigravity, payload: failed)
        #expect(e3?.state == .error && e3?.message == "quota exceeded")
    }

    @Test func cursor() {
        let tool = #"{"conversation_id":"k9","hook_event_name":"preToolUse","workspace_roots":["/w/app"],"tool_name":"Shell","tool_input":{"command":"ls"}}"#
        let e1 = AgentHookParser.parse(agent: .cursor, payload: tool)
        #expect(e1?.state == .working && e1?.message == "$ ls" && e1?.cwd == "/w/app")
        let stop = #"{"conversation_id":"k9","hook_event_name":"stop","status":"completed"}"#
        #expect(AgentHookParser.parse(agent: .cursor, payload: stop)?.state == .done)
        let failed = #"{"conversation_id":"k9","hook_event_name":"stop","status":"error"}"#
        #expect(AgentHookParser.parse(agent: .cursor, payload: failed)?.state == .error)
    }

    @Test func copilotGetsTheEventFromItsCommand() {
        let tool = #"{"sessionId":"s1","timestamp":1,"cwd":"/w/api","toolName":"bash","toolArgs":"{\"command\":\"go test ./...\"}"}"#
        let e1 = AgentHookParser.parse(agent: .copilot, payload: tool, eventName: "preToolUse")
        #expect(e1?.state == .working && e1?.message == "$ go test ./..." && e1?.sessionID == "s1")
        let permission = #"{"sessionId":"s1","toolName":"bash"}"#
        let e2 = AgentHookParser.parse(agent: .copilot, payload: permission, eventName: "permissionRequest")
        #expect(e2?.state == .waiting && e2?.message == "Allow bash?")
        #expect(AgentHookParser.parse(agent: .copilot, payload: #"{"sessionId":"s1"}"#, eventName: "agentStop")?.state == .done)
        let error = #"{"sessionId":"s1","error":{"message":"rate limited","name":"Error"}}"#
        let e3 = AgentHookParser.parse(agent: .copilot, payload: error, eventName: "errorOccurred")
        #expect(e3?.state == .error && e3?.message == "rate limited")
        #expect(AgentHookParser.parse(agent: .copilot, payload: "", eventName: "sessionEnd")?.state == .ended)
        #expect(AgentHookParser.parse(agent: .copilot, payload: "") == nil, "no payload and no event: nothing to send")
    }

    @Test func windsurf() {
        let command = #"{"agent_action_name":"pre_run_command","trajectory_id":"tr1","execution_id":"x","tool_info":{"command_line":"make build","cwd":"/w/site"}}"#
        let e1 = AgentHookParser.parse(agent: .windsurf, payload: command)
        #expect(e1?.state == .working && e1?.message == "$ make build" && e1?.sessionID == "tr1" && e1?.cwd == "/w/site")
        let write = #"{"agent_action_name":"pre_write_code","trajectory_id":"tr1","tool_info":{"file_path":"/w/site/index.html"}}"#
        #expect(AgentHookParser.parse(agent: .windsurf, payload: write)?.message == "Editing index.html")
        let prompt = #"{"agent_action_name":"pre_user_prompt","trajectory_id":"tr1","tool_info":{"user_prompt":"hi"}}"#
        #expect(AgentHookParser.parse(agent: .windsurf, payload: prompt)?.state == .working)
        let done = #"{"agent_action_name":"post_cascade_response","trajectory_id":"tr1","tool_info":{"response":"ok"}}"#
        #expect(AgentHookParser.parse(agent: .windsurf, payload: done)?.state == .done)
    }

    @Test func codexHooks() {
        let permission = #"{"session_id":"019a","cwd":"/w","hook_event_name":"PermissionRequest","turn_id":"t","tool_name":"shell","tool_input":{"command":"rm -rf build"}}"#
        let e1 = AgentHookParser.parse(agent: .codex, payload: permission)
        #expect(e1?.state == .waiting && e1?.message == "Allow shell?")
        let stop = #"{"session_id":"019a","hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"Tests pass now.\nDone."}"#
        let e2 = AgentHookParser.parse(agent: .codex, payload: stop)
        #expect(e2?.state == .done && e2?.message == "Tests pass now. Done.")
    }

    @Test func droidAndQwenSpeakClaudesEvents() {
        let droid = #"{"session_id":"d1","cwd":"/w","hook_event_name":"PreToolUse","tool_name":"Execute","tool_input":{"command":"pytest"}}"#
        #expect(AgentHookParser.parse(agent: .droid, payload: droid)?.message == "$ pytest")
        let qwen = #"{"session_id":"q1","cwd":"/w","hook_event_name":"Notification","message":"Qwen Code needs your permission"}"#
        #expect(AgentHookParser.parse(agent: .qwen, payload: qwen)?.state == .waiting)
    }

    @Test func looseNames() {
        #expect(AgentKind(loose: "windsurf") == .windsurf)
        #expect(AgentKind(loose: "Qwen Code") == .qwen)
        #expect(AgentKind(loose: "factory-droid") == .droid)
        #expect(AgentKind(loose: "github-copilot") == .copilot)
    }
}

/// The plugin that follows Claude's Cowork tasks.
@Suite struct CoworkPluginTests {
    @Test func pluginFilesAreWhatClaudeLoads() throws {
        let files = CoworkPlugin.files(cliPath: "/Applications/SkyDock.app/Contents/Helpers/skydock", version: "3.0.0")
        #expect(files.map(\.path) == [".claude-plugin/plugin.json", "hooks/hooks.json", "README.md"])
        let manifest = try JSONParser.parse(files[0].contents)
        #expect(manifest["name"]?.stringValue == "skydock-notch")
        #expect(manifest["version"]?.stringValue == "3.0.0")
        #expect(files[2].contents.split(whereSeparator: \.isWhitespace).count >= 40, "Claude wants a README of 40 words or more")

        let hooks = try JSONParser.parse(files[1].contents)["hooks"]
        for event in CoworkPlugin.events {
            let handler = try #require(hooks?[event]?.arrayValue?.first?["hooks"]?.arrayValue?.first, "\(event)")
            #expect(handler["type"]?.stringValue == "command")
            #expect(handler["timeout"] == .number("5"))
        }
        // Nothing that could hold up a tool call when SkyDock isn't there.
        #expect(hooks?["PreToolUse"] == nil && hooks?["PermissionRequest"] == nil)
    }

    @Test func hookFallsBackAndNeverFails() {
        let command = CoworkPlugin.hookCommand(cliPath: "/Users/me/Apps/Sky Dock.app/Contents/Helpers/skydock")
        #expect(command.hasPrefix("p='/Users/me/Apps/Sky Dock.app/Contents/Helpers/skydock'; "))
        #expect(command.contains(CoworkPlugin.standardCLIPath))
        #expect(command.contains("command -v skydock") && command.contains("|| exit 0"))
        #expect(command.hasSuffix("exec \"$p\" agent-hook claude"))
    }

    @Test func coworkToolsReadLikeClaudeCodes() {
        let bash = #"{"session_id":"cw","hook_event_name":"PostToolUse","tool_name":"mcp__workspace__bash","tool_input":{"command":"python3 report.py"}}"#
        #expect(AgentHookParser.parse(agent: .claude, payload: bash)?.message == "$ python3 report.py")
        let other = #"{"session_id":"cw","hook_event_name":"PostToolUse","tool_name":"mcp__slack__send"}"#
        #expect(AgentHookParser.parse(agent: .claude, payload: other)?.message == "Using slack")
        let bare = #"{"session_id":"cw","hook_event_name":"PostToolUse"}"#
        #expect(AgentHookParser.parse(agent: .claude, payload: bare)?.message == "Working…")
    }
}
