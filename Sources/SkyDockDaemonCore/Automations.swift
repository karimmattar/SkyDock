import CoreServices
import Foundation
import SkyDockKit

/// Runs automations: prompts sent to an agent on a schedule, a shortcut, a file change, a web
/// request or on demand, unattended.
///
/// Safety for unattended runs:
/// * each run works in its own temporary git worktree (unless turned off), kept afterwards only
///   when the agent changed something;
/// * permissions are answered by the automation's policy (read-only by default), so nothing
///   waits for a person who isn't there;
/// * a hard time limit: cancel first, then stop the agent;
/// * one run at a time per automation;
/// * the Mac stays awake while a run works (the session manager holds the sleep assertion).
final class AutomationEngine: @unchecked Sendable {
    static let webhookSecretPrefix = "automation.webhook."
    static let cancelGrace: TimeInterval = 20

    let store: Store
    let sessions: SessionManager
    let bus: EventBus
    let secrets: SecretStore
    let environment: EnvironmentResolver
    let worktreesDirectory: String

    /// State-queue only.
    private var schedules: [String: (expression: String, next: Date)] = [:]
    private var worktreeBases: [String: String] = [:]       // run id → commit the worktree started at
    private var activeRuns: [String: String] = [:]          // automation id → run id
    private var runByChat: [String: String] = [:]           // chat id → run id
    private var timeouts: [String: DispatchWorkItem] = [:]  // run id → timer
    private var timedOut = Set<String>()
    private var overBudget: [String: Double] = [:]          // run id → the budget it reached
    private var runWaiters: [String: [(AutomationRun?) -> Void]] = [:]  // run id → who waits for it
    private var watchers: [String: FileWatcher] = [:]
    private var lastFSRun: [String: Date] = [:]
    private var tick: DispatchSourceTimer?

    init(store: Store, sessions: SessionManager, bus: EventBus, secrets: SecretStore, environment: EnvironmentResolver,
         worktreesDirectory: String) {
        self.store = store
        self.sessions = sessions
        self.bus = bus
        self.secrets = secrets
        self.environment = environment
        self.worktreesDirectory = worktreesDirectory
    }

    // MARK: Lifecycle (state queue)

    func start() {
        try? store.markInterruptedRuns()
        try? store.pruneRuns()
        reload()
        let timer = DispatchSource.makeTimerSource(queue: DaemonQueue.state)
        timer.schedule(deadline: .now() + 5, repeating: 20, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in self?.fireDueSchedules() }
        timer.resume()
        tick = timer
    }

    func stop() {
        tick?.cancel()
        tick = nil
        watchers.values.forEach { $0.stop() }
        watchers.removeAll()
    }

    /// Reads automations again: schedules and folder watchers.
    func reload() {
        let automations = (try? store.automations()) ?? []
        let now = Date()
        var updated: [String: (expression: String, next: Date)] = [:]
        for automation in automations where automation.enabled && automation.trigger == .cron {
            guard let expression = automation.triggerConfig["expression"]?.stringValue,
                  let schedule = try? CronSchedule(expression) else { continue }
            if let existing = schedules[automation.id], existing.expression == expression {
                updated[automation.id] = existing   // unchanged: keep it, even when it's due right now
            } else if let next = schedule.nextFire(after: now) {
                updated[automation.id] = (expression, next)
            }
        }
        schedules = updated

        var wanted: [String: Automation] = [:]
        for automation in automations where automation.enabled && automation.trigger == .fsevent {
            wanted[automation.id] = automation
        }
        for (id, watcher) in watchers where wanted[id] == nil || wanted[id]?.triggerConfig["path"]?.stringValue != watcher.path {
            watcher.stop()
            watchers[id] = nil
        }
        for (id, automation) in wanted where watchers[id] == nil {
            guard let path = automation.triggerConfig["path"]?.stringValue else { continue }
            let debounce = Double(automation.triggerConfig["debounce"]?.intValue ?? 2)
            let ignored = [worktreesDirectory, SkyDockHome.directory()]
            let watcher = FileWatcher(path: path, debounce: max(0.5, debounce), ignoring: ignored) { [weak self] files in
                self?.filesChanged(automationID: id, files: files)
            }
            if watcher.start() { watchers[id] = watcher }
        }
    }

    func nextRun(of id: String) -> Date? { schedules[id]?.next }

