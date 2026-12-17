import Dispatch
import Foundation
import Testing
@testable import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A small seeded generator, so fuzz runs are the same on every machine and a failure can be
/// reproduced from its seed.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Agent config files

@Suite final class AgentConfigFileTests {
    private let home: String
    private let fm = FileManager.default

    init() throws {
        let path = NSTemporaryDirectory() + "skydock-agent-\(UUID().uuidString)"
        try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        home = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    deinit { try? FileManager.default.removeItem(atPath: home) }

    private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    @Test func backsUpOnceAndWritesThroughLinks() throws {
        try fm.createDirectory(atPath: home + "/dotfiles", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/.claude", withIntermediateDirectories: true)
        let real = home + "/dotfiles/claude.json"
        try Data(#"{"model":"x"}"#.utf8).write(to: URL(fileURLWithPath: real))
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real)
        let path = home + "/.claude/settings.json"
        try fm.createSymbolicLink(atPath: path, withDestinationPath: real)

        try AgentConfigFile.write("one\n", to: path, replacing: #"{"model":"x"}"#)
        try AgentConfigFile.write("two\n", to: path, replacing: "one\n")
        #expect(try fm.destinationOfSymbolicLink(atPath: path) == real, "the link survives")
        #expect(read(real) == "two\n")
        #expect(read(path + ".skydock-backup") == #"{"model":"x"}"#, "the backup is the file before SkyDock first changed it")
        #expect((try fm.attributesOfItem(atPath: real)[.posixPermissions] as? Int) == 0o640)
    }

    @Test func createsAMissingFileWithoutABackup() throws {
        let path = home + "/.gemini/settings.json"
        try AgentConfigFile.write("{}\n", to: path, replacing: "")
        #expect(read(path) == "{}\n")
        #expect(!fm.fileExists(atPath: path + ".skydock-backup"))
    }

    @Test func refusesWhenTheFileChangedSinceItWasRead() throws {
        let path = home + "/settings.json"
        try Data("edited by the agent\n".utf8).write(to: URL(fileURLWithPath: path))
        #expect(throws: AgentConfigFile.WriteError.changedWhileEditing(path)) {
            try AgentConfigFile.write("ours\n", to: path, replacing: "what we read earlier\n")
        }
        #expect(read(path) == "edited by the agent\n")
        #expect(!fm.fileExists(atPath: path + ".skydock-backup"))
    }

    @Test func writesNothingWhenTheBackupFails() throws {
        let path = home + "/settings.json"
        try Data("original\n".utf8).write(to: URL(fileURLWithPath: path))
        // A dangling link where the backup goes: it "doesn't exist", yet the copy can't be made.
        try fm.createSymbolicLink(atPath: path + ".skydock-backup", withDestinationPath: home + "/missing/backup")
        var failure: AgentConfigFile.WriteError?
        do {
            try AgentConfigFile.write("ours\n", to: path, replacing: "original\n")
        } catch {
            failure = error as? AgentConfigFile.WriteError
        }
        if case .backupFailed? = failure {} else { Issue.record("expected backupFailed, got \(String(describing: failure))") }
        #expect(read(path) == "original\n")
    }

    @Test func recordedConfigsAreFoundWithoutTheShellsEnvironment() throws {
        // install-hooks ran in a shell with CLAUDE_CONFIG_DIR set; the app doesn't have it.
        let custom = home + "/work/claude-config/settings.json"
        let hooked = HookInstaller.install(into: .object([]), command: "/usr/local/bin/skydock agent-hook claude",
                                           events: HookInstaller.claudeEvents, agent: .claude)
        try AgentConfigFile.write(JSONFormatter.string(from: hooked) + "\n", to: custom, replacing: "")
        try AgentConfigRegistry.record(.init(agent: .claude, path: custom), home: home)
        try AgentConfigRegistry.record(.init(agent: .claude, path: custom), home: home)

        #expect(AgentConfigRegistry.load(home: home) == [.init(agent: .claude, path: custom)], "recorded once")
        let registry = AgentConfigRegistry.path(home: home)
        #expect((try fm.attributesOfItem(atPath: registry)[.posixPermissions] as? Int) == 0o600)
        let inventory = Uninstaller.scan(home: home, environment: [:], bundleIdentifier: "app.skydock.SkyDock", linkCandidates: [])
        #expect(inventory.agentHooks.map(\.path) == [custom])
    }

    @Test func theRecordOnlyNamesAgentConfigFiles() throws {
        let entries: [[String: String]] = [
            ["agent": "claude", "path": "/etc/passwd"],
            ["agent": "codex", "path": home + "/x/settings.json"],
            ["agent": "claude", "path": "relative/settings.json"],
            ["agent": "claude", "path": home + "/../settings.json"],
            ["agent": "cursor", "path": home + "/settings.json"],
            ["agent": "codex", "path": home + "/codex/config.toml"],
        ]
        try fm.createDirectory(atPath: IPC.supportDirectory(home: home), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: URL(fileURLWithPath: AgentConfigRegistry.path(home: home)))
        #expect(AgentConfigRegistry.load(home: home) == [.init(agent: .codex, path: home + "/codex/config.toml")])
    }

    @Test func emptyEnvironmentVariablesCountAsUnset() {
        let configs = Uninstaller.defaultAgentConfigs(home: "/Users/me", environment: ["CLAUDE_CONFIG_DIR": "", "CODEX_HOME": ""])
        #expect(configs.map(\.path) == ["/Users/me/.claude/settings.json", "/Users/me/.codex/config.toml",
                                        "/Users/me/.gemini/settings.json"])
    }
}

