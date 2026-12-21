import AppKit
import Security
import ServiceManagement
import SkyDockKit

/// Removes SkyDock from this Mac, or erases everything it stored and starts it fresh.
///
/// While the app runs it undoes what it added (Open at Login, the agent service, the `skydock`
/// link, coding-agent hooks, shell setup lines, privacy permissions) and, when uninstalling,
/// moves itself to the Trash. Then a detached cleanup waits for the app to quit and deletes its data, so nothing it
/// saves on the way out survives. See `Uninstaller` for the parts that run anywhere.
final class UninstallService: ObservableObject {
    enum Mode: String, Identifiable {
        case uninstall, erase
        var id: String { rawValue }
    }

    enum Step: String, CaseIterable, Identifiable {
        case loginItem, agentService, commandLine, agentHooks, shellSetup, permissions, trash, data
        var id: String { rawValue }

        func title(for mode: Mode) -> String {
            switch self {
            case .loginItem: return "Turn off Open at Login"
            case .agentService: return "Stop the agent service and remove its keys"
            case .commandLine: return "Remove the skydock command"
            case .agentHooks: return "Remove coding-agent hooks"
            case .shellSetup: return "Remove shell setup lines"
            case .permissions: return "Reset privacy permissions"
            case .trash: return "Move SkyDock to the Trash"
            case .data: return mode == .erase ? "Erase data and restart" : "Delete data after quitting"
            }
        }

        static func all(for mode: Mode) -> [Step] {
            mode == .erase ? allCases.filter { $0 != .trash } : allCases
        }
    }

    enum StepState: Equatable {
        case waiting, running, done
        /// There was nothing of this kind to remove.
        case skipped
        /// Finished as far as SkyDock could; the message says what's left for the person to do.
        case attention(String)
    }

    enum Phase: Equatable {
        /// Showing what will be removed.
        case idle
        case running
        /// Some steps need attention; waiting for the person to quit.
        case review
        /// The cleanup has started and the app is quitting.
        case finishing
    }

    @Published private(set) var inventory = Uninstaller.Inventory()
    @Published private(set) var loginItemEnabled = false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var mode: Mode = .uninstall
    @Published private(set) var states: [Step: StepState] = [:]
    /// Set by `skydock uninstall`; the Storage page answers it by showing the confirmation.
    @Published var pendingRequest: Mode?

    /// True once removal has started, so quitting doesn't save anything back to disk.
    private(set) var isRemoving = false

    private(set) var home = NSHomeDirectory()
    let bundleIdentifier = Bundle.main.bundleIdentifier ?? SkyDockInfo.bundleIdentifier
    private let queue = DispatchQueue(label: "app.skydock.uninstall", qos: .userInitiated)
    private var isDemo = false

    // MARK: Inventory

    func refresh() {
        guard !isDemo, phase == .idle else { return }
        let home = self.home, id = self.bundleIdentifier
        queue.async { [weak self] in
            let inventory = Uninstaller.scan(home: home, environment: ProcessInfo.processInfo.environment, bundleIdentifier: id)
            let login = UninstallRunner.isLoginItemEnabled
            DispatchQueue.main.async {
                guard let self, self.phase == .idle else { return }
                self.inventory = inventory
                self.loginItemEnabled = login
            }
        }
    }

    /// Why the app can't move itself to the Trash, if it can't.
    var trashBlocker: String? { isDemo ? nil : UninstallRunner.trashBlocker(for: Bundle.main.bundleURL) }

    /// The folder the app runs from, for example `/Applications`.
    var appLocation: String {
        isDemo ? "/Applications" : Uninstaller.abbreviatingHome(Bundle.main.bundleURL.deletingLastPathComponent().path, home: home)
    }

    // MARK: Running

    /// Runs on the main thread before any step, so nothing in the app (such as the agent hub
    /// reconnecting) starts again what the steps are removing.
    var willStart: (() -> Void)?

