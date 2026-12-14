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
        #expect(Array(command.suffix(4)) == ["42", id, "", safe])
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
        let command = HookInstaller.hookCommand(cliPath: "/usr/local/bin/skydock", agent: .claude)
        let installed = HookInstaller.install(into: try JSONParser.parse(original), command: command,
                                              events: HookInstaller.claudeEvents, agent: .claude)
        let installedText = JSONFormatter.string(from: installed)
        let cleaned = try #require(Uninstaller.removingHooks(from: installedText, agent: .claude))
        #expect(try JSONParser.parse(cleaned) == JSONParser.parse(original))
        #expect(!cleaned.contains("agent-hook"))
        #expect(cleaned.contains("afplay done.aiff"))

        #expect(Uninstaller.removingHooks(from: original, agent: .claude) == nil, "no SkyDock hooks: nothing to change")
        #expect(Uninstaller.removingHooks(from: "{ not json", agent: .claude) == nil)
        #expect(Uninstaller.removingHooks(from: "", agent: .gemini) == nil)

        let codex = "model = \"o3\"\n" + HookInstaller.codexNotifyLine(cliPath: "/usr/local/bin/skydock") + "\n\n[tui]\nx = 1\n"
        #expect(Uninstaller.removingHooks(from: codex, agent: .codex) == "model = \"o3\"\n\n[tui]\nx = 1\n")
        #expect(Uninstaller.removingHooks(from: "notify = [\"my-script\"]\n", agent: .codex) == nil)
    }

    @Test func agentConfigsFollowEnvironmentOverrides() {
        let configs = Uninstaller.agentConfigs(home: "/Users/me", environment: ["CLAUDE_CONFIG_DIR": "/cfg/claude", "CODEX_HOME": ""])
        #expect(configs.map(\.path) == ["/cfg/claude/settings.json", "/Users/me/.codex/config.toml", "/Users/me/.gemini/settings.json"])
        #expect(configs[0].backupPath == "/cfg/claude/settings.json.skydock-backup")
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
        // Neighbors.
        try write("keep", "Library/Application Support/Other/data.json")
        try write("keep", "Library/Preferences/com.example.other.plist")
        try write("keep", "Library/Caches/com.example.other/Cache.db")
        try write("keep", "Library/Logs/DiagnosticReports/Safari-2026-12-09.ips")

        // Claude Code settings with SkyDock's hooks next to the person's own hook, and the backup.
        let claude = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
        try write(claude, ".claude/settings.json.skydock-backup")
        let withHooks = HookInstaller.install(into: try JSONParser.parse(claude),
                                              command: HookInstaller.hookCommand(cliPath: "/usr/local/bin/skydock", agent: .claude),
                                              events: HookInstaller.claudeEvents, agent: .claude)
        try write(JSONFormatter.string(from: withHooks) + "\n", ".claude/settings.json", permissions: 0o600)
        try write("model = \"o3\"\n" + HookInstaller.codexNotifyLine(cliPath: "/usr/local/bin/skydock") + "\n", ".codex/config.toml")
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
        #expect(Set(inventory.data.map(\.kind)) == [.appData, .preferences, .caches, .networkStorage, .windowState, .crashReports, .agentBackups])
        #expect(inventory.data.count == 7)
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
                                                     reopening: reopen, deleting: inventory.pathsToDelete)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = fakeBin + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        let cleanup = try DetachedProcess.spawn(command, environment: environment)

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
        #expect(Uninstaller.DataLocation.Kind.allCases.map(\.title).count == 8)
    }
}