    private func fireDueSchedules() {
        let now = Date()
        for (id, entry) in schedules where entry.next <= now {
            let date = entry.next
            guard let automation = try? store.automation(id: id), automation.enabled, automation.trigger == .cron,
                  let schedule = try? CronSchedule(entry.expression) else {
                schedules[id] = nil
                continue
            }
            if let next = schedule.nextFire(after: now) { schedules[id] = (entry.expression, next) } else { schedules[id] = nil }
            // After a long sleep, run a missed schedule once, but not one missed by hours.
            if now.timeIntervalSince(date) < 6 * 3600 {
                _ = try? start(automation, trigger: "cron", input: nil)
            }
        }
    }

    private func filesChanged(automationID: String, files: [String]) {
        guard let automation = try? store.automation(id: automationID), automation.enabled else { return }
        let cooldown = Double(automation.triggerConfig["cooldown"]?.intValue ?? 30)
        if let last = lastFSRun[automationID], Date().timeIntervalSince(last) < cooldown { return }
        // Changes the automation's own run makes don't start it again.
        if activeRuns[automationID] != nil { return }
        lastFSRun[automationID] = Date()
        let shown = Array(files.prefix(200))
        _ = try? start(automation, trigger: "fsevent", input: nil, changedFiles: shown)
    }

    // MARK: Editing (state queue)