    func start(_ mode: Mode) {
        guard phase == .idle else { return }
        willStart?()
        self.mode = mode
        isRemoving = true
        phase = .running
        states = Dictionary(uniqueKeysWithValues: Step.all(for: mode).map { ($0, StepState.waiting) })
        var runner = UninstallRunner(mode: mode, home: home, bundleIdentifier: bundleIdentifier, appURL: Bundle.main.bundleURL)
        runner.report = { [weak self] step, state in
            DispatchQueue.main.async { self?.states[step] = state }
        }
        runner.administrator = { command in
            var message: String?
            DispatchQueue.main.sync { message = UninstallRunner.runAsAdministrator(command) }
            return message
        }
        queue.async { [weak self] in
            runner.run()
            DispatchQueue.main.async {
                guard let self else { return }
                let needsAttention = self.states.values.contains { if case .attention = $0 { return true } else { return false } }
                if needsAttention {
                    self.phase = .review
                } else {
                    // Let the last checkmark land before the window goes away.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.finish() }
                }
            }
        }
    }

    /// Starts the cleanup that runs after the app has quit, then quits (or, when erasing, restarts).
    func finish() {
        guard phase == .running || phase == .review else { return }
        phase = .finishing
        states[.data] = .running
        let inventory = Uninstaller.scan(home: home, environment: ProcessInfo.processInfo.environment, bundleIdentifier: bundleIdentifier)
        do {
            try UninstallRunner.startCleanup(inventory: inventory, home: home, bundleIdentifier: bundleIdentifier,
                                             reopening: mode == .erase ? Bundle.main.bundlePath : nil)
            states[.data] = .done
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
        } catch {
            states[.data] = .attention(String(describing: error))
            phase = .review
            // Without the cleanup the data stays; quitting is still the right end state.
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { NSApp.terminate(nil) }
        }
    }

    // MARK: Demo data for snapshots