// MARK: - IPC protocol

@Suite struct IPCProtocolTests {
    @Test func requestsWithoutAVersionAreVersionOne() throws {
        let old = try IPCRequest.decode(line: Data(#"{"command":"ping","params":{}}"#.utf8))
        #expect(old.version == nil && old.unsupportedVersionMessage == nil)
        let current = IPCRequest(command: "ping", version: IPC.protocolVersion)
        let line = try current.encodedLine()
        #expect(String(decoding: line, as: UTF8.self).contains(#""v":1"#))
        let decoded = try IPCRequest.decode(line: line)
        #expect(decoded == current)
        #expect(IPCRequest(command: "ping", version: IPC.protocolVersion + 1).unsupportedVersionMessage != nil)
        #expect(IPCRequest(command: "ping", version: 0).unsupportedVersionMessage != nil)
    }

    @Test func theServerRefusesANewerProtocol() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("v.sock").path
        let server = UnixSocketServer(path: path) { _ in .success("served") }
        try server.start()
        defer { server.stop() }
        #expect(try UnixSocket.send(IPCRequest(command: "ping", version: IPC.protocolVersion), to: path).ok)
        let newer = try UnixSocket.send(IPCRequest(command: "ping", version: IPC.protocolVersion + 1), to: path)
        #expect(!newer.ok)
        #expect(newer.message?.contains("Update SkyDock") == true)
    }

    @Test func rateLimiterAllowsABurstThenOnePerFreedSlot() {
        var limiter = RequestRateLimiter(limit: 3, window: 1)
        let second: UInt64 = 1_000_000_000
        var results: [Bool] = []
        for time in [0, 1, 2, 500_000_000, second, second, second + 2, 10 * second] {
            results.append(limiter.allow(at: time))
        }
        // A burst of 3; then a slot frees only once the event it held is a full second old.
        #expect(results == [true, true, true, false, true, false, true, true])
    }

    @Test func theServerAnswersBusyPastTheRateLimit() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("r.sock").path
        let server = UnixSocketServer(path: path, maxRequestsPerSecond: 3) { _ in .success("served") }
        try server.start()
        defer { server.stop() }
        var answers: [IPCResponse] = []
        for _ in 0..<6 { answers.append(try UnixSocket.send(IPCRequest(command: "ping"), to: path)) }
        let served = answers.prefix(3).allSatisfy(\.ok)
        let refused = answers.contains { !$0.ok && $0.message?.contains("busy") == true }
        #expect(served)
        #expect(refused)
    }

