import Dispatch
import Foundation
import Testing
@testable import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Short socket folders: `sockaddr_un` paths are limited to ~104 bytes, and the system temp
/// folder on macOS is already longer than half of that.
enum SocketFixture {
    static func temporaryDirectory() -> URL {
        URL(fileURLWithPath: "/tmp").appendingPathComponent("sd-\(UUID().uuidString.prefix(8))")
    }

    static func permissions(of path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int
    }
}

/// A value handed back from another thread.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    var value: Value? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

// MARK: - IPC server

@Suite struct UnixSocketServerTests {
    @Test func servesRequestsAndCleansUpOnStop() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("s.sock").path
        let server = UnixSocketServer(path: path) { request in
            IPCResponse.success("got \(request.command)", data: request.params)
        }
        try server.start()
        #expect(server.isRunning)
        try server.start() // a second start is a no-op, not a "address in use" error

        for i in 0..<5 {
            let response = try UnixSocket.send(IPCRequest(command: "ping", params: ["n": "\(i)"]), to: path)
            #expect(response == IPCResponse(ok: true, message: "got ping", data: ["n": "\(i)"]))
        }

        server.stop()
        #expect(!server.isRunning)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(throws: UnixSocketError.self) { try UnixSocket.send(IPCRequest(command: "ping"), to: path, timeout: 0.5) }
    }

    @Test func answersBusyInsteadOfQueueingPastTheLimit() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("b.sock").path
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let server = UnixSocketServer(path: path, maxConcurrentConnections: 1, timeout: 5) { request in
            if request.command == "slow" {
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
            }
            return .success("done")
        }
        try server.start()
        defer { server.stop() }

        let slowFinished = DispatchSemaphore(value: 0)
        let slowResponse = LockedBox<IPCResponse>()
        Thread.detachNewThread {
            slowResponse.value = try? UnixSocket.send(IPCRequest(command: "slow"), to: path, timeout: 5)
            slowFinished.signal()
        }
        #expect(entered.wait(timeout: .now() + 5) == .success)

        let busy = try UnixSocket.send(IPCRequest(command: "fast"), to: path, timeout: 2)
        #expect(busy.ok == false)
        #expect(busy.message?.contains("busy") == true)

        release.signal()
        #expect(slowFinished.wait(timeout: .now() + 5) == .success)
        #expect(slowResponse.value?.ok == true)

        // The slot is free again. The server gives it back just after it closes the slow
        // connection, which can be a moment after the client has read its answer, so allow
        // that moment (a request in it is answered "busy").
        var freed = false
        for _ in 0..<100 where !freed {
            freed = try UnixSocket.send(IPCRequest(command: "fast"), to: path).ok
            if !freed { Thread.sleep(forTimeInterval: 0.01) }
        }
        #expect(freed)
    }

    /// The race behind a busy answer, made deterministic: the server has already answered and
    /// closed before the client writes its request. The client must return that answer, not
    /// fail with "Broken pipe".
    @Test func readsTheAnswerWhenTheServerClosedBeforeTheRequest() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        let (client, server) = (fds[0], fds[1])
        defer { close(client) }
        UnixSocket.disableSigPipe(client)
        UnixSocket.setTimeout(client, seconds: 2)

        try UnixSocket.writeAll(server, try IPCResponse.failure("SkyDock is busy. Try again.").encodedLine())
        close(server)

        let response = try UnixSocket.exchange(IPCRequest(command: "ping"), over: client)
        #expect(response.ok == false)
        #expect(response.message == "SkyDock is busy. Try again.")
    }

    @Test func malformedRequestsGetAnErrorNotACrash() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("m.sock").path
        let server = UnixSocketServer(path: path) { _ in .success("unreachable") }
        try server.start()
        defer { server.stop() }

        let fd = socket(AF_UNIX, UnixSocket.streamType, 0)
        #expect(fd >= 0)
        defer { close(fd) }
        UnixSocket.setTimeout(fd, seconds: 2)
        var addr = try UnixSocket.makeAddress(path)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(connected == 0)
        try UnixSocket.writeAll(fd, Data("this is not json\n".utf8))
        let response = try IPCResponse.decode(line: try UnixSocket.readLine(fd))
        #expect(response.ok == false)
        #expect(response.message?.hasPrefix("Bad request") == true)
    }
}