    func loadDemo(phase demoPhase: Phase = .idle, mode demoMode: Mode = .uninstall) {
        isDemo = true
        let home = "/Users/you"
        self.home = home
        let library = home + "/Library"
        inventory = Uninstaller.Inventory(
            data: [
                .init(kind: .appData, path: library + "/Application Support/SkyDock", bytes: 18_400_000),
                .init(kind: .preferences, path: library + "/Preferences/\(SkyDockInfo.bundleIdentifier).plist", bytes: 6_200),
                .init(kind: .caches, path: library + "/Caches/\(SkyDockInfo.bundleIdentifier)", bytes: 1_240_000),
                .init(kind: .windowState, path: library + "/Saved Application State/\(SkyDockInfo.bundleIdentifier).savedState", bytes: 9_800),
                .init(kind: .agentHub, path: home + "/.skydock", bytes: 868_000_000),
            ],
            agentHooks: [.init(agent: .claude, path: home + "/.claude/settings.json"),
                         .init(agent: .codex, path: home + "/.codex/config.toml")],
            shellSetup: [.init(path: home + "/.zshrc", lines: [#"eval "$(skydock shell-init zsh)""#], otherMentions: [])],
            commandLineLinks: ["/usr/local/bin/skydock"])
        loginItemEnabled = true
        mode = demoMode
        phase = demoPhase
        if demoPhase != .idle {
            states = [.loginItem: .done, .agentService: .done, .commandLine: .done, .agentHooks: .done, .shellSetup: .done,
                      .permissions: .attention("Remove SkyDock in System Settings → Privacy & Security → Accessibility."),
                      .trash: .done, .data: .waiting]
            if demoMode == .erase { states[.trash] = nil }
        }
    }
}

// MARK: - The steps

/// Runs the removal steps in order without any UI, reporting each step's state.
struct UninstallRunner {
    typealias Step = UninstallService.Step
    typealias StepState = UninstallService.StepState

    let mode: UninstallService.Mode
    let home: String
    let bundleIdentifier: String
    let appURL: URL
    var report: (Step, StepState) -> Void = { _, _ in }
    /// Runs a shell command as an administrator; returns nil on success or a message. Without
    /// it (for example from a script), steps that need one say what to run instead.
    var administrator: ((String) -> String?)?

    /// Runs every step but the final cleanup. Returns the app's new location in the Trash.
    @discardableResult
    func run() -> URL? {
        let inventory = Uninstaller.scan(home: home, environment: ProcessInfo.processInfo.environment, bundleIdentifier: bundleIdentifier)
        var privileged: [(step: Step, command: String)] = []

        step(.loginItem) {
            let service = SMAppService.mainApp
            guard Self.isLoginItemEnabled else { return .skipped }
            do {
                try service.unregister()
                return .done
            } catch {
                return .attention("Turn it off in System Settings → General → Login Items.")
            }
        }

        step(.agentService) {
            let registered = DaemonLauncher.registration == .enabled || DaemonLauncher.registration == .requiresApproval
            DaemonLauncher.unregister()
            let wasRunning = (try? DaemonConnection.oneShot(DaemonMethod.shutdown, [:], timeout: 3)) != nil
            // API keys and tokens the agent service saved in the Keychain.
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: SkyDockHome.keychainService]
            var removedKeys = false
            while SecItemDelete(query as CFDictionary) == errSecSuccess { removedKeys = true }
            return registered || wasRunning || removedKeys ? .done : .skipped
        }

        step(.commandLine) {
            guard !inventory.commandLineLinks.isEmpty else { return .skipped }
            let left = inventory.commandLineLinks.filter { (try? FileManager.default.removeItem(atPath: $0)) == nil }
            guard !left.isEmpty else { return .done }
            privileged.append((step: .commandLine, command: "rm -f -- " + left.map(Format.shellQuoted).joined(separator: " ")))
            return .running
        }

        step(.agentHooks) {
            guard !inventory.agentHooks.isEmpty else { return .skipped }
            let failures = Uninstaller.removeAgentHooks(inventory.agentHooks)
            guard failures.isEmpty else {
                return .attention("Couldn't edit " + failures.map { abbreviate($0.path) }.joined(separator: ", ")
                                  + ". Remove the lines that run skydock agent-hook.")
            }
            return .done
        }

        step(.shellSetup) {
            guard !inventory.shellSetup.isEmpty else { return .skipped }
            let failures = Uninstaller.removeShellSetup(inventory.shellSetup)
            if let failure = failures.first {
                return .attention("Couldn't edit \(abbreviate(failure.path)). Remove the skydock shell-init line yourself.")
            }
            if let setup = inventory.shellSetup.first(where: { !$0.otherMentions.isEmpty }), let line = setup.otherMentions.first {
                return .attention("SkyDock left this line in \(abbreviate(setup.path)) because it does more than load SkyDock: \(line)")
            }
            return .done
        }

        step(.permissions) {
            let result = Shell.run("/usr/bin/tccutil", ["reset", "All", bundleIdentifier], timeout: 15)
            return result.succeeded ? .done : .attention("Remove SkyDock in System Settings → Privacy & Security → Accessibility.")
        }

        var trashed: URL?
        var stage: String?
        if mode == .uninstall {
            step(.trash) {
                if let blocker = Self.trashBlocker(for: appURL) { return .attention(blocker) }
                var result: NSURL?
                do {
                    try FileManager.default.trashItem(at: appURL, resultingItemURL: &result)
                    trashed = result as URL?
                    return .done
                } catch {
                    // The app belongs to another user (often root, from an installer). An
                    // administrator hands it over; SkyDock then moves it to the Trash itself.
                    let staging = Self.stagingDirectory()
                    stage = staging
                    privileged.append((step: .trash, command: Self.handOverCommand(app: appURL, stage: staging, user: NSUserName())))
                    return .running
                }
            }
        }

        // One password prompt covers the rest: macOS keeps the authorization for a few minutes.
        for (step, command) in privileged {
            guard let administrator else {
                if step == .trash {
                    report(step, .attention("Needs an administrator. Drag SkyDock to the Trash in Finder and enter your password."))
                } else {
                    report(step, .attention("Needs an administrator. Run: sudo sh -c \(Format.shellQuoted(command))"))
                }
                continue
            }
            if let message = administrator(command) {
                report(step, .attention(message))
                // The move didn't happen (or the prompt was cancelled): the folder is empty or absent.
                if step == .trash, let stage { rmdir(stage) }
            } else if step == .trash, let stage {
                switch Self.trashHandedOver(app: appURL, stage: stage, home: home) {
                case let .success(url):
                    trashed = url
                    report(step, .done)
                case let .failure(message):
                    report(step, .attention(message))
                }
            } else {
                report(step, .done)
            }
        }

        // Forget the Trash copy's `skydock://` URL scheme so links stop opening it.
        if let trashed {
            Shell.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                      ["-u", trashed.path], timeout: 10)
        }
        return trashed
    }

    private func step(_ step: Step, _ body: () -> StepState) {
        report(step, .running)
        report(step, body())
    }

    private func abbreviate(_ path: String) -> String { Uninstaller.abbreviatingHome(path, home: home) }

    // MARK: Helpers

    static var isLoginItemEnabled: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }

