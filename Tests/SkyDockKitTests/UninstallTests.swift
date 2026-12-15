import Foundation
import Testing
@testable import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Every test gets a fresh, empty home folder (each `@Test` runs on a new suite instance).
@Suite final class UninstallTests {
    let id = "app.skydock.SkyDock"
    private let home: String
    private let fm = FileManager.default

    init() throws {
        let path = NSTemporaryDirectory() + "skydock-uninstall-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        home = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    deinit {
        try? FileManager.default.removeItem(atPath: home)
    }

    private func write(_ text: String, _ relative: String, permissions: Int? = nil) throws {
        let path = home + "/" + relative
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        if let permissions { try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: path) }
    }

    private func read(_ relative: String) -> String? {
        try? String(contentsOfFile: home + "/" + relative, encoding: .utf8)
    }

    private func exists(_ relative: String) -> Bool {
        fm.fileExists(atPath: home + "/" + relative)
    }

    // MARK: Safety

    @Test func onlySkyDockLocationsAreDeletable() {
        let lib = home + "/Library"
        for path in [
            lib + "/Application Support/SkyDock",
            lib + "/Preferences/\(id).plist",
            lib + "/Caches/\(id)",
            lib + "/HTTPStorages/\(id)",
            lib + "/HTTPStorages/\(id).binarycookies",
            lib + "/Saved Application State/\(id).savedState",
            lib + "/WebKit/\(id)",
            lib + "/Logs/DiagnosticReports/SkyDock-2026-12-09-101500.ips",
            lib + "/Logs/DiagnosticReports/SkyDock_2026-12-09.cpu_resource.diag",
            home + "/.claude/settings.json.skydock-backup",
            home + "/dotfiles/codex/config.toml.skydock-backup",
            home + "/.skydock",
        ] {
            #expect(Uninstaller.isSafeToDelete(path, home: home, bundleIdentifier: id), "\(path)")
        }
        for path in [
            home, home + "/", lib, lib + "/Application Support", lib + "/Preferences", lib + "/Caches",
            lib + "/Application Support/SkyDock/", lib + "/Application Support/SkyDock/../Other",
            lib + "/Application Support/./SkyDock", lib + "//Application Support/SkyDock",
            lib + "/Application Support/Other", lib + "/Preferences/com.apple.finder.plist",
            lib + "/Caches/\(id)/../com.apple.Safari", lib + "/Logs/DiagnosticReports",
            lib + "/Logs/DiagnosticReports/SkyDockHelper-1.ips", lib + "/Logs/DiagnosticReports/Safari-1.ips",
            home + "/.skydock-backup", home + "/.zshrc", home + "/.claude/settings.json",
            "/tmp/settings.json.skydock-backup", "/", "",
            "/Applications/SkyDock.app",
            home + "/.skydock/", home + "/.skydock/worktrees", home + "/.skydock/../.ssh",
        ] {
            #expect(!Uninstaller.isSafeToDelete(path, home: home, bundleIdentifier: id), "\(path)")
        }
        // A broken home or bundle identifier refuses everything.
        #expect(!Uninstaller.isSafeToDelete("/Library/Application Support/SkyDock", home: "", bundleIdentifier: id))
        #expect(!Uninstaller.isSafeToDelete("/Library/Application Support/SkyDock", home: "/", bundleIdentifier: id))
        #expect(!Uninstaller.isSafeToDelete(lib + "/Caches/", home: home, bundleIdentifier: ""))
        #expect(!Uninstaller.isSafeToDelete(lib + "/Caches/a/b", home: home, bundleIdentifier: "a/b"))
    }

    @Test func cleanupCommandRefusesUnsafePaths() throws {
        let safe = home + "/Library/Caches/\(id)"
        let command = try Uninstaller.cleanupCommand(waitingFor: 42, bundleIdentifier: id, home: home,
                                                     reopening: nil, deleting: [safe])
        #expect(Array(command.prefix(2)) == ["/bin/sh", "-c"])
        #expect(Array(command.suffix(7)) == ["42", id, "", home, "/usr/bin/defaults", "/usr/bin/open", safe])
        #expect(throws: Uninstaller.CleanupError.unsafePath(home + "/Library")) {
            try Uninstaller.cleanupCommand(waitingFor: 42, bundleIdentifier: id, home: home,
                                           reopening: nil, deleting: [safe, home + "/Library"])
        }
    }

    // MARK: Shell setup lines

    @Test func shellSetupLinesAreRecognized() {
        for line in [
            #"eval "$(skydock shell-init zsh)""#,
            #"  eval "$(/usr/local/bin/skydock shell-init bash)"   # ~/.bashrc"#,
            #"eval "$('/Users/Jane Doe/.local/bin/skydock' shell-init zsh)";"#,
            #"eval "$(/Applications/SkyDock.app/Contents/Helpers/skydock shell-init)""#,
            #"source <(skydock shell-init bash)"#,
            #"/usr/local/bin/skydock shell-init fish | source"#,
            #"skydock   shell-init fish  |  source  # SkyDock"#,
            #"# eval "$(skydock shell-init zsh)""#,
        ] {
            #expect(Uninstaller.isShellSetupLine(line), "\(line)")
        }
        for line in [
            #"[ -x /usr/local/bin/skydock ] && eval "$(skydock shell-init zsh)""#,
            #"eval "$(skydock shell-init zsh; rm -rf ~)""#,
            #"eval "$(skydock shell-init zsh)" && export FOO=1"#,
            #"eval "$(notskydock shell-init zsh)""#,
            #"eval "$(skydock shell-init powershell)""#,
            #"eval "$(skydock shell-init zsh extra)""#,
            #"alias sd='skydock shell-init'"#,
        ] {
            #expect(!Uninstaller.isShellSetupLine(line), "\(line)")
        }
    }

    @Test func removingShellSetupKeepsEverythingElse() {
        let text = """
        export PATH="$HOME/bin:$PATH"
        eval "$(skydock shell-init zsh)"   # ~/.zshrc
        [ -x /usr/local/bin/skydock ] && eval "$(skydock shell-init zsh)"
        alias gs='git status'

        """
        let result = Uninstaller.removingShellSetup(from: text)
        #expect(result.text == """
        export PATH="$HOME/bin:$PATH"
        [ -x /usr/local/bin/skydock ] && eval "$(skydock shell-init zsh)"
        alias gs='git status'

        """)
        #expect(result.removed == [#"eval "$(skydock shell-init zsh)"   # ~/.zshrc"#])
        #expect(result.kept == [#"[ -x /usr/local/bin/skydock ] && eval "$(skydock shell-init zsh)""#])

        let untouched = "export A=1\nalias ll='ls -l'"
        #expect(Uninstaller.removingShellSetup(from: untouched).text == untouched)
    }

    // MARK: Agent hooks

    @Test func removingHooksRestoresAgentConfigs() throws {
        let original = """
        {
          "model": "opus",
          "hooks": {
            "Stop": [
              { "hooks": [ { "type": "command", "command": "afplay done.aiff" } ] }
            ]
          }
        }
        """
        let installedText = """
        {
          "model": "opus",
          "hooks": {
            "Stop": [
              { "hooks": [ { "type": "command", "command": "afplay done.aiff" } ] },
              { "hooks": [ { "type": "command", "command": "/usr/local/bin/skydock agent-hook claude", "timeout": 5 } ] }
            ],
            "SessionStart": [
              { "hooks": [ { "type": "command", "command": "/usr/local/bin/skydock agent-hook claude", "timeout": 5 } ] }
            ]
          }
        }
        """
        let cleaned = try #require(Uninstaller.removingHooks(from: installedText, agent: .claude))
        #expect(try JSONParser.parse(cleaned) == JSONParser.parse(original))
        #expect(!cleaned.contains("agent-hook"))
        #expect(cleaned.contains("afplay done.aiff"))

        #expect(Uninstaller.removingHooks(from: original, agent: .claude) == nil, "no SkyDock hooks: nothing to change")
        #expect(Uninstaller.removingHooks(from: "{ not json", agent: .claude) == nil)
        #expect(Uninstaller.removingHooks(from: "", agent: .gemini) == nil)

        let codex = "model = \"o3\"\nnotify = [\"/usr/local/bin/skydock\", \"agent-hook\", \"codex\"]\n\n[tui]\nx = 1\n"
        #expect(Uninstaller.removingHooks(from: codex, agent: .codex) == "model = \"o3\"\n\n[tui]\nx = 1\n")
        #expect(Uninstaller.removingHooks(from: "notify = [\"my-script\"]\n", agent: .codex) == nil)
    }

    @Test func agentConfigsFollowEnvironmentOverrides() {
        let configs = Uninstaller.agentConfigs(home: "/Users/me", environment: ["CLAUDE_CONFIG_DIR": "/cfg/claude", "CODEX_HOME": ""])
        #expect(configs.map(\.path) == ["/cfg/claude/settings.json", "/Users/me/.codex/config.toml", "/Users/me/.gemini/settings.json"])
        #expect(configs[0].backupPath == "/cfg/claude/settings.json.skydock-backup")
    }

    /// What the app does when it starts: takes out what SkyDock 2.0 added, once, and keeps the rest.
    @Test func launchRemovesOldHooksOnce() throws {
        try write(#"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/skydock agent-hook claude","timeout":5}]}]}}"#,
                  ".claude/settings.json", permissions: 0o600)
        try write("notify = [\"/usr/local/bin/skydock\", \"agent-hook\", \"codex\", \"--then\", \"say\", \"done\"]\n", ".codex/config.toml")
        try write(#"{"theme":"dark"}"#, ".gemini/settings.json")
        let first = Uninstaller.removeLegacyAgentHooks(home: home, environment: [:])
        #expect(first.removed.map(\.agent) == [.claude, .codex] && first.failures.isEmpty)
        let claude = try String(contentsOfFile: home + "/.claude/settings.json", encoding: .utf8)
        #expect(!claude.contains("agent-hook") && claude.contains("opus"))
        #expect(try String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8) == "notify = [\"say\", \"done\"]\n")
        #expect(try String(contentsOfFile: home + "/.gemini/settings.json", encoding: .utf8) == #"{"theme":"dark"}"#)
        #expect((try fm.attributesOfItem(atPath: home + "/.claude/settings.json")[.posixPermissions] as? Int) == 0o600)
        #expect(Uninstaller.removeLegacyAgentHooks(home: home, environment: [:]).removed.isEmpty)
    }

    // MARK: End to end

    /// Builds a home folder the way a well-used SkyDock install leaves it, plus neighbors that
    /// must survive, then runs the same steps the app runs.
    @Test func scanEditAndCleanUpAFakeHome() throws {
        // SkyDock's data.
        try write(#"{"items":[]}"#, "Library/Application Support/SkyDock/clipboard.json")
        try write("png", "Library/Application Support/SkyDock/ClipboardImages/1.png")
        try write("plist", "Library/Preferences/\(id).plist")
        try write("cache", "Library/Caches/\(id)/Cache.db")
        try write("c", "Library/HTTPStorages/\(id).binarycookies")
        try write("s", "Library/Saved Application State/\(id).savedState/windows.plist")
        try write("crash", "Library/Logs/DiagnosticReports/SkyDock-2026-12-09-101500.ips")
        try write("db", ".skydock/skydock.db")
        // Neighbors.
        try write("keep", "Library/Application Support/Other/data.json")
        try write("keep", "Library/Preferences/com.example.other.plist")
        try write("keep", "Library/Caches/com.example.other/Cache.db")
        try write("keep", "Library/Logs/DiagnosticReports/Safari-2026-12-09.ips")

        // Claude Code settings with SkyDock's hooks next to the person's own hook, and the backup.
        let claude = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
        try write(claude, ".claude/settings.json.skydock-backup")
        let withHooks = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]},"#
            + #"{"hooks":[{"type":"command","command":"/usr/local/bin/skydock agent-hook claude","timeout":5}]}]}}"#
        try write(withHooks + "\n", ".claude/settings.json", permissions: 0o600)
        try write("model = \"o3\"\nnotify = [\"/usr/local/bin/skydock\", \"agent-hook\", \"codex\"]\n", ".codex/config.toml")
        try write(#"{"theme":"dark"}"#, ".gemini/settings.json")

        // ~/.zshrc is a dotfile manager's symlink; ~/.bashrc has a guarded line we must not touch.
        try write("export A=1\neval \"$(skydock shell-init zsh)\"\nalias x=y\n", "dotfiles/zshrc", permissions: 0o640)
        try fm.createSymbolicLink(atPath: home + "/.zshrc", withDestinationPath: home + "/dotfiles/zshrc")
        try write("[ -x ~/bin/skydock ] && eval \"$(skydock shell-init bash)\"\n", ".bashrc")

        // Links: ours (dangling is fine) and someone else's.
        try fm.createDirectory(atPath: home + "/bin", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/bin/skydock", withDestinationPath: "/Applications/SkyDock.app/Contents/Helpers/skydock")
        try fm.createSymbolicLink(atPath: home + "/bin/other", withDestinationPath: "/usr/bin/true")

        let inventory = Uninstaller.scan(home: home, environment: [:], bundleIdentifier: id,
                                         linkCandidates: [home + "/bin/skydock", home + "/bin/other", home + "/bin/missing"])
        #expect(Set(inventory.data.map(\.kind)) == [.appData, .preferences, .caches, .networkStorage, .windowState, .crashReports,
                                                     .agentBackups, .agentHub])
        #expect(inventory.data.count == 8)
        #expect((inventory.data.first { $0.kind == .appData }?.bytes) == Int64(#"{"items":[]}"#.utf8.count + 3))
        #expect(inventory.agentHooks.map(\.agent) == [.claude, .codex])
        #expect(inventory.shellSetup.map(\.path) == [home + "/.zshrc", home + "/.bashrc"])
        #expect(inventory.shellSetup[0].lines == [#"eval "$(skydock shell-init zsh)""#])
        #expect(inventory.shellSetup[1].lines == [])
        #expect(inventory.shellSetup[1].otherMentions.count == 1)
        #expect(inventory.commandLineLinks == [home + "/bin/skydock"])

        // Phase 1: edit config files in place.
        #expect(Uninstaller.removeAgentHooks(inventory.agentHooks).isEmpty)
        #expect(Uninstaller.removeShellSetup(inventory.shellSetup).isEmpty)
        #expect(try JSONParser.parse(read(".claude/settings.json") ?? "") == JSONParser.parse(claude))
        #expect(((try fm.attributesOfItem(atPath: home + "/.claude/settings.json"))[.posixPermissions] as? Int) == 0o600)
        #expect(read(".codex/config.toml") == "model = \"o3\"\n")
        #expect(read(".gemini/settings.json") == #"{"theme":"dark"}"#)
        #expect(try fm.destinationOfSymbolicLink(atPath: home + "/.zshrc") == (home + "/dotfiles/zshrc"), "the link survives")
        #expect(read("dotfiles/zshrc") == "export A=1\nalias x=y\n")
        #expect(((try fm.attributesOfItem(atPath: home + "/dotfiles/zshrc"))[.posixPermissions] as? Int) == 0o640)
        #expect(read(".bashrc") == "[ -x ~/bin/skydock ] && eval \"$(skydock shell-init bash)\"\n")

        // Phase 2: the detached cleanup waits for "the app" (a short sleep), then deletes.
        // The stand-in tools log their calls; the real ones are named by full path.
        let fakeBin = home + "/fakebin"
        try fm.createDirectory(atPath: fakeBin, withIntermediateDirectories: true)
        let log = home + "/calls.log"
        for tool in ["defaults", "open"] {
            try write("#!/bin/sh\necho \"\(tool) $*\" >> '\(log)'\n", "fakebin/\(tool)", permissions: 0o755)
        }
        let app = try DetachedProcess.spawn(["/bin/sleep", "0.4"])
        let reopen = home + "/Applications/SkyDock.app"
        try fm.createDirectory(atPath: reopen, withIntermediateDirectories: true)
        let command = try Uninstaller.cleanupCommand(waitingFor: app, bundleIdentifier: id, home: home,
                                                     reopening: reopen, deleting: inventory.pathsToDelete,
                                                     tools: .init(defaults: fakeBin + "/defaults", open: fakeBin + "/open"))
        let cleanup = try DetachedProcess.spawn(command, environment: Uninstaller.cleanupEnvironment(home: home, user: nil))

        // Nothing is deleted while the app is still running.
        usleep(150_000)
        #expect(exists("Library/Application Support/SkyDock/clipboard.json"))

        var status: Int32 = 0
        waitpid(app, &status, 0)
        waitpid(cleanup, &status, 0)

        for path in inventory.pathsToDelete {
            #expect(!fm.fileExists(atPath: path), "\(path)")
        }
        for kept in ["Library/Application Support/Other/data.json", "Library/Preferences/com.example.other.plist",
                     "Library/Caches/com.example.other/Cache.db", "Library/Logs/DiagnosticReports/Safari-2026-12-09.ips",
                     ".claude/settings.json", ".codex/config.toml", ".gemini/settings.json", "dotfiles/zshrc", ".bashrc"] {
            #expect(exists(kept), "\(kept)")
        }
        #expect(exists("Library/Application Support"), "parent folders stay")
        let calls = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        #expect(calls == "defaults delete \(id)\ndefaults delete \(id)\nopen \(reopen)\n")
    }

    // MARK: Detached process

    @Test func detachedProcessRunsInItsOwnSession() throws {
        let out = home + "/session.txt"
        #if os(Linux)
        // Fields 5 and 6 of /proc/<pid>/stat are the process group and session.
        let script = "read -r pid comm state ppid pgrp session rest < /proc/$$/stat; echo \"$$ $pgrp $session\" > '\(out)'"
        #else
        let script = "echo \"$$ $(ps -o pgid= -p $$ | tr -d ' ') $$\" > '\(out)'"
        #endif
        let pid = try DetachedProcess.spawn(["/bin/sh", "-c", script])
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let fields = ((try? String(contentsOfFile: out, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace)
        #expect(fields.count == 3)
        #expect(fields.first.map(String.init) == String(pid))
        #expect(Set(fields) == [Substring(String(pid))], "leads its own process group and session")
    }

    @Test func backupsOutsideHomeAreNotListed() throws {
        let outside = NSTemporaryDirectory() + "skydock-outside-\(UUID().uuidString)"
        try fm.createDirectory(atPath: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: outside) }
        try Data("{}".utf8).write(to: URL(fileURLWithPath: outside + "/settings.json.skydock-backup"))
        try write("{}", ".gemini/settings.json.skydock-backup")
        let inventory = Uninstaller.scan(home: home, environment: ["CLAUDE_CONFIG_DIR": outside], bundleIdentifier: id,
                                         linkCandidates: [])
        #expect(inventory.data.map(\.path) == [home + "/.gemini/settings.json.skydock-backup"])
        #expect(throws: Never.self) { try Uninstaller.cleanupCommand(waitingFor: 1, bundleIdentifier: id, home: home,
                                                        reopening: nil, deleting: inventory.pathsToDelete) }
    }

    // MARK: Cleanup hardening

    /// Runs the cleanup script to the end for an app that has already quit. A bundle identifier
    /// no real app uses keeps `defaults delete` harmless on a developer's Mac.
    private func runCleanup(deleting paths: [String], home cleanupHome: String? = nil,
                            environment: [String: String]? = nil, check: (() throws -> Void)? = nil) throws {
        let quitApp = try DetachedProcess.spawn(["/bin/sh", "-c", "exit 0"])
        var status: Int32 = 0
        waitpid(quitApp, &status, 0)
        let home = cleanupHome ?? self.home
        let command = try Uninstaller.cleanupCommand(waitingFor: quitApp, bundleIdentifier: testID, home: home,
                                                     reopening: nil, deleting: paths)
        try check?()
        let cleanup = try DetachedProcess.spawn(command, environment: environment ?? Uninstaller.cleanupEnvironment(home: home, user: nil))
        waitpid(cleanup, &status, 0)
    }

    private let testID = "app.skydock.tests.\(UUID().uuidString.prefix(8).lowercased())"

    @Test func cleanupEnvironmentIsMinimal() {
        let environment = Uninstaller.cleanupEnvironment(home: "/Users/me", user: "me")
        #expect(environment == ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/me", "USER": "me", "LOGNAME": "me"])
        #expect(Uninstaller.cleanupEnvironment(home: "/Users/me", user: nil).keys.sorted() == ["HOME", "PATH"])
    }

    @Test func cleanupIgnoresLookalikeToolsEarlierInPath() throws {
        // Even if the cleanup inherited a PATH that starts with a folder holding its own `rm`,
        // `sleep` and `defaults`, the script uses the system's.
        let fakeBin = home + "/fakebin"
        let log = home + "/calls.log"
        for tool in ["rm", "sleep", "defaults", "open", "kill"] {
            try write("#!/bin/sh\necho \"\(tool) $*\" >> '\(log)'\n", "fakebin/\(tool)", permissions: 0o755)
        }
        try write("{}", "Library/Application Support/SkyDock/clipboard.json")
        let hostile = ["PATH": fakeBin + ":/usr/bin:/bin", "HOME": home]
        try runCleanup(deleting: [home + "/Library/Application Support/SkyDock"], environment: hostile)
        #expect(!exists("Library/Application Support/SkyDock"))
        #expect(read("calls.log") == nil, "no stand-in tool ran")
        #expect(Uninstaller.cleanupScript.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin\n"))
        #expect(!Uninstaller.cleanupScript.contains("$PATH"), "PATH is replaced, not extended")
    }

    @Test func pathsThroughASymlinkedFolderAreRefused() throws {
        let outside = NSTemporaryDirectory() + "skydock-outside-\(UUID().uuidString)"
        try fm.createDirectory(atPath: outside + "/\(testID)", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: outside) }
        try fm.createDirectory(atPath: home + "/Library", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/Library/Caches", withDestinationPath: outside)
        let target = home + "/Library/Caches/\(testID)"

        #expect(Uninstaller.isSafeToDelete(target, home: home, bundleIdentifier: testID), "the text alone looks fine")
        #expect(Uninstaller.passesThroughSymlink(target, home: home))
        #expect(!Uninstaller.dataLocations(home: home, bundleIdentifier: testID, agentConfigs: []).contains { $0.path == target })
        #expect(throws: Uninstaller.CleanupError.unsafePath(target)) {
            try Uninstaller.cleanupCommand(waitingFor: 1, bundleIdentifier: self.testID, home: self.home, reopening: nil, deleting: [target])
        }
        #expect(fm.fileExists(atPath: outside + "/\(testID)"))
    }

    @Test func aLinkItselfIsDeletedButNotWhatItPointsTo() throws {
        let outside = NSTemporaryDirectory() + "skydock-outside-\(UUID().uuidString)"
        try fm.createDirectory(atPath: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: outside) }
        try Data("keep".utf8).write(to: URL(fileURLWithPath: outside + "/keep.txt"))
        try fm.createDirectory(atPath: home + "/Library/Caches", withIntermediateDirectories: true)
        let link = home + "/Library/Caches/\(testID)"
        try fm.createSymbolicLink(atPath: link, withDestinationPath: outside)
        #expect(!Uninstaller.passesThroughSymlink(link, home: home))
        try runCleanup(deleting: [link])
        #expect((try? fm.destinationOfSymbolicLink(atPath: link)) == nil, "the link is gone")
        #expect(fm.fileExists(atPath: outside + "/keep.txt"), "its target is untouched")
    }

    @Test func cleanupChecksAgainJustBeforeDeleting() throws {
        // The folder is real when the app checks, then replaced by a link before the cleanup runs.
        let outside = NSTemporaryDirectory() + "skydock-outside-\(UUID().uuidString)"
        try fm.createDirectory(atPath: outside + "/\(testID)", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: outside) }
        try Data("keep".utf8).write(to: URL(fileURLWithPath: outside + "/\(testID)/keep.txt"))
        try write("cache", "Library/Caches/\(testID)/Cache.db")
        try runCleanup(deleting: [home + "/Library/Caches/\(testID)"]) {
            try self.fm.removeItem(atPath: self.home + "/Library/Caches")
            try self.fm.createSymbolicLink(atPath: self.home + "/Library/Caches", withDestinationPath: outside)
        }
        #expect(fm.fileExists(atPath: outside + "/\(testID)/keep.txt"), "nothing outside the home folder is deleted")
    }

    @Test func deletesPathsWithSpacesAndUnicode() throws {
        let unicodeHome = home + "/Ünïcødé hôme 名前"
        let data = unicodeHome + "/Library/Application Support/SkyDock"
        try fm.createDirectory(atPath: data + "/ClipboardImages", withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: data + "/clipboard.json"))
        try runCleanup(deleting: [data], home: unicodeHome)
        #expect(!fm.fileExists(atPath: data))
        #expect(fm.fileExists(atPath: unicodeHome + "/Library/Application Support"))
    }

    @Test func lookalikePathsAreRefused() {
        let lib = home + "/Library"
        for path in [lib + "/Caches/\(id).evil", lib + "/Caches/\(id)-old", lib + "/Application Support/SkyDockOld",
                     lib + "/Application Support/SkyDock/../Other", lib + "/Application Support/SkyDock/clipboard.json",
                     "Library/Caches/\(id)", home + "/../" + id] {
            #expect(!Uninstaller.isSafeToDelete(path, home: home, bundleIdentifier: id), "\(path)")
        }
    }

    @Test func uninstallIsNotReachableFromURLs() {
        #expect(IPCCommand.all.contains(IPCCommand.uninstall))
        for url in ["skydock://uninstall", "skydock://uninstall?mode=erase", "skydock://erase"] {
            #expect(URLCommand.request(from: URL(string: url)!) == nil, "\(url)")
        }
    }

    @Test func presentationHelpers() {
        #expect(Uninstaller.abbreviatingHome("/Users/me/.zshrc", home: "/Users/me") == "~/.zshrc")
        #expect(Uninstaller.abbreviatingHome("/Users/me", home: "/Users/me") == "~")
        #expect(Uninstaller.abbreviatingHome("/Users/meg/.zshrc", home: "/Users/me") == "/Users/meg/.zshrc")
        #expect(Uninstaller.abbreviatingHome("/usr/local/bin/skydock", home: "/Users/me") == "/usr/local/bin/skydock")
        #expect(Set(Uninstaller.DataLocation.Kind.allCases.map(\.title)).count == 9)
    }
}