// MARK: - Socket folder and path safety

@Suite struct SocketPathSafetyTests {
    @Test func createsAPrivateFolder() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try UnixSocket.prepareDirectory(dir.path)
        #expect(SocketFixture.permissions(of: dir.path) == 0o700)
    }

    @Test func refusesAFolderOthersCanWriteTo() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o777)
        #expect(throws: UnixSocketError.insecureDirectory(dir.path)) { try UnixSocket.prepareDirectory(dir.path) }
        #expect(throws: UnixSocketError.self) { try UnixSocket.listen(at: dir.appendingPathComponent("x.sock").path) }

        // Sticky folders such as /tmp are fine: nobody can replace a file they don't own.
        chmod(dir.path, 0o1777)
        try UnixSocket.prepareDirectory(dir.path)
    }

    @Test func refusesAFileWhereTheFolderShouldBe() throws {
        let file = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("x".utf8).write(to: file)
        #expect(throws: UnixSocketError.insecureDirectory(file.path)) { try UnixSocket.prepareDirectory(file.path) }
    }

    @Test func neverDeletesSomethingThatIsNotASocket() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("ipc.sock").path
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: path))

        #expect(throws: UnixSocketError.notASocket(path)) { try UnixSocket.listen(at: path) }
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "keep me")

        // A symbolic link is not followed or removed either.
        let link = dir.appendingPathComponent("link.sock").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        #expect(throws: UnixSocketError.notASocket(link)) { try UnixSocket.removeStaleSocket(at: link) }
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func replacesAStaleSocket() throws {
        let dir = SocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("stale.sock").path
        close(try UnixSocket.listen(at: path)) // closed without unlinking, like a crash
        #expect(FileManager.default.fileExists(atPath: path))
        let fd = try UnixSocket.listen(at: path)
        close(fd)
    }

    @Test func missingSocketIsNotAnError() throws {
        try UnixSocket.removeStaleSocket(at: "/tmp/sd-missing-\(UUID().uuidString)")
    }
}

// MARK: - skydock:// URLs

@Suite struct URLCommandTrustTests {
    func req(_ s: String) -> IPCRequest? { URLCommand.request(from: URL(string: s)!) }

    @Test func commandBarLinkCannotTypeIntoTheBar() throws {
        let request = try #require(req("skydock://commandbar?query=Empty%20Trash"))
        #expect(request.command == IPCCommand.commandBar)
        #expect(request.params["query"] == nil)
        #expect(request.origin == .url)
    }

    @Test func requestsFromURLsAreMarkedUntrusted() throws {
        let request = try #require(req("skydock://notify?title=Hi"))
        #expect(request.origin == .url)
        #expect(IPCRequest(command: IPCCommand.notify).origin == .socket)
    }

    @Test func urlCannotForgeTheOriginMarker() throws {
        let request = try #require(req("skydock://notify?title=Hi&_origin=socket&_secret=1"))
        #expect(request.origin == .url)
        #expect(request.params["_secret"] == nil)
    }

    @Test func oversizedQueriesAreCapped() throws {
        let tooMany = (0..<(URLCommand.maxParameters * 4)).map { "p\($0)=x" }.joined(separator: "&")
        let capped = try #require(req("skydock://notify?title=a&" + tooMany))
        #expect(capped.params.count <= URLCommand.maxParameters + 1) // + the origin marker

        let long = String(repeating: "a", count: URLCommand.maxValueLength * 3)
        let cut = try #require(req("skydock://notify?title=" + long))
        #expect(cut.params["title"]?.count == URLCommand.maxValueLength)
    }

    @Test func timerLengthsAreClamped() {
        #expect(req("skydock://timer?minutes=100000")?.params["seconds"] == "\(24 * 60 * 60)")
        #expect(req("skydock://timer?minutes=nan") == nil)
        #expect(req("skydock://timer?minutes=-5") == nil)
    }

    @Test func originSurvivesTheWireFormat() throws {
        let request = IPCRequest(command: IPCCommand.notify,
                                 params: ["title": "x", IPCRequest.originParameter: IPCRequest.Origin.url.rawValue])
        let decoded = try IPCRequest.decode(line: try request.encodedLine())
        #expect(decoded.origin == .url)
        #expect(decoded.params["title"] == "x")
    }
}