    /// The app can't move itself when macOS runs it from a protected copy or a disk image.
    static func trashBlocker(for app: URL) -> String? {
        if app.path.contains("/AppTranslocation/") {
            return "macOS is running a protected copy of SkyDock. Drag SkyDock from where you saved it to the Trash."
        }
        if (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
            return "SkyDock is running from a disk image. Eject it in Finder."
        }
        if app.pathExtension != "app" {
            return "SkyDock isn't running from an app bundle, so there's nothing to move."
        }
        return nil
    }

    static func trashDestination(for app: URL, home: String) -> String {
        let trash = home + "/.Trash/"
        let name = app.deletingPathExtension().lastPathComponent
        var candidate = trash + name + ".app"
        var index = 2
        // lstat, not stat: a dangling link still takes the name.
        while (try? FileManager.default.attributesOfItem(atPath: candidate)) != nil {
            candidate = trash + "\(name) \(index).app"
            index += 1
        }
        return candidate
    }

    /// A new folder for the hand-over: in /private/tmp, whose sticky bit stops other users'
    /// processes from renaming or replacing what root creates there.
    static func stagingDirectory() -> String {
        "/private/tmp/skydock-uninstall-" + UUID().uuidString.lowercased()
    }

    /// What runs as root when the app isn't the person's to move. Root never touches a path the
    /// person can write to after the move: it makes a fresh 0700 folder (failing if anything is
    /// already there), moves the app into it, gives the person the app's files (not ones also
    /// linked from elsewhere, and never following links), and last the folder itself. SkyDock
    /// then moves the app to the Trash with the person's own permissions.
    static func handOverCommand(app: URL, stage: String, user: String) -> String {
        let q = Format.shellQuoted
        let staged = stage + "/" + app.lastPathComponent
        return "/bin/mkdir -m 700 \(q(stage)) && /bin/mv -- \(q(app.path)) \(q(stage + "/"))"
            + " && /usr/bin/find \(q(staged)) -xdev \\( -type d -o -links 1 \\) -exec /usr/sbin/chown -h \(q(user)) {} +"
            + " && /usr/sbin/chown -h \(q(user)) \(q(stage))"
    }

    enum HandOverResult { case success(URL), failure(String) }

    /// Moves the handed-over app from its staging folder to the Trash, as the person.
    static func trashHandedOver(app: URL, stage: String, home: String) -> HandOverResult {
        let fm = FileManager.default
        let staged = URL(fileURLWithPath: stage).appendingPathComponent(app.lastPathComponent)
        // Only once the app is out: the folder is empty then (rmdir, so nothing else goes).
        func removeStage() { rmdir(stage) }
        var result: NSURL?
        if (try? fm.trashItem(at: staged, resultingItemURL: &result)) != nil, let url = result as URL? {
            removeStage()
            return .success(url)
        }
        let destination = trashDestination(for: app, home: home)
        do {
            try fm.moveItem(atPath: staged.path, toPath: destination)
            removeStage()
            return .success(URL(fileURLWithPath: destination))
        } catch {
            // Leave the app where it is rather than delete it; macOS clears /private/tmp on restart.
            return .failure("SkyDock was moved to \(stage) but couldn't go to the Trash. Drag it there in Finder.")
        }
    }