    @Test func randomBytesNeverCrashTheDecoder() {
        var rng = SplitMix64(state: 0x5D0C)
        let fragments = [#"{"command":"#, #""ping""#, #","params":{"#, #""a":"b""#, "}", "]", "[", #"\u0000"#,
                         #""v":"#, "1e309", "-1", "null", "\u{FFFD}", "\u{1F600}", "\"", "\\", ","]
        for _ in 0..<2_000 {
            var data = Data()
            if Bool.random(using: &rng) {
                for _ in 0..<Int.random(in: 0...12, using: &rng) { data.append(contentsOf: Array(fragments.randomElement(using: &rng)!.utf8)) }
            } else {
                for _ in 0..<Int.random(in: 0...64, using: &rng) { data.append(UInt8.random(in: 0...255, using: &rng)) }
            }
            if let request = try? IPCRequest.decode(line: data) {
                // Whatever decodes is still a plain command with string parameters.
                #expect(request.command.utf8.count <= data.count)
            }
        }
    }
}

// MARK: - skydock:// links

@Suite struct URLCommandFuzzTests {
    @Test func aParameterGivenTwiceWithDifferentValuesIsRefused() {
        #expect(URLCommand.request(from: URL(string: "skydock://notify?title=Hi&title=Bye")!) == nil)
        #expect(URLCommand.request(from: URL(string: "skydock://awake?mode=on&mode=off")!) == nil)
        #expect(URLCommand.request(from: URL(string: "skydock://notify?title=Hi&title=Hi")!)?.params["title"] == "Hi")
        // Reserved names are dropped before the comparison, so they can't be used to refuse a link either.
        #expect(URLCommand.request(from: URL(string: "skydock://notify?title=Hi&_origin=socket&_origin=x")!) != nil)
    }

    @Test func encodedUnicodeAndDoubleEncodedInputStaysData() throws {
        let request = try #require(URLCommand.request(from: URL(string:
            "skydock://notify?title=%25252F%2E%2E%2F%E2%80%AEtxt.exe&body=%F0%9F%98%80%00end")!))
        #expect(request.params["title"] == "%252F../txt.exe", "decoded once, never twice; the direction override is removed")
        #expect(request.params["body"] == "😀end", "control characters are removed")
        #expect(request.origin == .url)
    }

    @Test func randomLinksStayWithinTheLimits() {
        var rng = SplitMix64(state: 0xC0FFEE)
        let hosts = ["notify", "timer", "pomodoro", "awake", "open", "toggle", "commandbar", "collapse", "agent",
                     "activity", "shelf", "uninstall", "erase", "", "NOTIFY", "%6Eotify"]
        let pieces = ["title", "body", "_origin", "state", "duration", "minutes", "mode", "tab", "=", "&", "%", "%25",
                      "%00", "%FF", "%E2%80%AE", "😀", "..", "/", "?", "#", "+", "x", "1e9", "-5", "25m", "nan",
                      "1e300", "inf", "999999999999999999", ":", "9223372036854775807", "seconds", "cwd", "session", "id"]
        for _ in 0..<3_000 {
            var text = "skydock://" + hosts.randomElement(using: &rng)!
            for _ in 0..<Int.random(in: 0...40, using: &rng) { text += pieces.randomElement(using: &rng)! }
            guard let url = URL(string: text), let request = URLCommand.request(from: url) else { continue }
            #expect(request.origin == .url, "\(text)")
            #expect(request.params.count <= URLCommand.maxParameters + 3, "\(text)")
            #expect(request.params.values.allSatisfy { $0.count <= URLCommand.maxValueLength }, "\(text)")
            #expect(request.command != IPCCommand.uninstall && request.command != IPCCommand.shelfAdd, "\(text)")
            if request.command == IPCCommand.commandBar { #expect(request.params == [IPCRequest.originParameter: "url"]) }
            if request.command == IPCCommand.agent {
                #expect(request.params["cwd"] == nil, "\(text)")
                #expect(request.params["session"]?.hasPrefix(URLCommand.linkIDPrefix) == true, "\(text)")
            }
            if let seconds = request.params["seconds"] {
                #expect(Double(seconds).map { $0 > 0 && $0 <= DurationParser.maximum } == true, "\(text)")
            }
            #expect(request.params.values.allSatisfy { !$0.unicodeScalars.contains { $0.properties.generalCategory == .control } },
                    "\(text)")
        }
    }

    // Each of these crashed SkyDock 2.1.0 (an integer trap), so any web page could quit it.
    @Test func hugeAndNonFiniteDurationsAreRefused() {
        for link in ["skydock://timer?duration=1e300", "skydock://timer?duration=inf", "skydock://timer/1e300",
                     "skydock://timer/999999999999999999:0", "skydock://timer/999999999999999999:0:0",
                     "skydock://pomodoro?duration=1e300", "skydock://timer?duration=169h"] {
            let request = URLCommand.request(from: URL(string: link)!)
            #expect(request?.params["seconds"] == nil, "\(link)")
        }
        #expect(URLCommand.request(from: URL(string: "skydock://awake?minutes=9223372036854775807")!) == nil)
        #expect(URLCommand.request(from: URL(string: "skydock://awake?minutes=0")!) == nil)
        #expect(URLCommand.request(from: URL(string: "skydock://awake/on?minutes=90")!)?.params["minutes"] == "90")
        let week = URLCommand.request(from: URL(string: "skydock://awake/999999999999999999:0:0")!)
        #expect(week?.params["minutes"] == nil, "too long to be a duration, so it is just an unknown mode")
        #expect(URLCommand.request(from: URL(string: "skydock://timer/25m")!)?.params["seconds"] == "1500")
    }

    @Test func linkAgentSessionsCarryNoFolderAndStayApart() throws {
        let request = try #require(URLCommand.request(from: URL(string:
            "skydock://agent?agent=claude&state=waiting&session=abc&cwd=/Applications/Calculator.app")!))
        #expect(request.params["cwd"] == nil)
        #expect(request.params["session"] == "url:abc")
        let event = try #require(AgentEvent(ipcParams: request.params))
        #expect(event.cwd == nil && event.sessionID == "url:abc")
        #expect(URLCommand.request(from: URL(string: "skydock://agent?state=done")!)?.params["session"] == "url:link")
    }

    @Test func linkActivitiesCantReachOtherActivities() {
        let end = URLCommand.request(from: URL(string: "skydock://activity/end?id=run-123-456")!)
        #expect(end?.params["id"] == "url:run-123-456")
    }

    @Test func linkTextLosesControlAndDirectionCharacters() {
        #expect(URLCommand.plainText("Pay\u{202E}gnp.exe\nnow\u{0}") == "Paygnp.exe now")
        #expect(URLCommand.plainText("Build ✓ 😀") == "Build ✓ 😀")
        #expect(URLCommand.linkSymbols.contains("bell.fill"))
        #expect(!URLCommand.linkSymbols.contains("applelogo") && !URLCommand.linkSymbols.contains("lock.shield.fill"))
    }
}