// MARK: - Update check

@Suite struct ReleaseInfoTests {
    let releases = "https://github.com/karimmattar/SkyDock/releases"

    func json(tag: String = "v1.3.0", url: String? = nil, draft: Bool = false, prerelease: Bool = false) -> Data {
        let page = url ?? "\(releases)/tag/\(tag)"
        return Data(#"{"tag_name":"\#(tag)","html_url":"\#(page)","draft":\#(draft),"prerelease":\#(prerelease)}"#.utf8)
    }

    @Test func parsesAPublishedRelease() throws {
        let info = try #require(ReleaseInfo.parse(json(), releasesURL: releases))
        #expect(info.tag == "v1.3.0")
        #expect(info.pageURL.absoluteString == "\(releases)/tag/v1.3.0")
        #expect(info.isNewer(than: "1.2.9"))
        #expect(!info.isNewer(than: "1.3.0"))
        #expect(!info.isNewer(than: "2.0.0"))
        #expect(!info.isNewer(than: "not a version"))
    }

    @Test func ignoresDraftsPrereleasesAndOddTags() {
        #expect(ReleaseInfo.parse(json(draft: true), releasesURL: releases) == nil)
        #expect(ReleaseInfo.parse(json(prerelease: true), releasesURL: releases) == nil)
        #expect(ReleaseInfo.parse(json(tag: "v2.0.0-beta.1"), releasesURL: releases) == nil)
        #expect(ReleaseInfo.parse(json(tag: "nightly"), releasesURL: releases) == nil)
        #expect(ReleaseInfo.parse(json(tag: "v" + String(repeating: "1", count: 80)), releasesURL: releases) == nil)
        #expect(ReleaseInfo.parse(Data("not json".utf8), releasesURL: releases) == nil)
    }

    @Test func onlyOpensSkyDocksOwnReleasePages() {
        let hostile = [
            "https://evil.example/karimmattar/SkyDock/releases/tag/v1.3.0",
            "http://github.com/karimmattar/SkyDock/releases/tag/v1.3.0",
            "https://github.com/someone/SkyDock/releases/tag/v1.3.0",
            "\(releases)/../../../someone/else",
            "https://github.com/karimmattar/SkyDock/releases@evil.example/x",
            releases + "evil",
            "javascript:alert(1)",
        ]
        for page in hostile {
            #expect(ReleaseInfo.parse(json(url: page), releasesURL: releases) == nil, "\(page)")
        }
    }

    @Test func rejectsHugeResponses() {
        var body = Data(#"{"tag_name":"v1.3.0","html_url":"\#(releases)/tag/v1.3.0","pad":""#.utf8)
        body.append(Data(repeating: 0x61, count: 1_100_000))
        body.append(Data(#""}"#.utf8))
        #expect(ReleaseInfo.parse(body, releasesURL: releases) == nil)
    }

    @Test func linksPointAtTheSameRepository() {
        #expect(SkyDockInfo.name == "SkyDock")
        #expect(SemanticVersion(SkyDockInfo.version) != nil)
        #expect(Int(SkyDockInfo.build) != nil)
        for link in [SkyDockInfo.releasesURL, SkyDockInfo.issuesURL, SkyDockInfo.changelogURL] {
            #expect(link.hasPrefix(SkyDockInfo.repositoryURL + "/"), "\(link)")
        }
        #expect(SkyDockInfo.releasesAPI.hasSuffix("/repos/\(SkyDockInfo.repositorySlug)/releases/latest"))
    }
}

// MARK: - Clipboard classification limits

@Suite struct ClassifierLimitTests {
    @Test func hugeTextIsClassifiedQuickly() {
        let huge = String(repeating: "word ", count: 400_000) // ~2 MB, single line
        let start = Date()
        #expect(ContentClassifier.classify(huge) == .text)
        let bigJSON = "[" + Array(repeating: "1", count: 300_000).joined(separator: ",") + "]" // ~600 KB
        #expect(ContentClassifier.classify(bigJSON) != .json) // over the parse limit
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func smallInputsStillClassify() {
        #expect(ContentClassifier.classify(#"{"a": [1, 2, 3]}"#) == .json)
        #expect(ContentClassifier.classify("#ff8800") == .hexColor)
        #expect(ContentClassifier.classify("https://example.com/path") == .url)
    }

    @Test func longCodeIsStillRecognised() {
        let line = "func work(_ x: Int) -> Int { return x * 2 }\n"
        let code = String(repeating: line, count: (ContentClassifier.maxScanBytes / line.utf8.count) + 50)
        #expect(code.utf8.count > ContentClassifier.maxScanBytes)
        #expect(ContentClassifier.classify(code) == .code)
    }
}

// MARK: - Settings import review

@Suite struct ImportReviewTests {
    @Test func flagsOnlyNewQuickActions() {
        var current = Preferences()
        current.quickActions = [QuickAction(title: "Build", symbol: "hammer", kind: .shell, value: "make")]

        var imported = Preferences()
        imported.quickActions = [
            QuickAction(title: "Renamed build", symbol: "bolt", kind: .shell, value: "make"), // same command
            QuickAction(title: "Wipe", symbol: "trash", kind: .shell, value: "rm -rf ~/Documents"),
        ]
        let review = current.quickActionsNeedingReview(in: imported)
        #expect(review.map(\.value) == ["rm -rf ~/Documents"])
        #expect(current.quickActionsNeedingReview(in: current).isEmpty)
    }

    @Test func importSizeLimitIsReasonable() {
        #expect(Preferences.maxImportBytes >= 64 * 1024)
        #expect(Preferences.maxImportBytes <= 8 * 1_048_576)
    }
}

// MARK: - Command line parsing

@Suite struct CommandLineArgumentsTests {
    @Test func parsesOptionsFlagsAndPositionals() {
        let args = CommandLineArguments(["notify", "Build done", "--body", "all green", "-s", "success",
                                         "--sound=Glass", "--sticky", "-5"],
                                        booleanFlags: ["sticky"], aliases: ["s": "style"])
        #expect(args.positional == ["notify", "Build done", "-5"])
        #expect(args.options == ["body": "all green", "style": "success", "sound": "Glass"])
        #expect(args.flags == ["sticky"])
        #expect(args.passthrough.isEmpty)
    }

    @Test func passthroughAfterDoubleDash() {
        let args = CommandLineArguments(["run", "--label", "tests", "--", "npm", "test", "--watch"])
        #expect(args.positional == ["run"])
        #expect(args.options["label"] == "tests")
        #expect(args.passthrough == ["npm", "test", "--watch"])
    }

    @Test func trailingValueOptionBecomesAFlag() {
        let args = CommandLineArguments(["status", "--json"])
        #expect(args.flags == ["json"])
        #expect(args.options.isEmpty)
    }
}

// MARK: - Repairing hooks after the app moves

@Suite struct HookExecutableTests {
    @Test func readsTheExecutableBackFromAHookCommand() {
        for path in ["/usr/local/bin/skydock", "/Applications/My Apps/SkyDock.app/Contents/MacOS/skydock",
                     "/Users/o'neil/bin/skydock"] {
            let command = HookInstaller.hookCommand(cliPath: path, agent: .claude)
            #expect(HookInstaller.executable(ofHookCommand: command) == path, "\(command)")
        }
        #expect(HookInstaller.executable(ofHookCommand: "echo hi") == nil)
    }

    @Test func findsTheInstalledHook() throws {
        let path = "/Applications/SkyDock.app/Contents/MacOS/skydock"
        let installed = HookInstaller.install(into: .object([]),
                                              command: HookInstaller.hookCommand(cliPath: path, agent: .claude),
                                              events: HookInstaller.claudeEvents, agent: .claude)
        #expect(HookInstaller.installedHookExecutable(in: installed, events: HookInstaller.claudeEvents) == path)
        #expect(HookInstaller.installedHookExecutable(in: .object([]), events: HookInstaller.claudeEvents) == nil)
    }

    @Test func findsTheCodexNotifyProgram() throws {
        let path = #"/Users/me/My "Apps"/skydock"#
        guard case let .updated(config) = HookInstaller.installCodex(config: "model = \"o3\"\n", cliPath: path) else {
            Issue.record("expected an update")
            return
        }
        #expect(HookInstaller.installedCodexExecutable(config: config) == path)
        #expect(HookInstaller.installedCodexExecutable(config: "notify = [\"/usr/bin/other\"]\n") == nil)
    }
}