    /// `do shell script … with administrator privileges`. Call on the main thread.
    static func runAsAdministrator(_ command: String) -> String? {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error else { return nil }
        if (error[NSAppleScript.errorNumber] as? Int) == -128 { return "Skipped: the password prompt was cancelled." }
        return (error[NSAppleScript.errorMessage] as? String) ?? "The administrator step failed."
    }

    /// Starts the detached script that deletes the data once this process has exited.
    static func startCleanup(inventory: Uninstaller.Inventory, home: String, bundleIdentifier: String, reopening appPath: String?) throws {
        let command = try Uninstaller.cleanupCommand(waitingFor: getpid(), bundleIdentifier: bundleIdentifier, home: home,
                                                     reopening: appPath, deleting: inventory.pathsToDelete)
        try DetachedProcess.spawn(command, environment: Uninstaller.cleanupEnvironment(home: home, user: NSUserName()))
    }
}

// MARK: - From the command line

extension UninstallRunner {
    /// `SkyDock --uninstall` lists what would be removed; `--uninstall --yes` removes it without
    /// asking (for scripts and device management). Returns the exit status.
    static func runFromCommandLine(confirmed: Bool) -> Int32 {
        let home = NSHomeDirectory()
        let id = Bundle.main.bundleIdentifier ?? SkyDockInfo.bundleIdentifier
        let appURL = Bundle.main.bundleURL
        let inventory = Uninstaller.scan(home: home, environment: ProcessInfo.processInfo.environment, bundleIdentifier: id)
        func short(_ path: String) -> String { Uninstaller.abbreviatingHome(path, home: home) }

        print("SkyDock \(SkyDockInfo.version) found on this Mac:")
        for location in inventory.data {
            print("  \(location.kind.title): \(short(location.path)) (\(Format.bytes(Double(location.bytes))))")
        }
        for config in inventory.agentHooks { print("  \(config.agent.displayName) hooks in \(short(config.path))") }
        for setup in inventory.shellSetup {
            for line in setup.lines { print("  Shell setup in \(short(setup.path)): \(line)") }
            for line in setup.otherMentions { print("  Kept (does more than load SkyDock) in \(short(setup.path)): \(line)") }
        }
        for link in inventory.commandLineLinks { print("  skydock command: \(link)") }
        if isLoginItemEnabled { print("  Open at Login") }
        if DaemonLauncher.isAnswering(timeout: 1) || DaemonLauncher.registration == .enabled {
            print("  The agent service (skydockd) and its Keychain items")
        }
        print("  Privacy permissions")
        if appURL.pathExtension == "app" { print("  The app: \(short(appURL.path)) (moves to the Trash)") }

        guard confirmed else {
            print("Nothing was changed. Run again with --yes to remove all of this.")
            return 0
        }

        // A running copy would save its data again on the way out: stop it first, without saving.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != getpid() }
        for other in others { kill(other.processIdentifier, SIGTERM) }
        let deadline = Date().addingTimeInterval(5)
        while others.contains(where: { !$0.isTerminated && kill($0.processIdentifier, 0) == 0 }), Date() < deadline {
            usleep(100_000)
        }

        print("Removing:")
        var attention = false
        var runner = UninstallRunner(mode: .uninstall, home: home, bundleIdentifier: id, appURL: appURL)
        runner.report = { step, state in
            switch state {
            case .waiting, .running: return
            case .done: print("  ✓ \(step.title(for: .uninstall))")
            case .skipped: print("  – \(step.title(for: .uninstall)): nothing to remove")
            case let .attention(message):
                attention = true
                print("  ! \(step.title(for: .uninstall)): \(message)")
            }
        }
        runner.run()
        do {
            let fresh = Uninstaller.scan(home: home, environment: ProcessInfo.processInfo.environment, bundleIdentifier: id)
            try startCleanup(inventory: fresh, home: home, bundleIdentifier: id, reopening: nil)
            print("  ✓ Data will be deleted as soon as this command exits.")
        } catch {
            print("  ! \(Step.data.title(for: .uninstall)): \(error)")
            return 1
        }
        return attention ? 2 : 0
    }
}