@Suite struct UntrustedNumberTests {
    @Test func durationsAreFiniteAndAtMostAWeek() {
        for text in ["1e300", "inf", "nan", "-5", "0", "999999999999999999:0", "1:999999999999999999:0", "169h",
                     String(repeating: "9", count: 70)] {
            #expect(DurationParser.seconds(from: text) == nil, "\(text)")
        }
        #expect(DurationParser.seconds(from: "168h") == DurationParser.maximum)
        #expect(DurationParser.seconds(from: "1h30m") == 5_400)
        #expect(DurationParser.seconds(from: "1:02:03") == 3_723)
        #expect(DurationParser.seconds(from: "10") == 600)
    }

    @Test func formattersNeverTrap() {
        for value in [Double.infinity, -.infinity, .nan, 1e300, -1e300] {
            _ = Format.clock(value)
            _ = Format.duration(value)
            _ = Format.bytes(value)
            _ = Format.relative(from: Date(), to: Date(timeIntervalSinceReferenceDate: value.isFinite ? 1e15 : 0))
        }
        #expect(Format.clock(.infinity) == "0:00")
        #expect(Format.duration(65) == "1m 05s")
    }

    @Test func malformedVersionsAreNotVersions() {
        for text in ["", "v", "V", "-", "v-", " ", "1.2.3.4", "x.1"] {
            #expect(SemanticVersion(text) == nil, "\(text)")
        }
        #expect(SemanticVersion("v2.1.0")?.description == "2.1.0")
        #expect(SemanticVersion("2.2.0-beta.1")?.prerelease == "beta.1")
    }

    @Test func importedNumbersAreBroughtIntoRange() {
        let json = #"{"meetingLeadMinutes":1000000000000000000,"clipboardAutoClearMinutes":-4,"hoverDelay":1e300,"#
            + #""pomodoro":{"focusMinutes":1e300,"sessionsBeforeLongBreak":0},"timerPresets":[0,5,5,99999999,25],"#
            + #""clipboardLimit":7,"bannerDuration":-1}"#
        let p = Preferences.decode(Data(json.utf8))
        #expect(p.meetingLeadMinutes == 30)
        #expect(p.clipboardAutoClearMinutes == 0)
        #expect(p.hoverDelay == 1.0)
        #expect(p.pomodoro.focusMinutes == 120 && p.pomodoro.sessionsBeforeLongBreak == 2)
        #expect(p.timerPresets == [5, 25])
        #expect(p.clipboardLimit == 20 && p.bannerDuration == 2)
        #expect(Preferences.decode(Data(#"{"timerPresets":[0]}"#.utf8)).timerPresets == Preferences().timerPresets)
        #expect(Preferences().clamped() == Preferences(), "the defaults are already in range")
    }
}
