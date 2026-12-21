import Foundation
import Testing
@testable import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Suite struct AgentHookTests {
    @Test func claudeCodeEvents() {
        let prompt = #"{"session_id":"abc","cwd":"/Users/k/src/skydock","hook_event_name":"UserPromptSubmit","prompt":"fix it"}"#
        let e1 = AgentHookParser.parse(agent: .claude, payload: prompt)
        #expect(e1?.state == .working)
        #expect(e1?.sessionID == "abc")
        #expect(e1?.projectName == "skydock")

        let tool = #"{"session_id":"abc","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"swift test --parallel"}}"#
        let e2 = AgentHookParser.parse(agent: .claude, payload: tool)
        #expect(e2?.message == "$ swift test --parallel")
        #expect(e2?.tool == "Bash")

        let edit = #"{"session_id":"abc","hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":"/a/b/Notch.swift"}}"#
        #expect(AgentHookParser.parse(agent: .claude, payload: edit)?.message == "Editing Notch.swift")

        let mcp = #"{"session_id":"abc","hook_event_name":"PreToolUse","tool_name":"mcp__github__create_pr"}"#
        #expect(AgentHookParser.parse(agent: .claude, payload: mcp)?.message == "Using github")

        let note = #"{"session_id":"abc","hook_event_name":"Notification","message":"Claude needs your permission to use Bash","notification_type":"permission_prompt"}"#
        let e3 = AgentHookParser.parse(agent: .claude, payload: note)
        #expect(e3?.state == .waiting)
        #expect(e3?.message == "Claude needs your permission to use Bash")
        #expect(e3?.state.needsAttention ?? false)

        let idle = #"{"session_id":"abc","hook_event_name":"Notification","message":"Claude is waiting for your input"}"#
        #expect(AgentHookParser.parse(agent: .claude, payload: idle)?.message == "Waiting for your input")

        #expect(AgentHookParser.parse(agent: .claude, payload: #"{"session_id":"abc","hook_event_name":"Stop"}"#)?.state == .done)
        #expect(AgentHookParser.parse(agent: .claude, payload: #"{"session_id":"abc","hook_event_name":"SubagentStop"}"#)?.state == .working)
        #expect(AgentHookParser.parse(agent: .claude, payload: #"{"session_id":"abc","hook_event_name":"SessionEnd"}"#)?.state == .ended)
    }

    @Test func codexNotify() {
        let payload = #"{"type":"agent-turn-complete","thread-id":"t1","turn-id":"u1","cwd":"/w/api","input-messages":["hi"],"last-assistant-message":"All tests pass.\nAnything else?"}"#
        let e = AgentHookParser.parse(agent: .codex, payload: payload)
        #expect(e?.state == .done)
        #expect(e?.sessionID == "t1")
        #expect(e?.message == "All tests pass. Anything else?")
        #expect(e?.projectName == "api")
    }

    @Test func geminiAndCursor() {
        #expect(AgentHookParser.parse(agent: .gemini, payload: #"{"session_id":"g","hook_event_name":"BeforeAgent"}"#)?.state == .working)
        #expect(AgentHookParser.parse(agent: .gemini, payload: #"{"session_id":"g","hook_event_name":"AfterAgent"}"#)?.state == .done)
        let cursor = #"{"conversation_id":"c1","hook_event_name":"stop","workspace_roots":["/w/web"]}"#
        let e = AgentHookParser.parse(agent: .cursor, payload: cursor)
        #expect(e?.state == .done)
        #expect(e?.sessionID == "c1")
        #expect(e?.cwd == "/w/web")
    }

    @Test func garbageIsIgnored() {
        #expect(AgentHookParser.parse(agent: .claude, payload: "") == nil)
        #expect(AgentHookParser.parse(agent: .claude, payload: "not json") == nil)
        #expect(AgentHookParser.parse(agent: .claude, payload: #"{"hook_event_name":"SomethingNew"}"#) == nil)
    }

    @Test func iPCParamsRoundTrip() {
        let e = AgentEvent(agent: .claude, state: .waiting, sessionID: "s", cwd: "/x", message: "m", tool: "Bash")
        #expect(AgentEvent(ipcParams: e.ipcParams) == e)
        #expect(AgentEvent(ipcParams: ["agent": "claude", "state": "bogus"]) == nil)
    }

    @Test func agentKindLooseParsing() {
        #expect(AgentKind(loose: "Claude Code") == .claude)
        #expect(AgentKind(loose: "cursor-agent") == .cursor)
        #expect(AgentKind(loose: "my-bot") == .generic)
        #expect(AgentKind(loose: "Antigravity") == .antigravity && AgentKind(loose: "agy") == .antigravity)
        #expect(AgentKind.hookable == HookTarget.all.map(\.agent))
        #expect(Array(AgentKind.hookable.prefix(3)) == [.claude, .codex, .gemini])
    }
}

