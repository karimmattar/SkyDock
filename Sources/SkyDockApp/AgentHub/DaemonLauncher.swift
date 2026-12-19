import AppKit
import Darwin
import ServiceManagement
import SkyDockKit

/// Starts SkyDock's agent service (`skydockd`) and keeps it registered with launchd.
///
/// In the app bundle the service is a LaunchAgent (`Contents/Library/LaunchAgents`) registered
/// through `SMAppService`: launchd starts it at login, restarts it if it stops unexpectedly,
/// and keeps it running when SkyDock quits, so agent runs survive the app restarting. Without
/// the plist (a development build) or before the person approves the login item, the app
/// starts the service as a detached process instead.
enum DaemonLauncher {
    static let plistName = DaemonProtocol.launchAgentPlistName

    enum Registration: Equatable {
        case enabled
        case requiresApproval
        case notRegistered
        /// No LaunchAgent in this build (running from the command line or a test build).
        case unavailable
    }

    struct LaunchError: Error, CustomStringConvertible {
        let description: String
    }

    /// `Contents/MacOS/skydockd`, or the binary beside the app's executable in a development build.
    static var executableURL: URL? {
        var candidates: [URL] = [Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/skydockd")]
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("skydockd"))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var hasLaunchAgent: Bool {
        let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/\(plistName)")
        return FileManager.default.fileExists(atPath: plist.path)
    }

    static var registration: Registration {
        guard hasLaunchAgent else { return .unavailable }
        switch SMAppService.agent(plistName: plistName).status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .notRegistered
        @unknown default: return .notRegistered
        }
    }

    /// Registers the LaunchAgent. Returns a message for the person when that needs their approval.
    @discardableResult
    static func register() -> String? {
        guard hasLaunchAgent else { return nil }
        let service = SMAppService.agent(plistName: plistName)
        if service.status == .enabled { return nil }
        do {
            try service.register()
        } catch {
            if service.status == .requiresApproval {
                return "Allow SkyDock in System Settings → General → Login Items so its agent service starts on its own."
            }
            Log.app.error("Agent service registration failed: \(String(describing: error), privacy: .public)")
            return "SkyDock couldn't register its agent service (\(error.localizedDescription)). It runs until you log out."
        }
        return service.status == .requiresApproval
            ? "Allow SkyDock in System Settings → General → Login Items so its agent service starts on its own."
            : nil
    }

    static func unregister() {
        guard hasLaunchAgent else { return }
        let service = SMAppService.agent(plistName: plistName)
        guard service.status == .enabled || service.status == .requiresApproval else { return }
        do { try service.unregister() } catch {
            Log.app.error("Agent service unregistration failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// True when the service answers on its socket.
    static func isAnswering(timeout: TimeInterval = 2) -> Bool {
        (try? DaemonConnection.oneShot(DaemonMethod.hello, [:], timeout: timeout)) != nil
    }

    /// Starts the service if it isn't answering. Blocking: call it off the main thread.
    /// Returns a note for the person (login-item approval) when there is one.
    static func ensureRunning() throws -> String? {
        if isAnswering() { return nil }
        var note: String?
        if hasLaunchAgent {
            note = register()
            if registration == .enabled {
                kickstart()
                if waitUntilAnswering(seconds: 5) { return note }
            }
        }
        guard let executable = executableURL else {
            throw LaunchError(description: "SkyDock's agent service is missing from the app. Reinstall SkyDock.")
        }
        try spawn(executable)
        guard waitUntilAnswering(seconds: 5) else {
            throw LaunchError(description: "SkyDock's agent service didn't start. Its log is in ~/.skydock/logs/skydockd.log.")
        }
        return note
    }

    /// Asks launchd to start (or restart) the LaunchAgent now.
    private static func kickstart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "gui/\(getuid())/\(DaemonProtocol.launchAgentLabel)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Log.app.error("launchctl kickstart failed: \(String(describing: error), privacy: .public)")
        }
    }

    private static func waitUntilAnswering(seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if isAnswering(timeout: 1) { return true }
            usleep(150_000)
        }
        return false
    }

    /// Starts `skydockd run` in its own session, detached from SkyDock, so it keeps running
    /// when the app quits.
    private static func spawn(_ executable: URL) throws {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd: Int32 in 0...2 {
            posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
        }
        let arguments = [executable.path, "run"]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let environment = ProcessInfo.processInfo.environment
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable.path, &actions, &attributes, &argv, &envp)
        guard status == 0 else {
            throw LaunchError(description: "SkyDock couldn't start its agent service: \(String(cString: strerror(status)))")
        }
        Log.app.info("Started the agent service (pid \(pid))")
    }
}
