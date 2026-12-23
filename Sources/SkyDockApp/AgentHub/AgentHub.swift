import AppKit
import Combine
import SwiftUI
import SkyDockKit

/// An automation as the agent service describes it: its settings plus schedule and run state.
struct HubAutomation: Identifiable, Equatable {
    var automation: Automation
    var nextRunAt: Date?
    var activeRunID: String?
    var lastRun: AutomationRun?
    var webhookURL: String?
    var webhookToken: String?

    var id: String { automation.id }

    init(automation: Automation, nextRunAt: Date? = nil, activeRunID: String? = nil, lastRun: AutomationRun? = nil,
         webhookURL: String? = nil, webhookToken: String? = nil) {
        self.automation = automation
        self.nextRunAt = nextRunAt
        self.activeRunID = activeRunID
        self.lastRun = lastRun
        self.webhookURL = webhookURL
        self.webhookToken = webhookToken
    }

    init?(json: JSONValue) {
        guard let automation = try? json.decode(Automation.self) else { return nil }
        self.automation = automation
        nextRunAt = json["nextRunAt"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
        activeRunID = json["activeRunID"]?.stringValue
        lastRun = json["lastRun"].flatMap { try? $0.decode(AutomationRun.self) }
        webhookURL = json["webhookURL"]?.stringValue
        webhookToken = json["webhookToken"]?.stringValue
    }

    var isRunning: Bool { activeRunID != nil }
}

/// Something that happened in a chat, for open chat views.
enum HubStreamEvent {
    case event(SessionEvent)
    /// Streamed text or thought, before it is saved as an event.
    case delta(sessionID: String, kind: String, text: String)
    /// A tool call's progress (title or status changed).
    case tool(sessionID: String, call: JSONValue)
    case run(AutomationRun)
    /// What a chat's agent reported spending (context and cost).
    case usage(sessionID: String, usage: ChatUsage)
    /// Shared notes, artifacts or handoffs changed (`area`: memory, artifacts or handoff).
    case context(area: String, scope: String?, scopeID: String?)
}

/// The app's side of the agent service: one long-lived connection over
/// `~/.skydock/daemon.sock` that streams chats, approvals and automations into the island.
/// Everything here runs on the main thread (the connection delivers on the main queue).
final class AgentHub: ObservableObject {
    enum Connection: Equatable {
        case off
        case connecting
        case connected
        case failed(String)
    }

    @Published private(set) var connection: Connection = .off
    @Published private(set) var daemon: DaemonStatus?
    @Published private(set) var daemonVersion: String?
    @Published private(set) var chats: [ChatSession] = []
    @Published private(set) var pending: [PermissionRequest] = []
    @Published private(set) var providers: [ProviderStatus] = []
    /// Each agent's saved settings: its sign-in for chats and automations, its default model.
    @Published private(set) var agentSettings: [AgentProvider: ProviderSettings] = [:]
    /// SkyDock installs and updates the agents' adapters by itself (Settings → AI → Agents).
    @Published private(set) var autoInstallAdapters = true
    @Published private(set) var automations: [HubAutomation] = []
    /// Project settings by folder (see `ProjectSettings`).
    @Published private(set) var projects: [String: ProjectSettings] = [:]
    /// Bumped when MCP servers, profiles or remote agents change, so settings reload them.
    @Published private(set) var configVersion = 0
    /// Goes up with each request the LLM gateway answers, for its Settings page.
    @Published private(set) var gatewayActivity = 0
    /// A message about the service for Settings (login item approval, start failures).
    @Published private(set) var note: String?
    /// When the request at the front of the queue appeared (Allow is armed 0.8 s later).
    @Published private(set) var frontShownAt = Date.distantPast

    let stream = PassthroughSubject<HubStreamEvent, Never>()

    /// Opens the chat window: a chat id, or nil for the list. Set by `AppServices`.
    var openChatHandler: ((String?) -> Void)?
    /// Opens the chat window on a new chat with these files attached.
    var composeHandler: (([URL]) -> Void)?
    /// Opens the chat window on a chat with these files added to its message box.
    var attachHandler: ((String, [URL]) -> Void)?
    /// Opens the chat window's automations: one automation, or nil for a new one.
    var openAutomationsHandler: ((String?) -> Void)?
    /// Called when the automations change (the app registers their keyboard shortcuts).
    var onAutomationsChanged: (([HubAutomation]) -> Void)?
    /// A chat finished a turn (usage numbers may have changed).
    var onTurnFinished: (() -> Void)?

    static let activityID = "agent-hub"
    /// Allow is ignored this long after a request appears, so a ⌘↵ meant for another app
    /// can't approve something the person hasn't seen.
    static let armingDelay: TimeInterval = 0.8

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var link: DaemonConnection?
    private var wanted = false
    private var retryDelay: TimeInterval = 1
    private var retryWork: DispatchWorkItem?
    private var statusTimer: Timer?
    private var restartRequested = false
    private let launchQueue = DispatchQueue(label: "app.skydock.hub.launch", qos: .userInitiated)

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    // MARK: Lifecycle

    var isConnected: Bool { connection == .connected }

    /// Starts the service if needed and connects to it.
    func start() {
        guard !wanted else { return }
        wanted = true
        retryDelay = 1
        connect()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.refreshStatus() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    /// Disconnects. With `stopService`, also stops the service and removes the login item:
    /// running chats and automations stop with it.
    func stop(stopService: Bool) {
        wanted = false
        retryWork?.cancel()
        statusTimer?.invalidate()
        statusTimer = nil
        disconnect()
        if stopService {
            launchQueue.async {
                // Unregistering first, so launchd doesn't start it again.
                DaemonLauncher.unregister()
                _ = try? DaemonConnection.oneShot(DaemonMethod.shutdown, [:], timeout: 3)
            }
        }
        connection = .off
        chats = []
        pending = []
        automations = []
        daemon = nil
        updateIsland()
    }

    /// Stops the service and starts it again (a new binary after an update, or a stuck agent).
    func restartService() {
        guard let link else {
            reconnectSoon(after: 0)
            return
        }
        connection = .connecting
        link.peer.request(DaemonMethod.shutdown, params: ["restart": true], timeout: 3) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.reconnectSoon(after: 0) }
        }
    }