@Suite struct HookInstallerTests {
    let cli = "/Applications/SkyDock.app/Contents/Resources/bin/skydock"

    @Test func shellQuote() {
        #expect(HookInstaller.shellQuote("/usr/local/bin/skydock") == "/usr/local/bin/skydock")
        #expect(HookInstaller.shellQuote("/A B/it's") == #"'/A B/it'\''s'"#)
    }

    @Test func installIsIdempotentAndPreservesOtherSettings() throws {
        let original = try JSONParser.parse("""
        {"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"env":{"A":"1"}}
        """)
        let command = HookInstaller.hookCommand(cliPath: cli, agent: .claude)
        #expect(command == "/Applications/SkyDock.app/Contents/Resources/bin/skydock agent-hook claude")
        #expect(HookInstaller.hookCommand(cliPath: "/Applications/My Apps/SkyDock.app/skydock", agent: .codex)
                == "'/Applications/My Apps/SkyDock.app/skydock' agent-hook codex")
        let once = HookInstaller.install(into: original, command: command, events: HookInstaller.claudeEvents, agent: .claude)
        let twice = HookInstaller.install(into: once, command: command, events: HookInstaller.claudeEvents, agent: .claude)
        #expect(once == twice)
        #expect(HookInstaller.isInstalled(in: once, events: HookInstaller.claudeEvents, agent: .claude))
        #expect(once.objectValue?.map(\.key) == ["model", "hooks", "env"])
        // User's own Stop hook is kept, ours appended.
        let stopGroups = once["hooks"]?["Stop"]?.arrayValue ?? []
        #expect(stopGroups.count == 2)
        #expect(stopGroups[0]["hooks"]?.arrayValue?.first?["command"]?.stringValue == "say done")
        #expect(once["hooks"]?["PreToolUse"]?.arrayValue?.first?["matcher"]?.stringValue == "*")

