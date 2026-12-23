import AppKit
import Combine
import SwiftUI
import SkyDockKit

struct AgentSession: Identifiable, Equatable {
    var id: String { "\(agent.rawValue):\(sessionID)" }
    let agent: AgentKind
    let sessionID: String
    var state: AgentState
    var cwd: String?
    var message: String?
    var tool: String?
    var started: Date
    var stateChanged: Date
    var updated: Date

    var project: String {
        guard let cwd, !cwd.isEmpty else { return agent.displayName }
        return (cwd as NSString).lastPathComponent
    }
}

struct DetectedAgentProcess: Identifiable, Equatable {
    var id: Int32 { pid }
    let pid: Int32
    let agent: AgentKind
    let cwd: String?
}

/// Tracks coding agents running in a terminal (Claude Code, Codex, Gemini CLI, Cursor…), as
/// reported by the hooks the person turns on in Settings → AI → Agents → Terminal, and shows "working / needs
/// you / done" in the notch. Chats SkyDock runs itself belong to the Agent Hub (`AgentHub`).
///
/// SkyDock never adds hooks on its own: only the switches in Settings (or `skydock
/// install-hooks`) do. At launch it only repoints hooks that are already on when the app moved.
final class AgentService: ObservableObject {
    /// Set by `loadDemo()` for snapshot rendering, where live updates would replace the demo
    /// data with this Mac's own (its processes, disk, battery, meetings).
    var isShowingDemo = false
    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var detected: [DetectedAgentProcess] = []
    @Published private(set) var installed: [AgentKind: Bool] = [:]
    /// Agents that have run on this Mac (their folder exists), so Settings offers their switch.
    @Published private(set) var present: Set<AgentKind> = []

    /// True when hooks are on for at least one agent, or a session has reported in.
    var isFollowingTerminals: Bool { installed.values.contains(true) || !sessions.isEmpty }

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var staleTimer: Timer?
    private var scanTimer: Timer?
    private var subscribers = 0
    private let queue = DispatchQueue(label: "app.skydock.agents", qos: .utility)

