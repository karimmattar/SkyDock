import Foundation
import Testing
@testable import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Hooks SkyDock 2.0 and earlier put in coding agents' settings. SkyDock removes them now; these
/// fixtures are what those versions wrote.
@Suite struct LegacyAgentHookTests {
    @Test func shellQuote() {
        #expect(Format.shellQuoted("/usr/local/bin/skydock") == "/usr/local/bin/skydock")
        #expect(Format.shellQuoted("/A B/it's") == #"'/A B/it'\''s'"#)
    }

    @Test func removesClaudeHooksAndKeepsTheRest() throws {
        let own = #"{"hooks":[{"type":"command","command":"say done"}]}"#
        let original = try JSONParser.parse(#"{"model":"opus","hooks":{"Stop":["# + own + #"]},"env":{"A":"1"}}"#)
        let withOurs = try JSONParser.parse("""
        {"model":"opus","hooks":{
          "Stop":[\(own),{"hooks":[{"type":"command","command":"'/Applications/My Apps/SkyDock.app/Contents/Helpers/skydock' agent-hook claude","timeout":5}]}],
          "PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"/usr/local/bin/skydock agent-hook claude","timeout":5}]}]
        },"env":{"A":"1"}}
        """)
        #expect(LegacyAgentHooks.isInstalled(in: withOurs, events: LegacyAgentHooks.claudeEvents))
        let removed = LegacyAgentHooks.uninstall(from: withOurs, events: LegacyAgentHooks.claudeEvents)
        #expect(removed == original)
        #expect(removed.objectValue?.map(\.key) == ["model", "hooks", "env"])
        #expect(!LegacyAgentHooks.isInstalled(in: removed, events: LegacyAgentHooks.claudeEvents))
        #expect(LegacyAgentHooks.uninstall(from: removed, events: LegacyAgentHooks.claudeEvents) == removed)

        // Only SkyDock's: another tool's hook that happens to say agent-hook stays.
        let other = try JSONParser.parse(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"my-tool agent-hook x"}]}]}}"#)
        #expect(LegacyAgentHooks.uninstall(from: other, events: LegacyAgentHooks.claudeEvents) == other)
        // Nothing left: the hooks key goes too.
        let only = try JSONParser.parse(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"skydock agent-hook claude"}]}]}}"#)
        #expect(LegacyAgentHooks.uninstall(from: only, events: LegacyAgentHooks.claudeEvents)["hooks"] == nil)
    }

    @Test func geminiKeepsThePersonsOwnHooksSwitchedOn() throws {
        let ours = #"{"hooks":[{"type":"command","command":"/x/skydock agent-hook gemini","timeout":5000}]}"#
        let alone = try JSONParser.parse(#"{"theme":"Dracula","hooks":{"enabled":true,"AfterAgent":["# + ours + #"]}}"#)
        let removed = LegacyAgentHooks.uninstall(from: alone, events: LegacyAgentHooks.geminiEvents)
        #expect(removed["hooks"] == nil && removed["theme"]?.stringValue == "Dracula")

        let mixed = try JSONParser.parse(#"{"hooks":{"enabled":true,"AfterTool":[{"hooks":[{"type":"command","command":"lint"}]}],"AfterAgent":["# + ours + #"]}}"#)
        let kept = LegacyAgentHooks.uninstall(from: mixed, events: LegacyAgentHooks.geminiEvents)
        #expect(kept["hooks"]?["enabled"] == .bool(true) && kept["hooks"]?["AfterTool"] != nil)
        #expect(kept["hooks"]?["AfterAgent"] == nil)
    }

    @Test func codexGetsBackTheProgramSkyDockPassedEventsTo() {
        let config = """
        model = "gpt-5-codex"
        notify = ["/x/skydock", "agent-hook", "codex", "--then", "/Apps/Other Tool.app/Contents/MacOS/client", "turn-ended"]

        [tui]
        notifications = true
        """
        #expect(LegacyAgentHooks.isCodexInstalled(config: config))
        let restored = LegacyAgentHooks.uninstallCodex(config: config)
        #expect(restored.components(separatedBy: "\n")[1] == #"notify = ["/Apps/Other Tool.app/Contents/MacOS/client", "turn-ended"]"#)
        #expect(!LegacyAgentHooks.isCodexInstalled(config: restored))
        #expect(restored.hasSuffix("[tui]\nnotifications = true"))

        // SkyDock's alone: the line goes, and the rest stays.
        let plain = "model = \"o3\"\nnotify = [\"/usr/local/bin/skydock\", \"agent-hook\", \"codex\"]\n\n[projects.\"/w\"]\ntrust_level = \"trusted\""
        #expect(LegacyAgentHooks.uninstallCodex(config: plain) == "model = \"o3\"\n\n[projects.\"/w\"]\ntrust_level = \"trusted\"")
        // Someone else's notify program isn't touched.
        let theirs = "notify = [\"say\", \"done\"]\n"
        #expect(LegacyAgentHooks.uninstallCodex(config: theirs) == theirs)
        // A list over several lines, with unusual characters in the path.
        let multi = "notify = [\n  \"/Users/me/My \\\"Apps\\\"/back\\\\slash/skydock\",\n  \"agent-hook\", \"codex\", \"--then\",\n  \"say\", \"done\",\n]\n\n[tui]\nx = 1\n"
        #expect(LegacyAgentHooks.uninstallCodex(config: multi) == "notify = [\"say\", \"done\"]\n\n[tui]\nx = 1\n")
    }

    @Test func readsCodexNotifyArraysOfEveryShape() {
        func items(_ text: String) -> [String]? {
            LegacyAgentHooks.codexNotify(in: text.components(separatedBy: "\n"))?.items
        }
        #expect(items(#"notify = ['C:\tools\n.exe', "a \"b\" \u00e9"]"#) == [#"C:\tools\n.exe"#, "a \"b\" é"])
        #expect(items("notify=[]") == [])
        #expect(items("notify = [\n  \"one\", # first\n  \"two\",\n]\nmodel = \"o3\"") == ["one", "two"])
        #expect(LegacyAgentHooks.codexNotify(in: ["notify = [", "  \"one\",", "]", "x = 1"])?.lines == 0..<3)
        #expect(items("notify = [\"a\"] trailing") == nil)
        #expect(items("notify = [1, 2]") == nil)
        #expect(items(#"notify = ["""multi"""]"#) == nil)
        #expect(items("[tui]\nnotify = [\"a\"]") == nil)
        #expect(LegacyAgentHooks.chainedProgram(["/x/skydock", "agent-hook", "codex", "--then", "say", "hi"]) == ["say", "hi"])
        #expect(LegacyAgentHooks.chainedProgram(["say", "--then", "x"]).isEmpty)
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
        #expect(req("skydock://open/clipboard")?.params["tab"] == "clipboard")
        #expect(req("skydock://toggle")?.command == IPCCommand.toggle)
        #expect(req("skydock://activity/end?id=x")?.command == IPCCommand.activityEnd)
        #expect(req("https://example.com") == nil)
        #expect(req("skydock://unknown") == nil)
        // Terminal agents reported through here until the Agent Hub replaced their hooks.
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