    private func connect() {
        guard wanted, link == nil else { return }
        connection = .connecting
        launchQueue.async { [weak self] in
            do {
                let note = try DaemonLauncher.ensureRunning()
                let link = try DaemonConnection.connect(label: "app", handlerQueue: .main)
                DispatchQueue.main.async {
                    guard let self else { link.close(); return }
                    self.note = note
                    self.attach(link)
                }
            } catch {
                let message = (error as? DaemonLauncher.LaunchError)?.description
                    ?? (error as? DaemonConnectionError)?.description ?? "\(error)"
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.connection = .failed(message)
                    self.reconnectSoon()
                }
            }
        }
    }

    private func attach(_ link: DaemonConnection) {
        guard wanted else { link.close(); return }
        self.link = link
        link.peer.onNotification = { [weak self] method, params in
            guard method == "event", let params else { return }
            self?.handle(event: params)
        }
        link.peer.onClose = { [weak self] in
            DispatchQueue.main.async { self?.linkClosed(link) }
        }
        link.start()
        call(DaemonMethod.hello) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(hello):
                self.daemonVersion = hello["version"]?.stringValue
                if self.needsRestart(hello) { return }
                self.subscribe()
            case let .failure(error):
                self.connection = .failed("\(error)")
                link.close()
            }
        }
    }

    /// A service from another SkyDock version: restart it so the bundled one takes over.
    /// A different protocol restarts at once; a different build waits until nothing runs.
    private func needsRestart(_ hello: JSONValue) -> Bool {
        let protocolVersion = hello["protocolVersion"]?.intValue ?? 0
        let sameBuild = hello["version"]?.stringValue == SkyDockInfo.version && hello["build"]?.stringValue == SkyDockInfo.build
        if protocolVersion == DaemonProtocol.version && sameBuild { return false }
        if protocolVersion == DaemonProtocol.version {
            // Same protocol: carry on, and restart later once nothing is running.
            restartRequested = true
            return false
        }
        guard !restartRequested else {
            connection = .failed("SkyDock's agent service is a different version and didn't restart. Quit SkyDock and open it again.")
            return true
        }
        restartRequested = true
        Log.app.info("Restarting the agent service for protocol \(DaemonProtocol.version)")
        restartService()
        return true
    }

    private func subscribe() {
        call(DaemonMethod.subscribe) { [weak self] result in
            guard let self else { return }
            guard case let .success(value) = result else {
                self.connection = .failed("SkyDock couldn't follow the agent service.")
                return
            }
            self.connection = .connected
            self.retryDelay = 1
            self.pending = (try? value["pending"]?.decode([PermissionRequest].self)) ?? []
            self.daemon = try? value["status"]?.decode(DaemonStatus.self)
            self.reloadChats()
            self.reloadProviders()
            self.reloadAutomations()
            self.reloadProjects()
            self.configVersion += 1
            self.frontChanged()
            self.updateIsland()
        }
    }

    private func linkClosed(_ closed: DaemonConnection) {
        guard link === closed else { return }
        link = nil
        guard wanted else { return }
        connection = .connecting
        reconnectSoon()
    }

    private func disconnect() {
        let old = link
        link = nil
        old?.peer.onClose = nil
        old?.close()
    }

    private func reconnectSoon(after delay: TimeInterval? = nil) {
        guard wanted else { return }
        disconnect()
        retryWork?.cancel()
        let wait = delay ?? retryDelay
        retryDelay = min(retryDelay * 2, 30)
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    // MARK: Calls

    /// Sends a request; the completion runs on the main thread.
    func call(_ method: String, _ params: JSONValue = [:], timeout: TimeInterval = 30,
              completion: ((Result<JSONValue, Error>) -> Void)? = nil) {
        if let demoResponder {
            let answer = demoResponder(method, params)
            DispatchQueue.main.async {
                completion?(answer.map { .success($0) } ?? .failure(DaemonConnectionError.notRunning))
            }
            return
        }
        guard let link else {
            completion?(.failure(DaemonConnectionError.notRunning))
            return
        }
        link.peer.request(method, params: params, timeout: timeout) { result in
            completion?(result.mapError { $0 as Error })
        }
    }

    /// A short message for an error from the service.
    static func message(for error: Error) -> String {
        if let error = error as? JSONRPCError { return error.message }
        if let error = error as? DaemonConnectionError { return error.description }
        return "\(error)"
    }

    // MARK: Loading

    func reloadChats() {
        call(DaemonMethod.sessionsList, ["includeArchived": true, "limit": 1000]) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            self.chats = (try? value["sessions"]?.decode([ChatSession].self)) ?? []
            self.updateIsland()
        }
    }

    func reloadProviders() {
        call(DaemonMethod.providersStatus) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            self.providers = (try? value["providers"]?.decode([ProviderStatus].self)) ?? []
            self.autoInstallAdapters = value["autoInstall"]?.boolValue ?? true
        }
        call(DaemonMethod.providersSettings) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            let list = (try? value["settings"]?.decode([ProviderSettings].self)) ?? []
            self.agentSettings = Dictionary(list.map { ($0.provider, $0) }, uniquingKeysWith: { _, last in last })
        }
    }

    /// An agent's settings as saved, or the defaults.
    func settings(for provider: AgentProvider) -> ProviderSettings {
        agentSettings[provider] ?? ProviderSettings(provider: provider)
    }

    /// True when the agent's chats send every request to one of SkyDock's models, so its own
    /// model list doesn't apply.
    func usesPinnedSkyDockModel(_ provider: AgentProvider) -> Bool {
        let settings = settings(for: provider)
        return settings.chatAuth == .gateway
            && (settings.gatewayModel != nil || ProviderCatalog.profile(for: provider).defaultGatewayModel != nil)
    }

    /// What an agent's chats run on, in a few words: "SkyDock's models (smart)", "Claude's sign-in".
    func chatModelsSummary(for provider: AgentProvider) -> String {
        let settings = settings(for: provider)
        let profile = ProviderCatalog.profile(for: provider)
        let hasKey = providers.first { $0.provider == provider }?.hasAPIKey == true
        switch settings.chatAuth {
        case .gateway:
            if let model = settings.gatewayModel ?? profile.defaultGatewayModel {
                return "SkyDock's models (\(GatewayChat.label(forModel: model)))"
            }
            return "SkyDock's models (\(provider.agentName)'s own)"
        case .subscription: return "\(provider.agentName)'s own sign-in"
        case .apiKey: return "Your \(provider.displayName) API key"
        case .auto: return hasKey ? "Your \(provider.displayName) API key" : "\(provider.agentName)'s own sign-in"
        }
    }

    /// Installs (or reinstalls) SkyDock's adapter for a provider; progress arrives as provider updates.
    func installAdapter(_ provider: AgentProvider, force: Bool = false) {
        call(DaemonMethod.providersInstall, ["provider": .string(provider.rawValue), "force": .bool(force)],
             timeout: 3600) { [weak self] result in
            if case let .failure(error) = result { self?.reportError("Couldn't install \(provider.agentName)", error) }
            self?.reloadProviders()
        }
    }

    func setAutoInstallAdapters(_ on: Bool) {
        autoInstallAdapters = on
        call(DaemonMethod.providersSetAutoInstall, ["enabled": .bool(on)]) { [weak self] _ in self?.reloadProviders() }
    }

    func reloadAutomations() {
        call(DaemonMethod.automationsList) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            self.automations = (value["automations"]?.arrayValue ?? []).compactMap(HubAutomation.init(json:))
            self.onAutomationsChanged?(self.automations)
        }
    }

    func reloadProjects() {
        call(DaemonMethod.projectsList) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            let list = (try? value["projects"]?.decode([ProjectSettings].self)) ?? []
            self.projects = Dictionary(list.map { ($0.path, $0) }, uniquingKeysWith: { _, last in last })
        }
    }

    func project(for path: String) -> ProjectSettings? {
        guard path.hasPrefix("/") else { return nil }
        return projects[WorkspacePolicy.resolved(path)]
    }

    /// Saves a folder's project settings; the completion gets an error message, or nil.
    func saveProject(_ project: ProjectSettings, completion: @escaping (String?) -> Void) {
        guard let json = try? JSONValue(encoding: project) else {
            completion("SkyDock couldn't save the project settings.")
            return
        }
        call(DaemonMethod.projectsSet, ["project": json]) { [weak self] result in
            switch result {
            case .success:
                self?.reloadProjects()
                completion(nil)
            case let .failure(error):
                completion(AgentHub.message(for: error))
            }
        }
    }

    func refreshStatus() {
        guard isConnected else { return }
        call(DaemonMethod.status) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            self.daemon = try? value.decode(DaemonStatus.self)
            self.restartIfIdleAndOutdated()
        }
    }

    private func restartIfIdleAndOutdated() {
        guard restartRequested, let daemon, daemon.protocolVersion == DaemonProtocol.version,
              daemon.version != SkyDockInfo.version || daemon.build != SkyDockInfo.build,
              daemon.runningChats == 0, daemon.waitingChats == 0,
              !automations.contains(where: \.isRunning) else { return }
        Log.app.info("Restarting the idle agent service to update it")
        restartService()
    }

    // MARK: Events

    private func handle(event params: JSONValue) {
        guard let type = params["type"]?.stringValue else { return }
        switch type {
        case DaemonEventType.sessionUpdated:
            if let chat = try? params["session"]?.decode(ChatSession.self) { upsert(chat) }
        case DaemonEventType.sessionDeleted:
            if let id = params["id"]?.stringValue {
                chats.removeAll { $0.id == id }
                removePending { $0.sessionID == id }
                updateIsland()
            }
        case DaemonEventType.sessionEvent:
            if let event = try? params["event"]?.decode(SessionEvent.self) {
                stream.send(.event(event))
                if event.kind == .turnEnd { onTurnFinished?() }
            }
        case DaemonEventType.sessionDelta:
            guard let id = params["sessionID"]?.stringValue, let kind = params["kind"]?.stringValue else { return }
            if kind == "tool", let call = params["tool"] {
                stream.send(.tool(sessionID: id, call: call))
            } else if let text = params["text"]?.stringValue {
                stream.send(.delta(sessionID: id, kind: kind, text: text))
            }
        case DaemonEventType.permissionRequested:
            guard let request = try? params["request"]?.decode(PermissionRequest.self),
                  !pending.contains(where: { $0.id == request.id }) else { return }
            let wasEmpty = pending.isEmpty
            pending.append(request)
            pending.sort { $0.createdAt < $1.createdAt }
            if wasEmpty { frontChanged() }
            announce(request)
            updateIsland()
        case DaemonEventType.permissionResolved:
            if let id = params["requestId"]?.stringValue {
                removePending { $0.id == id }
                updateIsland()
            }
        case DaemonEventType.toast:
            toast(params)
        case DaemonEventType.notify:
            notify(params)
        case DaemonEventType.automationUpdated:
            if let item = params["automation"].flatMap(HubAutomation.init(json:)) {
                if let index = automations.firstIndex(where: { $0.id == item.id }) {
                    automations[index] = item
                } else {
                    automations.append(item)
                    automations.sort { $0.automation.name.localizedCaseInsensitiveCompare($1.automation.name) == .orderedAscending }
                }
                onAutomationsChanged?(automations)
            }
        case DaemonEventType.automationDeleted:
            if let id = params["id"]?.stringValue {
                automations.removeAll { $0.id == id }
                onAutomationsChanged?(automations)
            }
        case DaemonEventType.automationRun:
            if let run = try? params["run"]?.decode(AutomationRun.self) { stream.send(.run(run)) }
        case DaemonEventType.providersUpdated:
            if let status = try? params["provider"]?.decode(ProviderStatus.self) {
                if let index = providers.firstIndex(where: { $0.provider == status.provider }) {
                    providers[index] = status
                } else {
                    providers.append(status)
                }
            } else {
                reloadProviders()
            }
        case DaemonEventType.configUpdated:
            configVersion += 1
        case DaemonEventType.gatewayRequest:
            gatewayActivity += 1
        case DaemonEventType.sessionUsage:
            if let id = params["sessionID"]?.stringValue, let usage = try? params["usage"]?.decode(ChatUsage.self) {
                stream.send(.usage(sessionID: id, usage: usage))
            }
        case DaemonEventType.contextUpdated:
            stream.send(.context(area: params["area"]?.stringValue ?? "", scope: params["scope"]?.stringValue,
                                 scopeID: params["scopeID"]?.stringValue))
        default:
            break
        }
    }

    private func upsert(_ chat: ChatSession) {
        if let index = chats.firstIndex(where: { $0.id == chat.id }) {
            chats[index] = chat
        } else {
            chats.append(chat)
        }
        chats.sort { $0.updatedAt > $1.updatedAt }
        updateIsland()
    }

    private func removePending(where match: (PermissionRequest) -> Bool) {
        let front = pending.first?.id
        pending.removeAll(where: match)
        if pending.first?.id != front { frontChanged() }
    }

    private func frontChanged() {
        frontShownAt = Date()
    }

    // MARK: Approvals

    /// The request the island shows: the oldest one.
    var frontRequest: PermissionRequest? { pending.first }

    var isFrontArmed: Bool { Date().timeIntervalSince(frontShownAt) >= Self.armingDelay }

    /// Answers a request. Allow is ignored until the request has been on screen for a moment.
    func respond(_ request: PermissionRequest, _ decision: PermissionDecision, fromShortcut: Bool = false) {
        if decision != .deny, request.id == frontRequest?.id, !isFrontArmed { return }
        removePending { $0.id == request.id }
        updateIsland()
        call(DaemonMethod.permissionsRespond, ["requestId": .string(request.id), "decision": .string(decision.rawValue)]) { [weak self] result in
            if case let .failure(error) = result {
                self?.activities.post(Banner(key: "hub:approval", leading: .symbol("exclamationmark.triangle.fill", .warning),
                                             title: "Couldn't answer the request", body: Self.message(for: error), style: .error))
            }
        }
        Feedback.haptic(settings.prefs.hapticFeedback && fromShortcut)
    }

    /// Answers the request at the front of the queue (the island's keyboard shortcuts).
    func respondToFront(_ decision: PermissionDecision) {
        guard let request = frontRequest else { return }
        respond(request, decision, fromShortcut: true)
    }

    private func announce(_ request: PermissionRequest) {
        let prefs = settings.prefs
        guard prefs.isActivityEnabled(.agent), prefs.agentNotifyOnWaiting else { return }
        Feedback.sound("Ping", enabled: prefs.agentSound)
        Feedback.haptic(prefs.hapticFeedback)
    }

    // MARK: Island

    /// Counts for the compact island and the Agents tab.
    var runningCount: Int { chats.filter { $0.status == .running && !hasPending($0.id) }.count }
    var waitingCount: Int { chats.filter { $0.status == .awaitingApproval || hasPending($0.id) }.count }

    func hasPending(_ chatID: String) -> Bool { pending.contains { $0.sessionID == chatID } }

    private func updateIsland() {
        let approval = settings.prefs.agentHubEnabled ? frontRequest.map {
            ApprovalPrompt(request: $0, position: 1, total: pending.count, shownAt: frontShownAt)
        } : nil
        if activities.approval != approval { activities.approval = approval }

        let waitingIDs = Set(pending.map(\.sessionID))
        let active = chats.filter { $0.status.isActive || waitingIDs.contains($0.id) }
        guard !active.isEmpty, settings.prefs.agentHubEnabled else {
            activities.remove(id: Self.activityID)
            return
        }
        // Waiting chats first, then the most recent: one badge per provider.
        let ordered = active.sorted { lhs, rhs in
            let lw = lhs.status == .awaitingApproval || waitingIDs.contains(lhs.id)
            let rw = rhs.status == .awaitingApproval || waitingIDs.contains(rhs.id)
            return lw != rw ? lw : lhs.updatedAt > rhs.updatedAt
        }
        var badges: [ProviderBadge] = []
        for chat in ordered where !badges.contains(where: { $0.kind == chat.provider.agentKind }) {
            badges.append(ProviderBadge(kind: chat.provider.agentKind,
                                        waiting: chat.status == .awaitingApproval || waitingIDs.contains(chat.id)))
        }
        let running = runningCount
        let waiting = waitingCount
        // The ears already show the counts: the hover line names the chat that matters most.
        let lead = ordered[0]
        let leadWaiting = lead.status == .awaitingApproval || waitingIDs.contains(lead.id)
        var detail = [lead.agentName, lead.projectName]
        if leadWaiting { detail.append("needs you") }
        if ordered.count > 1 { detail.append("+\(ordered.count - 1) more") }
        activities.set(LiveActivity(id: Self.activityID, kind: .agent, leading: .providers(badges),
                                    trailing: .counts(running: running, waiting: waiting),
                                    title: lead.title.isEmpty ? ChatGrouping.countText(running: running, waiting: waiting) : lead.title,
                                    subtitle: detail.joined(separator: " · "),
                                    tab: .agents, glow: waiting > 0 ? .warning : nil,
                                    earWidth: NotchViewModel.wideEarWidth),
                       priority: ActivityKind.agent.defaultPriority + (waiting > 0 ? 6 : 1))
    }

    /// Re-applies the island state after a preference changed.
    func settingsChanged() { updateIsland() }

    // MARK: Banners

    private func toast(_ params: JSONValue) {
        let prefs = settings.prefs
        let style = NotifyStyle(loose: params["style"]?.stringValue)
        guard prefs.isActivityEnabled(.agent) || style == .error else { return }
        if style != .error && !prefs.agentNotifyOnDone { return }
        let sessionID = params["sessionID"]?.stringValue
        let chat = sessionID.flatMap { id in chats.first { $0.id == id } }
        let leading: ActivityLeading = chat.map { .agent($0.provider.agentKind) }
            ?? .symbol(style == .error ? "exclamationmark.triangle.fill" : "sparkles", Color.style(style))
        activities.post(Banner(key: "hub:\(sessionID ?? "toast")", leading: leading,
                               title: params["title"]?.stringValue ?? "Agent update",
                               body: params["body"]?.stringValue, style: style, duration: 4,
                               actionTitle: sessionID == nil ? nil : "View Output",
                               action: sessionID.map { .custom("hub.view:\($0)") }))
        if style == .success { Feedback.sound("Glass", enabled: prefs.agentSound) }
    }

    private func notify(_ params: JSONValue) {
        let style = NotifyStyle(loose: params["style"]?.stringValue)
        let sessionID = params["sessionID"]?.stringValue
        let chat = sessionID.flatMap { id in chats.first { $0.id == id } }
        activities.post(Banner(key: nil, leading: chat.map { .agent($0.provider.agentKind) } ?? .symbol("sparkles", .brandSky),
                               title: params["title"]?.stringValue ?? "Agent", body: params["body"]?.stringValue,
                               style: style, duration: 5,
                               actionTitle: sessionID == nil ? nil : "View Output",
                               action: sessionID.map { .custom("hub.view:\($0)") }))
    }

    // MARK: Demo

    /// Snapshot rendering only: answers calls from sample data instead of the service.
    private var demoResponder: ((String, JSONValue) -> JSONValue?)?

    static let demoModels = [AgentModelInfo(id: "opus", name: "Opus"), AgentModelInfo(id: "sonnet", name: "Sonnet"),
                             AgentModelInfo(id: "haiku", name: "Haiku")]

    /// Sample chats for snapshot rendering; nothing talks to the agent service.
    func loadDemo(approval: Bool, finished: Bool = false) {
        connection = .connected
        let now = Date()
        func chat(_ title: String, _ provider: AgentProvider, _ folder: String, _ status: ChatStatus, _ message: String?,
                  ago: TimeInterval, origin: SessionOrigin = .user) -> ChatSession {
            ChatSession(id: "demo-\(title.hashValue)", title: title, provider: provider, workspacePath: "/Users/dev/" + folder,
                        permissionMode: ProviderCatalog.defaultMode(for: provider),
                        model: provider == .claude ? "sonnet" : nil, status: status, origin: origin,
                        lastMessage: message, updatedAt: now.addingTimeInterval(-ago))
        }
        chats = [
            chat("Fix the flaky checkout test", .claude, "web-dashboard", .awaitingApproval, "Run: npm test -- checkout", ago: 20),
            chat("Add rate limiting to /login", .gpt, "payments-api", .running, "Editing src/middleware/limit.ts", ago: 45),
            chat("Summarize open issues", .gemini, "docs", .running, "Reading 38 issues", ago: 90),
            chat("Nightly review", .claude, "payments-api", .idle, "No risky changes since yesterday.", ago: 3600 * 7,
                 origin: .automation),
            chat("Upgrade to Swift 6", .gpt, "web-dashboard", .idle, "All targets build; 2 warnings left.", ago: 86_400 * 2),
            // A chat with a model through the gateway: no folder.
            ChatSession(id: Self.demoGatewayChatID, title: "Explain HTTP/3 in two paragraphs", provider: .claude, transport: .llm,
                        workspacePath: "", model: "skydock/smart", lastMessage: "HTTP/3 keeps HTTP's meaning but moves it onto QUIC…",
                        updatedAt: now.addingTimeInterval(-300)),
        ]
        pending = approval ? [Self.demoRequest(chats[0].id)] : []
        frontShownAt = .distantPast
        let review = Automation(id: "demo-review", name: "Nightly review", provider: .claude, workspacePath: "/Users/dev/payments-api",
                                promptTemplate: "Review today's commits in {{project}}.", trigger: .cron,
                                triggerConfig: ["expression": "0 18 * * 1-5"])
        let triage = Automation(id: "demo-triage", name: "Triage new logs", provider: .gemini, workspacePath: "/Users/dev/web-dashboard",
                                promptTemplate: "Explain the new errors in {{changed_files}}.", trigger: .fsevent,
                                triggerConfig: ["path": "/Users/dev/web-dashboard/logs"])
        automations = [
            HubAutomation(automation: review, nextRunAt: now.addingTimeInterval(5400),
                          lastRun: AutomationRun(automationID: review.id, trigger: "cron", status: .succeeded,
                                                 startedAt: now.addingTimeInterval(-86_400), finishedAt: now.addingTimeInterval(-86_000))),
            HubAutomation(automation: triage, activeRunID: "demo-run",
                          lastRun: AutomationRun(id: "demo-run", automationID: triage.id, trigger: "fsevent", status: .running,
                                                 startedAt: now.addingTimeInterval(-30))),
        ]
        let tested: [AgentProvider: String] = [.claude: "0.117.1", .gpt: "2.15.0", .gemini: "0.73.0"]
        providers = AgentProvider.allCases.map {
            let adapter = tested[$0].map { AdapterStatus(source: .skydock, installedVersion: $0, testedVersion: $0) }
                ?? AdapterStatus(source: .system)
            return ProviderStatus(provider: $0, state: .ready, version: tested[$0] ?? "1.0", hasAPIKey: $0 == .gemini || $0 == .antigravity,
                                  models: $0 == .claude ? Self.demoModels : [], adapter: adapter,
                                  installHint: ProviderCatalog.profile(for: $0).installHint)
        }
        projects = [Self.demoProject.path: Self.demoProject]
        demoResponder = Self.demoResponses(chats: chats, request: pending.first ?? Self.demoRequest(chats[0].id), now: now)
        updateIsland()
        if finished {
            toast(["sessionID": .string(chats[3].id), "title": "Claude finished",
                   "body": "payments-api · No risky changes since yesterday.", "style": "success"])
        }
    }

    static let demoGatewayChatID = "demo-gateway-chat"

    static let demoProject = ProjectSettings(
        path: "/Users/dev/web-dashboard",
        instructions: "Use pnpm, not npm. Run `pnpm test` before you say you're done.\nKeep components in src/components, one per file, with a story next to each.\nAsk before adding a dependency.",
        provider: .claude, model: "sonnet", permissionMode: "acceptEdits")

    private static func demoRequest(_ sessionID: String) -> PermissionRequest {
        PermissionRequest(id: "demo-request", sessionID: sessionID, provider: .claude, project: "web-dashboard",
                          action: "Run: npm test -- checkout", detail: "npm test -- checkout --runInBand",
                          toolKind: "execute", options: [
                            PermissionOption(id: "allow", name: "Allow", kind: "allow_once"),
                            PermissionOption(id: "always", name: "Always allow", kind: "allow_always"),
                            PermissionOption(id: "reject", name: "Reject", kind: "reject_once"),
                          ])
    }

    /// What the service would answer for the sample chats and automations.
    private static func demoResponses(chats: [ChatSession], request: PermissionRequest,
                                      now: Date) -> (String, JSONValue) -> JSONValue? {
        let chatID = chats[0].id
        func event(_ seq: Int, _ kind: SessionEventKind, _ payload: JSONValue) -> SessionEvent {
            SessionEvent(id: Int64(seq), sessionID: chatID, seq: seq, kind: kind, payload: payload,
                         ts: now.addingTimeInterval(Double(seq - 12) * 9))
        }
        let answer = "### Why it fails\n\n"
            + "The test and `cart.test.ts` both use **the same cart store**, and Jest runs them in parallel. "
            + "When `cart.test.ts` clears the cart first, checkout sees an empty cart.\n\n"
            + "The fix is to give each test its own store:\n\n"
            + "```ts\nbeforeEach(() => {\n  store = createCartStore()\n})\n```\n\n"
            + "- Fails about **1 run in 5** before the fix\n- Passed 20 runs in a row after it\n"
        let events: [SessionEvent] = [
            event(1, .userPrompt, ["text": "The checkout test fails about one run in five on CI. Find out why and fix it.",
                                   "attachments": [["name": "ci-log.txt"]]]),
            event(2, .thoughtChunk, ["text": "A test that fails only sometimes usually waits on a timer or shares state with another test."]),
            event(3, .plan, ["entries": [
                ["content": "Reproduce the failure locally", "status": "completed"],
                ["content": "Find the shared state", "status": "in_progress"],
                ["content": "Fix it and run the suite three times", "status": "pending"],
            ]]),
            event(4, .toolCall, ["toolCallId": "t1", "title": "Read checkout.test.ts", "kind": "read", "status": "completed",
                                 "locations": ["src/checkout/checkout.test.ts"]]),
            event(5, .toolCall, ["toolCallId": "t2", "title": "Search for “clearCart”", "kind": "search", "status": "completed",
                                 "output": "src/checkout/cart.ts:42\nsrc/checkout/checkout.test.ts:18"]),
            event(6, .textChunk, ["text": .string(answer)]),
            event(7, .toolCall, ["toolCallId": "t3", "title": "Edit checkout.test.ts", "kind": "edit", "status": "completed",
                                 "locations": ["src/checkout/checkout.test.ts"], "diffs": [demoDiff.json]]),
            event(8, .permissionRequest, (try? JSONValue(encoding: request)) ?? [:]),
        ]
        let runs: [AutomationRun] = [
            AutomationRun(id: "demo-run-3", automationID: "demo-review", sessionID: chats[3].id, trigger: "cron", status: .succeeded,
                          startedAt: now.addingTimeInterval(-86_400), finishedAt: now.addingTimeInterval(-86_000),
                          summary: "No risky changes since yesterday."),
            AutomationRun(id: "demo-run-2", automationID: "demo-review", trigger: "manual", status: .failed,
                          startedAt: now.addingTimeInterval(-86_400 * 2), finishedAt: now.addingTimeInterval(-86_400 * 2 + 900),
                          error: "Stopped after the 15-minute time limit."),
            AutomationRun(id: "demo-run-1", automationID: "demo-review", sessionID: chats[3].id, trigger: "cron", status: .succeeded,
                          startedAt: now.addingTimeInterval(-86_400 * 3), finishedAt: now.addingTimeInterval(-86_400 * 3 + 300),
                          summary: "Two commits touch refunds; both have tests."),
        ]
        let profile = MCPProfile(id: "demo-profile", name: "Everyday", isDefault: true)
        let gatewayEvents = demoGatewayChatEvents(now: now)
        return { method, params in
            switch method {
            case DaemonMethod.sessionsEvents where params["id"]?.stringValue == demoGatewayChatID:
                return ["events": (try? JSONValue(encoding: gatewayEvents)) ?? [], "live": ["text": "", "thought": ""]]
            case DaemonMethod.sessionsGet where params["id"]?.stringValue == demoGatewayChatID:
                let usage = ChatUsage(contextTokens: 1_420, costAmount: 0.0061, costCurrency: "USD")
                return ["modes": [], "models": (try? JSONValue(encoding: GatewayChat.models(demoGatewayConfig()))) ?? [],
                        "usage": (try? JSONValue(encoding: usage)) ?? .null]
            case DaemonMethod.sessionsEvents:
                guard params["id"]?.stringValue == chatID else { return ["events": [], "live": [:]] }
                return ["events": (try? JSONValue(encoding: events)) ?? [], "live": ["text": "", "thought": ""]]
            case DaemonMethod.sessionsGet:
                let usage = ChatUsage(contextTokens: 41_200, contextSize: 200_000, costAmount: 0.42, costCurrency: "USD")
                return ["modes": (try? JSONValue(encoding: ProviderCatalog.profile(for: .claude).knownModes)) ?? [],
                        "models": (try? JSONValue(encoding: demoModels)) ?? [],
                        "usage": params["id"]?.stringValue == chatID ? ((try? JSONValue(encoding: usage)) ?? .null) : .null]
            case DaemonMethod.memoryList:
                return ["entries": (try? JSONValue(encoding: demoNotes(now: now))) ?? []]
            case DaemonMethod.artifactsList:
                return ["artifacts": (try? JSONValue(encoding: demoArtifacts(now: now))) ?? []]
            case DaemonMethod.sessionsHandoff:
                return ["markdown": .string(demoCapsule)]
            case DaemonMethod.automationsRuns:
                return ["runs": (try? JSONValue(encoding: runs)) ?? []]
            case DaemonMethod.mcpProfilesList:
                return ["profiles": (try? JSONValue(encoding: [profile])) ?? []]
            case DaemonMethod.a2aAgentsList:
                return ["agents": []]
            case DaemonMethod.gatewayStatus:
                return demoGateway(now: now)
            case DaemonMethod.gatewayToken:
                return ["token": "sdg_demo0000000000000000000000000000000000", "url": "http://127.0.0.1:4141/v1"]
            case DaemonMethod.gatewayRequests:
                return ["requests": (try? JSONValue(encoding: demoGatewayRequests(now: now))) ?? []]
            case DaemonMethod.gatewayUsage:
                let window = params["window"]?.stringValue.flatMap(GatewayUsageWindow.init(loose:)) ?? .day
                let report = GatewayUsageReport.make(demoGatewayHistory(now: now), window: window, now: now)
                return ["report": (try? JSONValue(encoding: report)) ?? .null]
            default:
                return nil
            }
        }
    }

    /// A code block for snapshots: Swift with a comment, strings, numbers and types.
    static let demoCode = """
        // Retries a request with a growing delay.
        func fetch(_ url: URL, attempts: Int = 3) async throws -> Data {
            for attempt in 1...attempts {
                do {
                    let (data, _) = try await URLSession.shared.data(from: url)
                    return data
                } catch where attempt < attempts {
                    try await Task.sleep(for: .seconds(0.5 * Double(attempt)))
                }
            }
            throw URLError(.timedOut, userInfo: ["url": url.absoluteString])
        }
        """

    /// The demo chat's edit: each test gets its own cart store.
    static let demoDiff = FileDiff(path: "src/checkout/checkout.test.ts", oldText: """
        import { createCartStore } from "./cart"
        import { checkout } from "./checkout"

        const store = createCartStore()

        describe("checkout", () => {
          it("charges the cart total", async () => {
            store.add({ sku: "tea", price: 4.5 })
            const receipt = await checkout(store)
            expect(receipt.total).toBe(4.5)
          })
        })

        """, newText: """
        import { createCartStore, type CartStore } from "./cart"
        import { checkout } from "./checkout"

        let store: CartStore

        // Each test gets its own store: cart.test.ts runs in parallel.
        beforeEach(() => {
          store = createCartStore()
        })

        describe("checkout", () => {
          it("charges the cart total", async () => {
            store.add({ sku: "tea", price: 4.5 })
            const receipt = await checkout(store)
            expect(receipt.total).toBe(4.5)
          })
        })

        """)

    private static func demoGatewayChatEvents(now: Date) -> [SessionEvent] {
        func event(_ seq: Int, _ kind: SessionEventKind, _ payload: JSONValue) -> SessionEvent {
            SessionEvent(id: Int64(100 + seq), sessionID: demoGatewayChatID, seq: seq, kind: kind, payload: payload,
                         ts: now.addingTimeInterval(Double(seq - 4) * 20 - 300))
        }
        let answer = "**HTTP/3 keeps what HTTP means but changes how it travels.** Requests, headers and status codes work as before, "
            + "but instead of TCP it runs on **QUIC**, a transport built on UDP. QUIC sets up encryption and the connection in one "
            + "round trip, and each request gets its own stream, so one lost packet no longer holds up every other request "
            + "(the *head-of-line blocking* HTTP/2 suffers from on TCP).\n\n"
            + "In practice pages load faster on lossy networks such as mobile and Wi-Fi, and a connection survives a change of "
            + "network, because QUIC identifies it by an ID rather than by IP address and port.\n\n"
            + "| | HTTP/2 | HTTP/3 |\n|---|---|---|\n| Transport | TCP + TLS | QUIC (UDP) |\n"
            + "| Setup | 2–3 round trips | 1 (0 when resuming) |\n| A lost packet | Blocks every stream | Blocks one stream |\n"
        return [
            event(1, .userPrompt, ["text": "Explain how HTTP/3 differs from HTTP/2, in two short paragraphs."]),
            event(2, .textChunk, ["text": .string(answer)]),
            event(3, .turnEnd, ["stopReason": "end_turn"]),
        ]
    }

    private static func demoGatewayConfig() -> GatewayConfig {
        var anthropic = GatewayProvider(preset: GatewayPresets.preset("anthropic")!, models: ["claude-sonnet", "claude-haiku"])
        anthropic.limits = GatewayLimits(monthlyBudget: 40)
        anthropic.prices = ["claude-sonnet": GatewayModelPrice(input: 3, output: 15)]
        var groq = GatewayProvider(preset: GatewayPresets.preset("groq")!, models: ["llama-fast"])
        groq.limits = GatewayLimits(requestsPerDay: 1000)
        let config = GatewayConfig(enabled: true, providers: [
            anthropic, groq,
            GatewayProvider(preset: GatewayPresets.preset("openrouter")!, models: []),
            GatewayProvider(preset: GatewayPresets.preset("ollama")!, models: ["qwen-coder"]),
        ], routes: [
            GatewayRoute(name: "fast", targets: [GatewayTarget(provider: "groq", model: "llama-fast"),
                                                 GatewayTarget(provider: "ollama", model: "qwen-coder")]),
            GatewayRoute(name: "smart", targets: [GatewayTarget(provider: "anthropic", model: "claude-sonnet"),
                                                  GatewayTarget(provider: "groq", model: "llama-fast")]),
        ])
        return config
    }

    /// The demo gateway's providers, for snapshots that show them outside the settings page.
    static var demoGatewayProviders: [GatewayProviderInfo] { GatewayStatusInfo(demoGateway(now: Date()))?.providers ?? [] }

    private static func demoGateway(now: Date) -> JSONValue {
        let config = demoGatewayConfig()
        func usage(_ day: Int, cost: Double) -> JSONValue {
            (try? JSONValue(encoding: GatewayProviderUsage(requestsLastMinute: 0, requestsLastDay: day, tokensLastMinute: 0,
                                                           tokensLastDay: day * 900, costToday: cost / 8, costThisMonth: cost,
                                                           coolingDownUntil: nil))) ?? [:]
        }
        let providers: [JSONValue] = config.providers.map { provider in
            .object(dropNils: [
                ("id", .string(provider.id)), ("name", .string(provider.name)), ("preset", .string(provider.preset)),
                ("enabled", .bool(true)), ("isLocal", .bool(provider.isLocal)), ("needsKey", .bool(provider.needsKey)),
                ("keySet", .bool(provider.id != "openrouter")), ("models", .array(provider.models.map(JSONValue.string))),
                ("usage", provider.id == "anthropic" ? usage(46, cost: 12.84) : provider.id == "groq" ? usage(212, cost: 0) : usage(0, cost: 0)),
                ("keysURL", provider.presetInfo?.keysURL.map(JSONValue.string)),
            ])
        }
        return ["enabled": true, "running": true, "port": 4141, "url": "http://127.0.0.1:4141/v1",
                "providers": .array(providers), "config": (try? JSONValue(encoding: config)) ?? [:]]
    }

    private static func demoGatewayRequests(now: Date) -> [GatewayRequestRecord] {
        func record(_ ago: TimeInterval, _ requested: String, _ provider: String, _ model: String, _ tokens: (Int, Int), ms: Int,
                    cost: Double? = nil, attempts: [GatewayAttempt] = []) -> GatewayRequestRecord {
            GatewayRequestRecord(id: "demo-\(ago)", startedAt: now.addingTimeInterval(-ago), durationMs: ms, firstByteMs: ms / 5,
                                 requestedModel: requested, provider: provider, model: model, status: 200, stream: true,
                                 inputTokens: tokens.0, outputTokens: tokens.1, estimated: false, cost: cost,
                                 attempts: attempts + [GatewayAttempt(provider: provider, model: model, outcome: "ok")], error: nil)
        }
        return [
            record(40, "skydock/smart", "anthropic", "claude-sonnet", (2_310, 640), ms: 4_200, cost: 0.0165),
            record(180, "skydock/fast", "ollama", "qwen-coder", (820, 210), ms: 1_900,
                   attempts: [GatewayAttempt(provider: "groq", model: "llama-fast", outcome: "http_429")]),
            record(600, "skydock/fast", "groq", "llama-fast", (1_140, 380), ms: 640),
        ]
    }

    /// A month of made-up gateway traffic for the usage snapshot: busier in working hours,
    /// a few refusals, the same every run.
    private static func demoGatewayHistory(now: Date) -> [GatewayRequestRecord] {
        let models: [(provider: String, model: String, price: Double?, ms: Int)] = [
            ("groq", "llama-fast", nil, 700), ("anthropic", "claude-sonnet", 0.000_009, 4_100),
            ("ollama", "qwen-coder", nil, 2_300), ("openrouter", "deepseek-chat", 0.000_002, 2_600),
        ]
        var records = demoGatewayRequests(now: now)
        var seed: UInt64 = 42
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        for hour in 1..<(30 * 24) {
            let start = now.addingTimeInterval(-Double(hour) * 3600)
            let local = Calendar.current.component(.hour, from: start)
            let busy = (9...18).contains(local) ? 6 : (local >= 22 || local < 7 ? 0 : 2)
            for index in 0..<(busy == 0 ? 0 : next(busy) + 1) {
                let pick = models[next(10) < 5 ? 0 : next(models.count)]
                let input = 400 + next(2_400)
                let output = 80 + next(700)
                let failed = next(40) == 0
                records.append(GatewayRequestRecord(
                    id: "demo-h\(hour)-\(index)", startedAt: start.addingTimeInterval(Double(next(3_500))),
                    durationMs: failed ? 120 : pick.ms + next(900), firstByteMs: failed ? nil : 150 + next(500),
                    requestedModel: "skydock/auto", provider: failed ? nil : pick.provider, model: failed ? nil : pick.model,
                    status: failed ? 429 : 200, stream: true, inputTokens: failed ? 0 : input, outputTokens: failed ? 0 : output,
                    estimated: false, cost: failed ? nil : pick.price.map { Double(input + output * 4) * $0 }, attempts: [],
                    error: failed ? "Every provider was busy or at a limit" : nil))
            }
        }
        return records
    }

    private static func demoNotes(now: Date) -> [MemoryEntry] {
        [
            MemoryEntry(scope: .task, scopeID: "demo-task", key: "Root cause",
                        content: "checkout.test.ts and cart.test.ts share one cart store, and Jest runs them in parallel.",
                        tags: ["testing"], source: "claude", pinned: true, updatedAt: now.addingTimeInterval(-240)),
            MemoryEntry(scope: .workspace, scopeID: "/Users/dev/web-dashboard", key: "Test command",
                        content: "Use `npm test -- --runInBand` for anything that touches the cart store.",
                        source: "user", pinned: true, updatedAt: now.addingTimeInterval(-86_400)),
            MemoryEntry(scope: .workspace, scopeID: "/Users/dev/web-dashboard", key: "Store per test",
                        content: "Each test builds its own store with createCartStore(); never share one across files.",
                        tags: ["conventions"], source: "gpt", version: 2, updatedAt: now.addingTimeInterval(-7_200)),
            MemoryEntry(scope: .global, scopeID: "global", key: "Commit style",
                        content: "Conventional commits in the imperative mood, one change per commit.",
                        source: "user", updatedAt: now.addingTimeInterval(-86_400 * 6)),
        ]
    }

    private static func demoArtifacts(now: Date) -> [ArtifactRecord] {
        [
            ArtifactRecord(scope: .task, scopeID: "demo-task", name: "Flaky checkout test", kind: "plan",
                           summary: "Reproduce, isolate the shared store, fix and run the suite three times.",
                           sizeBytes: 3_240, lineCount: 64, sha256: "", source: "claude", createdAt: now.addingTimeInterval(-300)),
            ArtifactRecord(scope: .workspace, scopeID: "/Users/dev/web-dashboard", name: "ci-failures.log", kind: "log",
                           mimeType: "text/plain", summary: "The last 20 CI runs of the checkout suite.",
                           sizeBytes: 48_900, lineCount: 1_210, sha256: "", source: "gemini",
                           createdAt: now.addingTimeInterval(-86_400 * 2)),
        ]
    }

    private static let demoCapsule = """
        ## SkyDock handoff (from Claude)

        **Objective:** The checkout test fails about one run in five on CI. Find out why and fix it.

        **Where it got to:**
        > Each test now builds its own cart store; the suite passed 20 runs in a row.

        **Workspace:** `/Users/dev/web-dashboard` on branch `fix/checkout-flake`
        Changed files:
        - `src/checkout/checkout.test.ts | 12 ++++++------`

        **Shared notes:**
        - **Root cause**: checkout.test.ts and cart.test.ts share one cart store.

        ## Your task now

        Review the changes so far and point out problems.
        """

    // MARK: Chat actions

    func openChat(_ id: String?) { openChatHandler?(id) }

    func compose(with urls: [URL]) { composeHandler?(urls) }

    func cancel(_ chat: ChatSession) {
        call(DaemonMethod.sessionsCancel, ["id": .string(chat.id)], completion: reportFailure("Couldn't stop the chat"))
    }

    /// A chat with a model answers its last message again.
    func regenerate(_ chat: ChatSession) {
        call(DaemonMethod.sessionsRegenerate, ["id": .string(chat.id)], timeout: 60,
             completion: reportFailure("Couldn't make a new answer"))
    }

    func delete(_ chat: ChatSession) {
        chats.removeAll { $0.id == chat.id }
        updateIsland()
        call(DaemonMethod.sessionsDelete, ["id": .string(chat.id)], completion: reportFailure("Couldn't delete the chat"))
    }

    func archive(_ chat: ChatSession, _ archived: Bool = true) {
        call(DaemonMethod.sessionsArchive, ["id": .string(chat.id), "archived": .bool(archived)],
             completion: reportFailure("Couldn't archive the chat"))
    }

    func rename(_ chat: ChatSession, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        call(DaemonMethod.sessionsRename, ["id": .string(chat.id), "title": .string(trimmed)],
             completion: reportFailure("Couldn't rename the chat"))
    }

    func fork(_ chat: ChatSession, completion: ((ChatSession) -> Void)? = nil) {
        call(DaemonMethod.sessionsFork, ["id": .string(chat.id)], timeout: 120) { [weak self] result in
            switch result {
            case let .success(value):
                if let forked = try? value["session"]?.decode(ChatSession.self) {
                    self?.upsert(forked)
                    completion?(forked)
                }
            case let .failure(error):
                self?.reportError("Couldn't fork the chat", error)
            }
        }
    }

    func resume(_ chat: ChatSession) {
        call(DaemonMethod.sessionsResume, ["id": .string(chat.id)], timeout: 120, completion: reportFailure("Couldn't resume the chat"))
    }

    func setMode(_ chat: ChatSession, _ mode: String) {
        call(DaemonMethod.sessionsSetMode, ["id": .string(chat.id), "mode": .string(mode)], timeout: 60,
             completion: reportFailure("Couldn't change the mode"))
    }

    func setModel(_ chat: ChatSession, _ model: String) {
        call(DaemonMethod.sessionsSetModel, ["id": .string(chat.id), "model": .string(model)], timeout: 60,
             completion: reportFailure("Couldn't change the model"))
    }

    /// Hands a chat's work to another agent. With `preview`, only builds the summary it would send.
    func handoff(_ chat: ChatSession, to target: AgentProvider, instruction: String, model: String? = nil,
                 preview: Bool = false, completion: @escaping (Result<JSONValue, Error>) -> Void) {
        let params: JSONValue = .object(dropNils: [
            ("id", .string(chat.id)), ("to", .string(target.rawValue)), ("instruction", .string(instruction)),
            ("model", model.flatMap { $0.isEmpty ? nil : .string($0) }), ("preview", preview ? true : nil),
        ])
        call(DaemonMethod.sessionsHandoff, params, timeout: preview ? 60 : 120) { [weak self] result in
            if !preview, case let .success(value) = result, let created = try? value["session"]?.decode(ChatSession.self) {
                self?.upsert(created)
            }
            completion(result)
        }
    }

    /// Opens the agent's own sign-in in Terminal (the script the service writes for it).
    func signIn(_ provider: AgentProvider) {
        call(DaemonMethod.providersSignInCommand, ["provider": .string(provider.rawValue)]) { [weak self] result in
            switch result {
            case let .success(value):
                guard let path = value["path"]?.stringValue else { return }
                let script = URL(fileURLWithPath: path)
                guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                    NSWorkspace.shared.open(script)
                    return
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: configuration) { _, error in
                    guard let error else { return }
                    DispatchQueue.main.async { self?.reportError("Couldn't open Terminal", error) }
                }
            case let .failure(error):
                self?.reportError("Couldn't start \(provider.agentName)'s sign-in", error)
            }
        }
    }

    func status(of provider: AgentProvider) -> ProviderStatus? { providers.first { $0.provider == provider } }

    func runAutomation(_ item: HubAutomation, trigger: String = "manual") {
        call(DaemonMethod.automationsRun, ["id": .string(item.id), "trigger": .string(trigger)], timeout: 60) { [weak self] result in
            if case let .failure(error) = result { self?.reportError("\(item.automation.name) didn't start", error) }
        }
    }

    func setAutomation(_ item: HubAutomation, enabled: Bool) {
        var automation = item.automation
        automation.enabled = enabled
        save(automation, completion: nil)
    }

    func save(_ automation: Automation, completion: ((Result<Automation, Error>) -> Void)?) {
        guard let json = try? JSONValue(encoding: automation) else { return }
        call(DaemonMethod.automationsUpsert, ["automation": json], timeout: 60) { [weak self] result in
            switch result {
            case let .success(value):
                if let saved = try? value["automation"]?.decode(Automation.self) { completion?(.success(saved)) }
            case let .failure(error):
                if let completion { completion(.failure(error)) } else { self?.reportError("Couldn't save the automation", error) }
            }
        }
    }

    func cancelRun(_ runID: String) {
        call(DaemonMethod.automationsCancelRun, ["runId": .string(runID)], completion: reportFailure("Couldn't stop the run"))
    }

    private func reportFailure(_ title: String) -> (Result<JSONValue, Error>) -> Void {
        { [weak self] result in
            if case let .failure(error) = result { self?.reportError(title, error) }
        }
    }

    func reportError(_ title: String, _ error: Error) {
        activities.post(Banner(key: "hub:error", leading: .symbol("exclamationmark.triangle.fill", .failure),
                               title: title, body: Self.message(for: error), style: .error, duration: 6))
    }
}