    static let activityID = "agents"

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    func start() {
        refreshInstallState()
        repairMovedHooks()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.expireStaleSessions() }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        staleTimer = timer
    }

    // MARK: Events

    /// Called when Claude Code or Codex finishes a turn or a session (wired to usage tracking).
    var onTurnFinished: (() -> Void)?

    /// `quietly`: the event came from a `skydock://` link, so it gets a banner but no sound or
    /// haptic (a web page mustn't be able to make the Mac chime).
    func handle(_ event: AgentEvent, quietly: Bool = false) {
        let now = Date()
        let id = "\(event.agent.rawValue):\(event.sessionID)"
        if event.state == .done || event.state == .ended, event.agent == .claude || event.agent == .codex {
            onTurnFinished?()
        }
        if event.state == .ended {
            sessions.removeAll { $0.id == id }
            updateActivity()
            return
        }
        let previous = sessions.first { $0.id == id }
        var session = previous ?? AgentSession(agent: event.agent, sessionID: event.sessionID, state: event.state,
                                               cwd: event.cwd, message: event.message, tool: event.tool,
                                               started: now, stateChanged: now, updated: now)
        if previous != nil {
            if session.state != event.state { session.stateChanged = now }
            if session.state == .done || session.state == .idle, event.state == .working { session.started = now }
            session.state = event.state
            session.cwd = event.cwd ?? session.cwd
            session.message = event.message ?? session.message
            session.tool = event.tool
            session.updated = now
        }
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: 0)
        }
        sessions.sort { $0.updated > $1.updated }
        updateActivity()
        announce(session, previous: previous?.state, quietly: quietly)
    }

    private func announce(_ session: AgentSession, previous: AgentState?, quietly: Bool) {
        // Codex's older notify hook reports only finished turns (and approval requests), never
        // "working", so each finished turn is announced, not just a working → done change.
        // Codex's hooks report working first, and then follow the usual rules.
        let reportsOnlyCompletions = session.agent == .codex && previous != .working
        let isNewCompletion = reportsOnlyCompletions && session.state == .done
        guard previous != session.state || isNewCompletion else { return }
        let prefs = settings.prefs
        let sound = prefs.agentSound && !quietly
        // Switching off Coding Agents (or the AI Agents part) quiets its banners too.
        guard prefs.isActivityEnabled(.agent) else { return }
        switch session.state {
        case .waiting where prefs.agentNotifyOnWaiting:
            activities.post(Banner(key: "agent:\(session.id)", leading: .agent(session.agent),
                                   title: "\(session.agent.displayName) needs you",
                                   body: "\(session.project) · \(session.message ?? "Waiting for input")",
                                   style: .warning, duration: 8, action: .openTab(.agents)))
            Feedback.sound("Ping", enabled: sound)
            Feedback.haptic(prefs.hapticFeedback && !quietly)
        case .done where prefs.agentNotifyOnDone && isNewCompletion:
            activities.post(Banner(key: "agent:\(session.id)", leading: .agent(session.agent),
                                   title: "\(session.agent.displayName) finished",
                                   body: "\(session.project) · \(session.message ?? "Turn complete")",
                                   style: .success, duration: 5, action: .openTab(.agents)))
            Feedback.sound("Glass", enabled: sound)
        case .done where prefs.agentNotifyOnDone && previous == .working:
            let elapsed = Date().timeIntervalSince(session.started)
            guard elapsed > 3 else { return }
            activities.post(Banner(key: "agent:\(session.id)", leading: .agent(session.agent),
                                   title: "\(session.agent.displayName) finished",
                                   body: "\(session.project) · \(Format.duration(elapsed))",
                                   style: .success, duration: 5, action: .openTab(.agents)))
            Feedback.sound("Glass", enabled: sound && elapsed > 20)
        case .error:
            activities.post(Banner(key: "agent:\(session.id)", leading: .agent(session.agent),
                                   title: "\(session.agent.displayName) hit an error",
                                   body: "\(session.project) · \(session.message ?? "")", style: .error, duration: 8,
                                   action: .openTab(.agents)))
        default:
            break
        }
    }

    private func updateActivity() {
        let waiting = sessions.filter { $0.state == .waiting }
        let working = sessions.filter { $0.state == .working }
        if let first = waiting.first {
            activities.set(LiveActivity(id: Self.activityID, kind: .agent, leading: .agent(first.agent),
                                        trailing: .attention(.warning), title: "\(first.agent.displayName) needs you",
                                        subtitle: first.project, tab: .agents, glow: .warning),
                           priority: ActivityKind.agent.defaultPriority + 5)
        } else if let first = working.first {
            activities.set(LiveActivity(id: Self.activityID, kind: .agent, leading: .agent(first.agent),
                                        trailing: working.count > 1 ? .text("\(working.count)", first.agent.tint) : .spinner(first.agent.tint),
                                        title: first.message ?? "Working…", subtitle: first.project, tab: .agents))
        } else {
            activities.remove(id: Self.activityID)
        }
    }

    func dismiss(_ session: AgentSession) {
        sessions.removeAll { $0.id == session.id }
        updateActivity()
    }

    func clearFinished() {
        sessions.removeAll { $0.state == .done || $0.state == .idle || $0.state == .error }
        updateActivity()
    }

    /// The session's folder, if it is one: an absolute path to an existing directory that isn't a
    /// package. Opening an app bundle or a file "as a folder" would launch or open it.
    private func projectFolder(of session: AgentSession) -> URL? {
        guard let cwd = session.cwd, cwd.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: cwd).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              !NSWorkspace.shared.isFilePackage(atPath: url.path) else { return nil }
        return url
    }

    func openFolder(_ session: AgentSession) {
        guard let folder = projectFolder(of: session) else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
    }

    func openInEditor(_ session: AgentSession) {
        guard let folder = projectFolder(of: session) else { return }
        for bundleID in ["com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode", "dev.zed.Zed"] {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
    }

    /// Hooks can't report that a terminal was closed mid-turn; age out silent sessions.
    private func expireStaleSessions() {
        let now = Date()
        var changed = false
        for index in sessions.indices.reversed() {
            let age = now.timeIntervalSince(sessions[index].updated)
            if sessions[index].state == .working, age > 20 * 60 {
                sessions[index].state = .idle
                changed = true
            }
            if age > 6 * 3600 {
                sessions.remove(at: index)
                changed = true
            }
        }
        if changed { updateActivity() }
    }

    // MARK: Process detection (works without hooks)

    func subscribe() {
        subscribers += 1
        guard subscribers == 1 else { return }
        scanProcesses()
        refreshInstallState()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.scanProcesses() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        scanTimer = timer
    }

    func unsubscribe() {
        subscribers = max(0, subscribers - 1)
        guard subscribers == 0 else { return }
        scanTimer?.invalidate()
        scanTimer = nil
    }

    private func scanProcesses() {
        guard !isShowingDemo else { return }
        queue.async { [weak self] in
            var found: [DetectedAgentProcess] = []
            for pid in ProcessList.allPIDs() where pid > 1 {
                let name = ProcessList.name(of: pid).lowercased()
                var agent: AgentKind?
                for kind in AgentKind.allCases where kind.processNames.contains(name) { agent = kind }
                if agent == nil, ["node", "bun", "deno", "python3", "python"].contains(name),
                   let args = ProcessList.arguments(of: pid) {
                    let joined = args.prefix(3).joined(separator: " ").lowercased()
                    if joined.contains("claude-code") || joined.hasSuffix("/claude") || joined.contains("/claude ") { agent = .claude }
                    else if joined.contains("gemini-cli") || joined.contains("/gemini") { agent = .gemini }
                    else if joined.contains("@openai/codex") || joined.contains("/codex") { agent = .codex }
                    else if joined.contains("aider") { agent = .aider }
                    else if joined.contains("opencode") { agent = .opencode }
                }
                // The Agent Hub's own agents run under skydockd: they're chats, not terminal sessions.
                if let agent, !ProcessList.descends(pid, from: "skydockd") {
                    found.append(DetectedAgentProcess(pid: pid, agent: agent, cwd: ProcessList.cwd(of: pid)))
                }
            }
            // Publishing only real changes keeps the Agents tab from re-rendering every scan.
            DispatchQueue.main.async {
                guard let self, self.detected != found else { return }
                self.detected = found
            }
        }
    }

    // MARK: Hook installation

    func refreshInstallState() {
        queue.async { [weak self] in
            let env = ProcessInfo.processInfo.environment
            let home = NSHomeDirectory()
            var state: [AgentKind: Bool] = [:]
            var present: Set<AgentKind> = []
            for target in HookTarget.all {
                if FileManager.default.fileExists(atPath: target.presencePath(home: home, environment: env)) {
                    present.insert(target.agent)
                }
                let path = target.path(home: home, environment: env)
                let json = (try? String(contentsOfFile: path, encoding: .utf8)).flatMap { try? JSONParser.parse($0) }
                state[target.agent] = json.map(target.isInstalled(in:)) ?? false
            }
            // Codex before 0.124 has only the notify line.
            if state[.codex] != true {
                let toml = HookTarget.codex.directoryPath(home: home, environment: env) + "/config.toml"
                state[.codex] = (try? String(contentsOfFile: toml, encoding: .utf8)).map(HookInstaller.isCodexInstalled) ?? false
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if self.installed != state { self.installed = state }
                if self.present != present { self.present = present }
            }
        }
    }

    /// Reinstalls hooks that call a `skydock` that no longer exists, which happens when the app
    /// is moved or renamed. Agents would otherwise call a
    /// missing program on every event. Runs once at launch, off the main thread.
    func repairMovedHooks() {
        queue.async { [weak self] in
            let env = ProcessInfo.processInfo.environment
            let home = NSHomeDirectory()
            var stale: [AgentKind] = []
            for config in Uninstaller.agentConfigs(home: home, environment: env) {
                guard let text = try? String(contentsOfFile: config.path, encoding: .utf8),
                      !stale.contains(config.agent) else { continue }
                let executable: String?
                if config.agent == .codex, config.path.hasSuffix(".toml") {
                    executable = HookInstaller.installedCodexExecutable(config: text)
                    // A notify line from before Codex had hooks: reinstalling moves it to hooks.json
                    // when this Codex has them, and leaves it alone when it doesn't.
                    let hooksPath = HookTarget.codex.path(home: home, environment: env)
                    let hooks = (try? String(contentsOfFile: hooksPath, encoding: .utf8)).flatMap { try? JSONParser.parse($0) }
                    if executable != nil, !(hooks.map(HookTarget.codex.isInstalled(in:)) ?? false) {
                        stale.append(.codex)
                        continue
                    }
                } else if let target = HookTarget.target(for: config.agent) {
                    let json = try? JSONParser.parse(text)
                    executable = json.flatMap(target.installedExecutable(in:))
                    // Gemini hooks from SkyDock 1.0 timed out after 5 ms and were never switched on.
                    if executable != nil, let json, HookInstaller.needsRepair(json, agent: config.agent) {
                        stale.append(config.agent)
                        continue
                    }
                } else {
                    executable = nil
                }
                if let executable, executable.hasPrefix("/"), !FileManager.default.isExecutableFile(atPath: executable) {
                    stale.append(config.agent)
                }
            }
            guard !stale.isEmpty else { return }
            DispatchQueue.main.async {
                for agent in stale {
                    Log.services.info("Reinstalling \(agent.rawValue, privacy: .public) hooks: moved app or outdated format")
                    self?.setHooks(agent, installed: true) { _, _ in }
                }
            }
        }
    }

    /// Runs `skydock cowork-plugin`, which writes the Claude plugin for Cowork tasks to
    /// ~/Downloads. Calls back with the zip's path (nil on failure) and the CLI's words.
    func makeCoworkPlugin(completion: @escaping (String?, String) -> Void) {
        guard let cli = AppPaths.preferredCLIPath else {
            completion(nil, "The skydock command-line tool is missing from the app bundle.")
            return
        }
        let path = NSHomeDirectory() + "/Downloads/SkyDock for Claude.zip"
        queue.async {
            let result = Shell.run(cli, ["cowork-plugin", "--output", path], timeout: 15)
            let message = (result.stdout + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                completion(result.succeeded ? path : nil,
                           result.succeeded ? "Saved “SkyDock for Claude.zip” in Downloads. In Claude, choose Add → Upload plugin and pick it."
                                            : (message.isEmpty ? "Couldn't make the plugin." : message))
            }
        }
    }

    /// Runs `skydock install-hooks <agent>` (or `--uninstall`) using the bundled CLI. Called only
    /// from Settings → AI → Agents → Terminal, and to repoint hooks that are already on after the app moved.
    func setHooks(_ agent: AgentKind, installed install: Bool, completion: @escaping (Bool, String) -> Void) {
        guard let cli = AppPaths.preferredCLIPath else {
            completion(false, "The skydock command-line tool is missing from the app bundle.")
            return
        }
        queue.async { [weak self] in
            var args = ["install-hooks", agent.rawValue]
            if !install { args.append("--uninstall") }
            let result = Shell.run(cli, args, timeout: 15)
            let message = (result.stdout + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                self?.refreshInstallState()
                completion(result.succeeded, message)
            }
        }
    }
}

// MARK: - Demo data (snapshot rendering only)

extension AgentService {
    func loadDemo() {
        isShowingDemo = true
        let now = Date()
        sessions = [
            AgentSession(agent: .claude, sessionID: "a1", state: .waiting, cwd: "/Users/dev/skydock",
                         message: "Claude needs your permission to use Bash", tool: nil,
                         started: now.addingTimeInterval(-900), stateChanged: now.addingTimeInterval(-40), updated: now),
            AgentSession(agent: .codex, sessionID: "b2", state: .working, cwd: "/Users/dev/payments-api",
                         message: nil, tool: "Editing src/billing.ts",
                         started: now.addingTimeInterval(-300), stateChanged: now.addingTimeInterval(-12), updated: now),
            AgentSession(agent: .gemini, sessionID: "c3", state: .done, cwd: "/Users/dev/docs",
                         message: "Updated 4 files", tool: nil,
                         started: now.addingTimeInterval(-2000), stateChanged: now.addingTimeInterval(-600), updated: now),
        ]
        installed = [.claude: true, .codex: true, .gemini: false]
        updateActivity()
    }
}