    func validate(_ automation: Automation) throws {
        if let message = automation.validationError() { throw AgentError.invalid(message) }
        var isDirectory: ObjCBool = false
        if automation.transport == .acp {
            guard FileManager.default.fileExists(atPath: automation.workspacePath, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw AgentError.invalid("The folder \(automation.workspacePath) doesn't exist.")
            }
        }
        if automation.trigger == .fsevent, let path = automation.triggerConfig["path"]?.stringValue {
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw AgentError.invalid("The folder to watch, \(path), doesn't exist.")
            }
        }
    }

    func save(_ automation: Automation) throws -> Automation {
        var automation = automation
        try validate(automation)
        automation.updatedAt = Date()
        try store.saveAutomation(automation)
        if automation.trigger == .webhook, webhookToken(for: automation.id) == nil {
            try? secrets.setSecret("sdw_" + randomToken(), for: Self.webhookSecretPrefix + automation.id)
        }
        reload()
        publish(automation)
        return automation
    }

    func delete(id: String) throws {
        if let runID = activeRuns[id], let run = try? store.run(id: runID), let chatID = run.sessionID {
            try? sessions.cancel(chatID: chatID)
        }
        try store.deleteAutomation(id: id)
        try? secrets.setSecret(nil, for: Self.webhookSecretPrefix + id)
        schedules[id] = nil
        watchers.removeValue(forKey: id)?.stop()
        bus.publish(DaemonEventType.automationDeleted, ["id": .string(id)])
    }

    func webhookToken(for id: String) -> String? { secrets.secret(Self.webhookSecretPrefix + id) }

    func describe(_ automation: Automation) -> JSONValue {
        var json = (try? JSONValue(encoding: automation)) ?? [:]
        if let next = schedules[automation.id]?.next {
            json = json.setting("nextRunAt", to: JSONValue(next.timeIntervalSince1970))
        }
        if let runID = activeRuns[automation.id] { json = json.setting("activeRunID", to: .string(runID)) }
        if let last = (try? store.runs(automationID: automation.id, limit: 1))?.first,
           let encoded = try? JSONValue(encoding: last) {
            json = json.setting("lastRun", to: encoded)
        }
        return json
    }

    private func publish(_ automation: Automation) {
        bus.publish(DaemonEventType.automationUpdated, ["automation": describe(automation)])
    }

    private func publish(_ run: AutomationRun) {
        bus.publish(DaemonEventType.automationRun, ["run": (try? JSONValue(encoding: run)) ?? [:]])
        if let automation = try? store.automation(id: run.automationID) { publish(automation) }
    }

    /// Finds an automation by id or exact name (case-insensitive).
    /// An automation by id, name, or the start of its id (`skydock automation list` prints 8 characters).
    func find(_ reference: String) -> Automation? {
        if let byID = try? store.automation(id: reference) { return byID }
        let all = (try? store.automations()) ?? []
        if let named = all.first(where: { $0.name.caseInsensitiveCompare(reference) == .orderedSame }) { return named }
        guard reference.count >= 4 else { return nil }
        let matching = all.filter { $0.id.hasPrefix(reference.lowercased()) }
        return matching.count == 1 ? matching[0] : nil
    }

    // MARK: Runs

    /// Starts a run. Returns the run (status `skipped` when one is already going).
    @discardableResult
    func start(_ automation: Automation, trigger: String, input: String?, changedFiles: [String] = [],
               manual: Bool = false) throws -> AutomationRun {
        if let running = activeRuns[automation.id] {
            if manual { throw AgentError.invalid("“\(automation.name)” is already running (run \(running.prefix(8))).") }
            var skipped = AutomationRun(automationID: automation.id, trigger: trigger, status: .skipped, finishedAt: Date(),
                                        summary: "Skipped: the previous run was still going.")
            skipped.error = nil
            try? store.saveRun(skipped)
            publish(skipped)
            return skipped
        }
        if !automation.enabled, !manual {
            throw AgentError.invalid("“\(automation.name)” is paused.")
        }
        let run = AutomationRun(automationID: automation.id, trigger: trigger, status: .running)
        try store.saveRun(run)
        activeRuns[automation.id] = run.id
        var updated = automation
        updated.lastRunAt = run.startedAt
        try? store.saveAutomation(updated)
        publish(run)
        sessions.sleep.acquire()   // covers worktree setup; released once the turn has started

        let worktrees = worktreesDirectory
        let environment = self.environment.environment()
        Task {
            var workspace = automation.workspacePath
            var worktree: String?
            if automation.transport == .acp, automation.isolation == .worktree {
                do {
                    let made = try await Self.makeWorktree(for: automation, runID: run.id, in: worktrees, environment: environment)
                    worktree = made.root
                    workspace = made.workspace
                    let base = made.base
                    await DaemonQueue.run { self.worktreeBases[run.id] = base }
                } catch {
                    await DaemonQueue.run {
                        self.sessions.sleep.release()
                        self.finish(runID: run.id, status: .failed, summary: nil, error: "\(error)", worktree: nil)
                    }
                    return
                }
            }
            let finalWorkspace = workspace
            let finalWorktree = worktree
            await DaemonQueue.run {
                defer { self.sessions.sleep.release() }
                self.launch(run, automation: automation, trigger: trigger, input: input, changedFiles: changedFiles,
                            workspace: finalWorkspace, worktree: finalWorktree)
            }
        }
        return run
    }

    /// Creates the run's chat and sends the prompt (state queue).
    private func launch(_ run: AutomationRun, automation: Automation, trigger: String, input: String?, changedFiles: [String],
                        workspace: String, worktree: String?) {
        var run = run
        var values = PromptTemplate.standardValues(workspace: workspace, automation: automation.name, trigger: trigger,
                                                   input: input, changedFiles: changedFiles)
        // The project is the person's folder, even when the run works in a worktree of it.
        values["project"] = (automation.workspacePath as NSString).lastPathComponent
        let prompt = PromptTemplate.render(automation.promptTemplate, values: values)
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, HH:mm"
        // The title names the automation, so agents' own titles don't replace it.
        let chat = ChatSession(title: "\(automation.name) · \(formatter.string(from: run.startedAt))",
                               provider: automation.provider, transport: automation.transport, workspacePath: workspace,
                               permissionMode: automation.permissionMode ?? ProviderCatalog.defaultMode(for: automation.provider),
                               model: automation.transport == .a2a ? nil
                                   : automation.model ?? (try? store.providerSettings(automation.provider))?.defaultModel,
                               mcpProfileID: automation.mcpProfileID, origin: .automation, a2aAgentID: automation.a2aAgentID,
                               customTitle: true)
        do {
            let created = try sessions.create(chat)
            sessions.setUnattended(chatID: created.id, policy: automation.permissionPolicy, isolated: worktree != nil,
                                   allowlist: automation.allowedTools)
            run.sessionID = created.id
            run.worktreePath = worktree
            try? store.saveRun(run)
            runByChat[created.id] = run.id
            try sessions.startTurn(chatID: created.id, text: prompt, attachments: [])
            publish(run)
            armTimeout(runID: run.id, chatID: created.id, seconds: automation.timeoutSeconds)
        } catch {
            runByChat[run.sessionID ?? ""] = nil
            finish(runID: run.id, status: .failed, summary: nil, error: (error as? AgentError)?.description ?? "\(error)",
                   worktree: worktree)
        }
    }

    private func armTimeout(runID: String, chatID: String, seconds: Int) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.runByChat[chatID] == runID else { return }
            self.timedOut.insert(runID)
            try? self.sessions.cancel(chatID: chatID)
            DaemonQueue.state.asyncAfter(deadline: .now() + Self.cancelGrace) { [weak self] in
                guard let self, self.runByChat[chatID] == runID else { return }
                self.sessions.forceStop(chatID: chatID)
            }
        }
        timeouts[runID] = work
        DaemonQueue.state.asyncAfter(deadline: .now() + .seconds(max(1, seconds)), execute: work)
    }

    /// Waits until a run finishes (or `timeout` passes) and returns it as it is then.
    func waitForRun(_ runID: String, timeout: TimeInterval) async -> AutomationRun? {
        await withCheckedContinuation { (continuation: CheckedContinuation<AutomationRun?, Never>) in
            DaemonQueue.state.async {
                let current = try? self.store.run(id: runID)
                guard let current, !current.status.isFinished else {
                    continuation.resume(returning: current)
                    return
                }
                let once = OnceFlag()
                self.runWaiters[runID, default: []].append { run in if once.claim() { continuation.resume(returning: run) } }
                DaemonQueue.state.asyncAfter(deadline: .now() + max(0, timeout)) {
                    if once.claim() { continuation.resume(returning: try? self.store.run(id: runID)) }
                }
            }
        }
    }

    /// Cancels a run that is going.
    func cancel(runID: String) throws {
        guard let run = try store.run(id: runID), !run.status.isFinished else { return }
        if let chatID = run.sessionID {
            try sessions.cancel(chatID: chatID)
        }
    }

    /// An agent reported what an automation's chat has cost so far (state queue). A run that
    /// reaches its automation's budget is stopped like one that runs out of time.
    func usageReported(chatID: String, usage: ChatUsage) {
        guard let runID = runByChat[chatID], overBudget[runID] == nil, let cost = usage.costUSD,
              let run = try? store.run(id: runID), let automation = try? store.automation(id: run.automationID),
              let budget = automation.maxCostUSD, cost >= budget else { return }
        overBudget[runID] = budget
        sessions.chat(chatID, noted: .error, payload: [
            "message": .string(String(format: "Stopped: this run reached its budget of $%.2f (it has cost $%.2f).", budget, cost)),
        ])
        try? sessions.cancel(chatID: chatID)
        DaemonQueue.state.asyncAfter(deadline: .now() + Self.cancelGrace) { [weak self] in
            guard let self, self.runByChat[chatID] == runID else { return }
            self.sessions.forceStop(chatID: chatID)
        }
    }

    /// Called by the session manager when an automation chat's turn ends (state queue).
    func turnFinished(chatID: String, result: SessionManager.TurnResult) {
        guard let runID = runByChat.removeValue(forKey: chatID) else { return }
        let status: AutomationRun.Status
        var error = result.error
        if timedOut.remove(runID) != nil {
            status = .timedOut
            error = "Hit its time limit"
        } else if let budget = overBudget.removeValue(forKey: runID) {
            status = .failed
            error = String(format: "Stopped at its budget of $%.2f", budget)
        } else if result.error != nil {
            status = .failed
        } else if result.stopReason == "cancelled" {
            status = .cancelled
        } else {
            status = .succeeded
        }
        let summary = result.answer.map { Format.summarize($0, limit: 400) }
        let worktree = (try? store.run(id: runID))?.worktreePath
        finish(runID: runID, status: status, summary: summary, error: error, worktree: worktree)
    }

    private func finish(runID: String, status: AutomationRun.Status, summary: String?, error: String?, worktree: String?) {
        timeouts.removeValue(forKey: runID)?.cancel()
        guard var run = try? store.run(id: runID) else { return }
        run.status = status
        run.finishedAt = Date()
        run.summary = summary
        run.error = error
        run.worktreePath = worktree
        try? store.saveRun(run)
        if activeRuns[run.automationID] == runID { activeRuns[run.automationID] = nil }
        publish(run)
        runWaiters.removeValue(forKey: runID)?.forEach { $0(run) }
        let automationName = (try? store.automation(id: run.automationID))?.name ?? "Automation"
        if run.sessionID == nil {
            // Failed before it reached an agent: the session manager didn't toast it.
            bus.publish(DaemonEventType.toast, ["title": .string("\(automationName) couldn't start"), "body": .string(error ?? ""),
                                                "style": "error", "origin": "automation"])
        }
        let base = worktreeBases.removeValue(forKey: runID)
        guard let worktree else { return }
        let environment = self.environment.environment()
        Task {
            let kept = await Self.finishWorktree(worktree, base: base, environment: environment)
            await DaemonQueue.run {
                guard var stored = try? self.store.run(id: runID) else { return }
                stored.worktreePath = kept ? worktree : nil
                try? self.store.saveRun(stored)
                self.publish(stored)
            }
        }
    }

    /// Removes a kept worktree (the person looked at it and is done).
    func discardWorktree(runID: String) async throws {
        let run = try await DaemonQueue.run { try self.store.run(id: runID) }
        guard var run, let path = run.worktreePath else { return }
        let environment = self.environment.environment()
        await Self.removeWorktree(path, environment: environment)
        run.worktreePath = nil
        let updated = run
        await DaemonQueue.run {
            try? self.store.saveRun(updated)
            self.publish(updated)
        }
    }

    // MARK: Worktrees

    struct WorktreeError: Error, CustomStringConvertible {
        let description: String
    }

    /// `git worktree add --detach` of the folder's repository at HEAD, in `~/.skydock/worktrees`.
    /// Returns the worktree and the matching folder inside it (automations may target a subfolder).
    static func makeWorktree(for automation: Automation, runID: String, in directory: String,
                             environment: [String: String]) async throws -> (root: String, workspace: String, base: String) {
        let top = await git(["rev-parse", "--show-toplevel"], in: automation.workspacePath, environment: environment)
        guard top.status == 0 else {
            throw WorktreeError(description: "\(automation.workspacePath) isn't in a git repository, so it can't run in its own worktree. Turn off worktree isolation for this automation, or use a repository.")
        }
        let repository = WorkspacePolicy.resolved(top.output.trimmingCharacters(in: .whitespacesAndNewlines))
        let workspace = WorkspacePolicy.resolved(automation.workspacePath)
        let relative = workspace == repository ? "" : String(workspace.dropFirst(repository.count + 1))
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let root = directory + "/" + WorkspacePolicy.slug(automation.name) + "-" + runID.prefix(8)
        let added = await git(["worktree", "add", "--detach", root, "HEAD"], in: repository, environment: environment)
        guard added.status == 0 else {
            throw WorktreeError(description: "Couldn't make a worktree: \(added.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let base = await git(["rev-parse", "HEAD"], in: root, environment: environment)
        return (root, relative.isEmpty ? root : root + "/" + relative, base.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Keeps the worktree when the run changed something; removes it otherwise. Returns true when kept.
    static func finishWorktree(_ path: String, base: String?, environment: [String: String]) async -> Bool {
        let status = await git(["status", "--porcelain"], in: path, environment: environment)
        let head = await git(["rev-parse", "HEAD"], in: path, environment: environment)
        let committed = base.map { head.status == 0 && head.output.trimmingCharacters(in: .whitespacesAndNewlines) != $0 } ?? true
        let changed = status.status != 0 || !status.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || committed
        if changed { return true }
        await removeWorktree(path, environment: environment)
        return false
    }

    static func removeWorktree(_ path: String, environment: [String: String]) async {
        let common = await git(["rev-parse", "--git-common-dir"], in: path, environment: environment)
        let removed = await git(["worktree", "remove", "--force", path], in: path, environment: environment)
        if removed.status != 0 {
            try? FileManager.default.removeItem(atPath: path)
        }
        if common.status == 0 {
            let gitDir = common.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let repository = gitDir.hasPrefix("/") ? gitDir : path + "/" + gitDir
            _ = await git(["--git-dir", repository, "worktree", "prune"], in: NSTemporaryDirectory(), environment: environment)
        }
    }

    /// Runs git and returns its status and output. A git that hangs (a network filesystem, a
    /// lock held elsewhere) is stopped after `timeout` seconds and reported as failed.
    static func git(_ arguments: [String], in directory: String, environment: [String: String],
                    timeout: TimeInterval = 120) async -> (status: Int32, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let gitPath = LoginEnvironment.resolve("git", path: environment["PATH"] ?? "/usr/bin:/bin") ?? "/usr/bin/git"
                process.executableURL = URL(fileURLWithPath: gitPath)
                process.arguments = arguments
                process.currentDirectoryURL = URL(fileURLWithPath: directory)
                var env = environment
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["GIT_OPTIONAL_LOCKS"] = "0"
                process.environment = env
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: (-1, "\(error)"))
                    return
                }
                let expired = OnceFlag()
                let watchdog = DispatchWorkItem {
                    guard process.isRunning, expired.claim() else { return }
                    process.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + max(1, timeout), execute: watchdog)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                watchdog.cancel()
                if !expired.claim() {
                    continuation.resume(returning: (-1, "git \(arguments.first ?? "") took longer than \(Int(timeout)) seconds"))
                    return
                }
                continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
        }
    }

    // MARK: Webhooks

    /// `POST /hooks/<automation id>` with `Authorization: Bearer <the automation's webhook token>`.
    /// The body (text, or JSON) becomes `{{input}}`.
    func handleWebhook(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.method == "POST" else { return HTTPResponse(status: 405, headers: [("Allow", "POST")], body: Data()) }
        let id = String(request.path.dropFirst("/hooks/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let automation = await DaemonQueue.run { try? self.store.automation(id: id) }
        guard let automation, automation.trigger == .webhook,
              let expected = webhookToken(for: automation.id),
              let token = MCPHTTPEndpoint.bearerToken(request.header("authorization")),
              MCPHTTPEndpoint.constantTimeEquals(token, expected) else {
            // The same answer for unknown automations and wrong tokens.
            return .json(401, ["error": "unauthorized"])
        }
        guard automation.enabled else { return .json(409, ["error": "paused"]) }
        let input = String(decoding: request.body.prefix(64 * 1024), as: UTF8.self)
        do {
            let run = try await DaemonQueue.run { try self.start(automation, trigger: "webhook", input: input) }
            return .json(run.status == .skipped ? 409 : 202, ["run_id": .string(run.id), "status": .string(run.status.rawValue)])
        } catch {
            return .json(500, ["error": .string((error as? AgentError)?.description ?? "\(error)")])
        }
    }
}

// MARK: - Folder watching

/// Watches a folder tree with FSEvents and reports changed files after things settle.
final class FileWatcher: @unchecked Sendable {
    let path: String
    let debounce: TimeInterval
    let ignoring: [String]
    private let onChange: ([String]) -> Void
    private var stream: FSEventStreamRef?
    private var pending = Set<String>()
    private var flush: DispatchWorkItem?

    init(path: String, debounce: TimeInterval, ignoring: [String], onChange: @escaping ([String]) -> Void) {
        self.path = path
        self.debounce = debounce
        self.ignoring = ignoring
        self.onChange = onChange
    }

    /// Starts watching; callbacks arrive on the state queue.
    func start() -> Bool {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil,
                                           release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = unsafeBitCast(paths, to: NSArray.self)
            var changed: [String] = []
            for index in 0..<count {
                if let path = array[index] as? String { changed.append(path) }
            }
            watcher.received(changed)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags) else {
            return false
        }
        FSEventStreamSetDispatchQueue(stream, DaemonQueue.state)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return false
        }
        self.stream = stream
        return true
    }

    private func received(_ paths: [String]) {
        for path in paths where !Self.isNoise(path) && !ignoring.contains(where: { path.hasPrefix($0) }) {
            pending.insert(path)
        }
        guard !pending.isEmpty else { return }
        flush?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.pending.isEmpty else { return }
            let files = self.pending.sorted()
            self.pending.removeAll()
            self.onChange(files)
        }
        flush = work
        DaemonQueue.state.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    /// Version-control internals and editor droppings aren't changes anyone means.
    static func isNoise(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        if components.contains(where: { $0 == ".git" || $0 == "node_modules" || $0 == ".build" || $0 == "DerivedData" }) {
            return true
        }
        let name = components.last.map(String.init) ?? ""
        return name == ".DS_Store" || name.hasSuffix("~") || name.hasSuffix(".swp") || name.hasPrefix(".#")
    }

    func stop() {
        flush?.cancel()
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}