        let removed = HookInstaller.uninstall(from: once, events: HookInstaller.claudeEvents)
        #expect(removed == original)
        #expect(!HookInstaller.isInstalled(in: removed, events: HookInstaller.claudeEvents, agent: .claude))
    }

    @Test func installIntoEmptyAndUninstallCleansUp() {
        let installed = HookInstaller.install(into: .null, command: "skydock agent-hook gemini",
                                              events: HookInstaller.geminiEvents, agent: .gemini)
        #expect(HookInstaller.isInstalled(in: installed, events: HookInstaller.geminiEvents, agent: .gemini))
        let removed = HookInstaller.uninstall(from: installed, events: HookInstaller.geminiEvents)
        #expect(removed["hooks"] == nil)
    }

    @Test func geminiHooksAreSwitchedOnWithMillisecondTimeouts() throws {
        let command = "/Applications/SkyDock.app/Contents/Helpers/skydock agent-hook gemini"
        let installed = HookInstaller.install(into: try JSONParser.parse(#"{"theme":"Dracula"}"#), command: command,
                                              events: HookInstaller.geminiEvents, agent: .gemini)
        // Gemini CLI runs no hooks until they're switched on, and reads timeouts in milliseconds.
        #expect(installed["hooks"]?["enabled"] == .bool(true))
        #expect(installed["tools"]?["enableHooks"] == .bool(true))
        let hook = installed["hooks"]?["AfterAgent"]?.arrayValue?.first?["hooks"]?.arrayValue?.first
        #expect(hook?["timeout"] == .number("5000"))
        #expect(!HookInstaller.needsRepair(installed, agent: .gemini))

        // What SkyDock 1.0 wrote: a 5 ms timeout and no on switch. Shown as off, and repaired.
        let old = try JSONParser.parse("""
        {"hooks":{"AfterAgent":[{"hooks":[{"type":"command","command":"\(command)","timeout":5}]}]}}
        """)
        #expect(HookInstaller.needsRepair(old, agent: .gemini))
        #expect(!HookInstaller.isInstalled(in: old, events: [("AfterAgent", nil)], agent: .gemini))
        let repaired = HookInstaller.install(into: old, command: command, events: HookInstaller.geminiEvents, agent: .gemini)
        #expect(!HookInstaller.needsRepair(repaired, agent: .gemini))
        #expect(repaired["hooks"]?["AfterAgent"]?.arrayValue?.count == 1)

        // Claude Code keeps seconds, and gets no switch it doesn't know.
        let claude = HookInstaller.install(into: .object([]), command: command, events: HookInstaller.claudeEvents, agent: .claude)
        #expect(claude["hooks"]?["Stop"]?.arrayValue?.first?["hooks"]?.arrayValue?.first?["timeout"] == .number("5"))
        #expect(claude["hooks"]?["enabled"] == nil)

        // Removing SkyDock leaves the person's own Gemini hooks switched on.
        let own = try JSONParser.parse(#"{"hooks":{"enabled":true,"AfterTool":[{"hooks":[{"type":"command","command":"lint"}]}]}}"#)
        let withOurs = HookInstaller.install(into: own, command: command, events: HookInstaller.geminiEvents, agent: .gemini)
        let without = HookInstaller.uninstall(from: withOurs, events: HookInstaller.geminiEvents)
        #expect(without["hooks"]?["enabled"] == .bool(true))
        #expect(without["hooks"]?["AfterTool"] != nil)
    }

    @Test func codexConfig() {
        let config = """
        model = "gpt-5-codex"

        [projects."/w/api"]
        trust_level = "trusted"
        """
        guard case let .updated(text) = HookInstaller.installCodex(config: config, cliPath: "/usr/local/bin/skydock") else {
            Issue.record("expected update"); return
        }
        let lines = text.components(separatedBy: "\n")
        let notifyIndex = lines.firstIndex { $0.hasPrefix("notify") }!
        let tableIndex = lines.firstIndex { $0.hasPrefix("[projects") }!
        #expect(notifyIndex < tableIndex)
        #expect(lines[notifyIndex] == #"notify = ["/usr/local/bin/skydock", "agent-hook", "codex"]"#)
        #expect(HookInstaller.isCodexInstalled(config: text))
        // Re-install replaces in place.
        guard case let .updated(again) = HookInstaller.installCodex(config: text, cliPath: "/opt/skydock") else {
            Issue.record("expected update"); return
        }
        #expect((again.components(separatedBy: "\n").filter { $0.hasPrefix("notify") }.count) == 1)
        #expect(HookInstaller.uninstallCodex(config: text).contains("notify") == false)

        #expect(HookInstaller.installCodex(config: "", cliPath: "/x/skydock") == .updated(#"notify = ["/x/skydock", "agent-hook", "codex"]"# + "\n"))
        // A value that isn't a list of strings is left alone.
        let conflict = HookInstaller.installCodex(config: "notify = \"terminal-notifier\"\n", cliPath: "/x/skydock")
        #expect(conflict == .conflict(existing: "notify = \"terminal-notifier\""))
    }

    @Test func codexChainsToTheProgramAlreadyThere() {
        let config = """
        model = "gpt-5-codex"
        notify = ["/Apps/Other Tool.app/Contents/MacOS/client", "turn-ended"] # theirs

        [tui]
        notifications = true
        """
        guard case let .updated(text) = HookInstaller.installCodex(config: config, cliPath: "/x/skydock") else {
            Issue.record("expected update"); return
        }
        let line = #"notify = ["/x/skydock", "agent-hook", "codex", "--then", "/Apps/Other Tool.app/Contents/MacOS/client", "turn-ended"]"#
        #expect(text.components(separatedBy: "\n")[1] == line)
        #expect(HookInstaller.isCodexInstalled(config: text))
        #expect(HookInstaller.codexKeepsOtherProgram(config: text))
        #expect(HookInstaller.installedCodexExecutable(config: text) == "/x/skydock")

        // Reinstalling (say, after the app moved) keeps their program once.
        guard case let .updated(again) = HookInstaller.installCodex(config: text, cliPath: "/new/skydock") else {
            Issue.record("expected update"); return
        }
        #expect(again.components(separatedBy: "\n")[1] == line.replacingOccurrences(of: "/x/skydock", with: "/new/skydock"))
        #expect(HookInstaller.installCodex(config: again, cliPath: "/new/skydock") == .updated(again))

        // Removing SkyDock puts their program back, without the comment SkyDock replaced.
        let restored = HookInstaller.uninstallCodex(config: again)
        #expect(restored.components(separatedBy: "\n")[1] == #"notify = ["/Apps/Other Tool.app/Contents/MacOS/client", "turn-ended"]"#)
        #expect(!HookInstaller.isCodexInstalled(config: restored))
        #expect(restored.hasSuffix("[tui]\nnotifications = true"))
    }

    @Test func readsCodexNotifyArraysOfEveryShape() {
        func items(_ text: String) -> [String]? {
            HookInstaller.codexNotify(in: text.components(separatedBy: "\n"))?.items
        }
        #expect(items(#"notify = ['C:\tools\n.exe', "a \"b\" \u00e9"]"#) == [#"C:\tools\n.exe"#, "a \"b\" é"])
        #expect(items("notify=[]") == [])
        #expect(items("notify = [\n  \"one\", # first\n  \"two\",\n]\nmodel = \"o3\"") == ["one", "two"])
        #expect(HookInstaller.codexNotify(in: ["notify = [", "  \"one\",", "]", "x = 1"])?.lines == 0..<3)
        #expect(items("notify = [\"a\"] trailing") == nil)
        #expect(items("notify = [1, 2]") == nil)
        #expect(items(#"notify = ["""multi"""]"#) == nil)
        #expect(items("[tui]\nnotify = [\"a\"]") == nil)

        // A multi-line list is replaced by one line, and the rest of the file is kept.
        let multi = "notify = [\n  \"say\",\n  \"done\",\n]\n\n[tui]\nx = 1\n"
        guard case let .updated(text) = HookInstaller.installCodex(config: multi, cliPath: "/x/skydock") else {
            Issue.record("expected update"); return
        }
        #expect(text == #"notify = ["/x/skydock", "agent-hook", "codex", "--then", "say", "done"]"# + "\n\n[tui]\nx = 1\n")
        #expect(HookInstaller.uninstallCodex(config: text) == "notify = [\"say\", \"done\"]\n\n[tui]\nx = 1\n")

        // Unusual characters survive the round trip.
        let odd = "/Users/me/My \"Apps\"/back\\slash/skydock"
        guard case let .updated(written) = HookInstaller.installCodex(config: "", cliPath: odd) else {
            Issue.record("expected update"); return
        }
        #expect(HookInstaller.installedCodexExecutable(config: written) == odd)
    }
}

/// Removing hooks: only SkyDock's go, whatever version wrote them, and the rest of each file stays.
@Suite struct HookRemovalTests {
    @Test func removesClaudeHooksAndKeepsTheRest() throws {
        let own = #"{"hooks":[{"type":"command","command":"say done"}]}"#
        let original = try JSONParser.parse(#"{"model":"opus","hooks":{"Stop":["# + own + #"]},"env":{"A":"1"}}"#)
        let withOurs = try JSONParser.parse("""
        {"model":"opus","hooks":{
          "Stop":[\(own),{"hooks":[{"type":"command","command":"'/Applications/My Apps/SkyDock.app/Contents/Helpers/skydock' agent-hook claude","timeout":5}]}],
          "PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"/usr/local/bin/skydock agent-hook claude","timeout":5}]}]
        },"env":{"A":"1"}}
        """)
        #expect(HookInstaller.containsSkyDockHook(withOurs["hooks"]?["Stop"]))
        let removed = HookInstaller.uninstall(from: withOurs, events: HookInstaller.claudeEvents)
        #expect(removed == original)
        #expect(removed.objectValue?.map(\.key) == ["model", "hooks", "env"])
        #expect(!HookInstaller.isInstalled(in: removed, events: HookInstaller.claudeEvents, agent: .claude))
        #expect(HookInstaller.uninstall(from: removed, events: HookInstaller.claudeEvents) == removed)

        // Only SkyDock's: another tool's hook that happens to say agent-hook stays.
        let other = try JSONParser.parse(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"my-tool agent-hook x"}]}]}}"#)
        #expect(HookInstaller.uninstall(from: other, events: HookInstaller.claudeEvents) == other)
        // Nothing left: the hooks key goes too.
        let only = try JSONParser.parse(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"skydock agent-hook claude"}]}]}}"#)
        #expect(HookInstaller.uninstall(from: only, events: HookInstaller.claudeEvents)["hooks"] == nil)
    }

    @Test func geminiKeepsThePersonsOwnHooksSwitchedOn() throws {
        let ours = #"{"hooks":[{"type":"command","command":"/x/skydock agent-hook gemini","timeout":5000}]}"#
        let alone = try JSONParser.parse(#"{"theme":"Dracula","hooks":{"enabled":true,"AfterAgent":["# + ours + #"]}}"#)
        let removed = HookInstaller.uninstall(from: alone, events: HookInstaller.geminiEvents)
        #expect(removed["hooks"] == nil && removed["theme"]?.stringValue == "Dracula")

        let mixed = try JSONParser.parse(#"{"hooks":{"enabled":true,"AfterTool":[{"hooks":[{"type":"command","command":"lint"}]}],"AfterAgent":["# + ours + #"]}}"#)
        let kept = HookInstaller.uninstall(from: mixed, events: HookInstaller.geminiEvents)
        #expect(kept["hooks"]?["enabled"] == .bool(true) && kept["hooks"]?["AfterTool"] != nil)
        #expect(kept["hooks"]?["AfterAgent"] == nil)
    }

    @Test func removingGivesCodexBackTheProgramSkyDockPassedEventsTo() {
        let config = """
        model = "gpt-5-codex"
        notify = ["/x/skydock", "agent-hook", "codex", "--then", "/Apps/Other Tool.app/Contents/MacOS/client", "turn-ended"]

        [tui]
        notifications = true
        """
        #expect(HookInstaller.isCodexInstalled(config: config))
        let restored = HookInstaller.uninstallCodex(config: config)
        #expect(restored.components(separatedBy: "\n")[1] == #"notify = ["/Apps/Other Tool.app/Contents/MacOS/client", "turn-ended"]"#)
        #expect(!HookInstaller.isCodexInstalled(config: restored))
        #expect(restored.hasSuffix("[tui]\nnotifications = true"))

        // SkyDock's alone: the line goes, and the rest stays.
        let plain = "model = \"o3\"\nnotify = [\"/usr/local/bin/skydock\", \"agent-hook\", \"codex\"]\n\n[projects.\"/w\"]\ntrust_level = \"trusted\""
        #expect(HookInstaller.uninstallCodex(config: plain) == "model = \"o3\"\n\n[projects.\"/w\"]\ntrust_level = \"trusted\"")
        // Someone else's notify program isn't touched.
        let theirs = "notify = [\"say\", \"done\"]\n"
        #expect(HookInstaller.uninstallCodex(config: theirs) == theirs)
        // A list over several lines, with unusual characters in the path.
        let multi = "notify = [\n  \"/Users/me/My \\\"Apps\\\"/back\\\\slash/skydock\",\n  \"agent-hook\", \"codex\", \"--then\",\n  \"say\", \"done\",\n]\n\n[tui]\nx = 1\n"
        #expect(HookInstaller.uninstallCodex(config: multi) == "notify = [\"say\", \"done\"]\n\n[tui]\nx = 1\n")
    }

    @Test func findsTheProgramSkyDockPassesEventsTo() {
        #expect(HookInstaller.chainedProgram(["/x/skydock", "agent-hook", "codex", "--then", "say", "hi"]) == ["say", "hi"])
        #expect(HookInstaller.chainedProgram(["say", "--then", "x"]).isEmpty)
    }
}

@Suite struct URLCommandTests {
    func req(_ s: String) -> IPCRequest? { URLCommand.request(from: URL(string: s)!) }

    @Test func notify() {
        let r = req("skydock://notify?title=Deploy%20done&body=prod&style=success")
        #expect(r?.command == IPCCommand.notify)
        #expect(r?.params["title"] == "Deploy done")
        #expect(req("skydock://notify") == nil)
    }

    @Test func timerVariants() {
        #expect(req("skydock://timer?duration=25m&label=Focus")?.params["seconds"] == "1500")
        #expect(req("skydock://timer/5m")?.params["seconds"] == "300")
        #expect(req("skydock://timer?minutes=2")?.params["seconds"] == "120")
        #expect(req("skydock://timer/stop")?.command == IPCCommand.timerStop)
        #expect(req("skydock://pomodoro")?.params["mode"] == "pomodoro")
        #expect(req("skydock://timer") == nil)
    }

    @Test func otherCommands() {
        #expect(req("skydock://awake/off")?.params["mode"] == "off")
        #expect(req("skydock://awake?minutes=30")?.params["mode"] == "on")
        #expect(req("skydock://awake/2h")?.params["mode"] == "on")
        #expect(req("skydock://awake/2h")?.params["minutes"] == "120")
        #expect(req("skydock://awake/90s")?.params["minutes"] == "2")
        // A page can't overflow the minutes or keep the Mac awake for more than a day: such links are refused.
        #expect(req("skydock://awake?minutes=9223372036854775807") == nil)
        #expect(req("skydock://awake?minutes=1e300") == nil)
        #expect(req("skydock://awake?minutes=-5") == nil)
        #expect(req("skydock://awake?minutes=nan") == nil)
        #expect(req("skydock://awake?minutes=2.5") == nil)
        #expect(req("skydock://open/clipboard")?.params["tab"] == "clipboard")
        #expect(req("skydock://toggle")?.command == IPCCommand.toggle)
        #expect(req("skydock://activity/end?id=x")?.command == IPCCommand.activityEnd)
        #expect(req("https://example.com") == nil)
        #expect(req("skydock://unknown") == nil)
        // Agent events come only from hooks on this Mac, never from a link a web page opens.
        #expect(req("skydock://agent?state=done") == nil)
    }

    @Test func everyCommandIsKnown() {
        for url in ["skydock://notify?title=a", "skydock://timer/1m", "skydock://awake", "skydock://open", "skydock://toggle",
                    "skydock://hide", "skydock://activity/start?id=a"] {
            #expect(IPCCommand.all.contains(req(url)!.command), "\(url)")
        }
    }
}

@Suite struct SchedulerTests {
    @Test func priorityRecencyAndExpiry() {
        var s = ActivityScheduler<String>()
        let t0 = Date(timeIntervalSince1970: 100)
        s.upsert(id: "music", kind: .media, item: "song", now: t0)
        #expect(s.current(now: t0)?.id == "music")
        s.upsert(id: "timer", kind: .timer, item: "5:00", now: t0)
        #expect(s.current(now: t0)?.id == "timer")
        s.upsert(id: "vol", kind: .hud, item: "50%", now: t0, lifetime: 2)
        #expect(s.current(now: t0.addingTimeInterval(1))?.id == "vol")
        #expect(s.current(now: t0.addingTimeInterval(3))?.id == "timer")
        #expect(s.nextExpiry(after: t0) == t0.addingTimeInterval(2))
        let pruned = s.prune(now: t0.addingTimeInterval(3))
        #expect(pruned)
        #expect(s.entries.count == 2)
        #expect(s.others(now: t0).map(\.id) == ["music"])
        #expect((s.current(now: t0) { $0 != .timer }?.id) == "music")
        s.remove(id: "timer")
        s.removeAll(kind: .media)
        #expect(s.current(now: t0) == nil)
    }

    @Test func tabsParse() {
        #expect(DockTab.parse("Clipboard") == .clipboard)
        #expect(DockTab.parse("ports") == .dev)
        #expect(DockTab.parse("claude") == .agents)
        #expect(DockTab.parse("nope") == nil)
        #expect(Set(DockTab.defaultOrder) == Set(DockTab.allCases))
    }
}

@Suite struct SocketTests {
    @Test func roundTripOverUnixSocket() throws {
        let dir = SocketFixture.temporaryDirectory()
        let path = dir.appendingPathComponent("t.sock").path
        let fd = try UnixSocket.listen(at: path)
        defer { close(fd); try? FileManager.default.removeItem(at: dir) }

        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        let served = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let client = accept(fd, nil, nil)
            UnixSocket.serve(connection: client) { request in
                IPCResponse.success("echo \(request.command)", data: request.params)
            }
            served.signal()
        }
        let response = try UnixSocket.send(IPCRequest(command: "ping", params: ["a": "b"]), to: path)
        #expect(response == IPCResponse(ok: true, message: "echo ping", data: ["a": "b"]))
        #expect(served.wait(timeout: .now() + 5) == .success)
    }

    @Test func notRunningIsReported() throws {
        do {
            _ = try UnixSocket.send(IPCRequest(command: "ping"), to: "/tmp/definitely-missing-\(UUID().uuidString.prefix(6)).sock")
            Issue.record("should throw")
        } catch let error as UnixSocketError {
            #expect(error.isNotRunning)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func pathTooLong() throws {
        #expect(throws: (any Error).self) { try UnixSocket.makeAddress(String(repeating: "a", count: 300)) }
    }

    @Test func shellScriptsMentionCLI() {
        for shell in ShellIntegration.Shell.allCases {
            let script = ShellIntegration.script(for: shell, cliPath: "/opt/my tools/skydock")
            #expect(script.contains("'/opt/my tools/skydock' command-finished"), "\(shell.rawValue)")
        }
    }
}
