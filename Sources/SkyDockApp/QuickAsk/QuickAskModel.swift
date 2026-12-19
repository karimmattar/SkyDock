import AppKit
import ApplicationServices
import Combine
import SkyDockKit

/// Quick Ask: a question to a model through the gateway from any app, with the text selected
/// there. The question becomes a chat with no folder, followed here until it is answered, and
/// it can go on in the Agents window. The prompt and the answer's text are built in SkyDockKit
/// (`QuickAsk`, unit-tested).
final class QuickAskModel: ObservableObject {
    enum Phase: Equatable { case asking, answering }

    @Published var question = ""
    @Published private(set) var selection: QuickAsk.Selection?
    /// The selection goes with the question unless it's taken off.
    @Published var includeSelection = true
    /// False when SkyDock may not read the selection (Accessibility is off).
    @Published private(set) var canReadSelection = true
    @Published private(set) var models: [AgentModelInfo] = []
    /// The gateway answered: an empty `models` means no provider was added.
    @Published private(set) var gatewayLoaded = false
    @Published private(set) var modelID: String
    @Published private(set) var phase: Phase = .asking
    @Published private(set) var askedQuestion = ""
    @Published private(set) var askedWithSelection = false
    @Published private(set) var answer = QuickAsk.Answer()
    @Published private(set) var working = false
    @Published private(set) var usage: ChatUsage?
    @Published private(set) var error: String?
    @Published private(set) var sending = false
    @Published private(set) var chatID: String?
    @Published private(set) var focusRequest = 0

    var onContinue: ((String) -> Void)?

    private weak var services: AppServices?
    private var transcript: ChatTranscriptModel?
    private var following = Set<AnyCancellable>()

    init(services: AppServices) {
        self.services = services
        modelID = services.settings.prefs.quickAskModel
    }

    var modelName: String { AgentModelInfo.name(of: modelID, in: models) ?? GatewayChat.label(forModel: modelID) }
    var needsProvider: Bool { gatewayLoaded && models.isEmpty }
    var canAsk: Bool { !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending && !needsProvider }
    var showsSelection: Bool { phase == .asking ? selection != nil && includeSelection : askedWithSelection }

    /// Before the panel shows. A question still being answered stays; otherwise it starts over
    /// with what is selected now.
    func prepareToShow(selection: QuickAsk.Selection?, canReadSelection: Bool) {
        if phase == .answering && (working || sending) {
            focusRequest += 1
            return
        }
        reset()
        self.selection = selection
        self.canReadSelection = canReadSelection
        loadModels()
        focusRequest += 1
    }

    private func reset() {
        following.removeAll()
        transcript = nil
        question = ""
        includeSelection = true
        phase = .asking
        askedQuestion = ""
        askedWithSelection = false
        answer = QuickAsk.Answer()
        working = false
        usage = nil
        error = nil
        sending = false
        chatID = nil
    }

    private func loadModels() {
        services?.hub.call(DaemonMethod.gatewayStatus) { [weak self] result in
            guard let self else { return }
            guard case let .success(value) = result, let status = GatewayStatusInfo(value) else {
                if case let .failure(failure) = result { self.error = AgentHub.message(for: failure) }
                return
            }
            self.models = GatewayChat.models(status.config)
            self.gatewayLoaded = true
            if !self.models.isEmpty, !self.models.contains(where: { $0.id == self.modelID }) {
                self.modelID = GatewayChat.defaultModel
            }
        }
    }

    func choose(model id: String) {
        modelID = id
        services?.settings.prefs.quickAskModel = id
    }

    func ask() {
        guard canAsk, let hub = services?.hub else { return }
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let selection = includeSelection ? selection : nil
        error = nil
        sending = true
        let params: JSONValue = [
            "transport": "llm",
            "model": .string(modelID),
            "prompt": .string(QuickAsk.prompt(question: question, selection: selection)),
            "title": .string(QuickAsk.title(question: question)),
        ]
        hub.call(DaemonMethod.sessionsCreate, params, timeout: 60) { [weak self] result in
            guard let self else { return }
            self.sending = false
            switch result {
            case let .success(value):
                guard let chat = try? value["session"]?.decode(ChatSession.self) else {
                    self.error = "SkyDock's agent service didn't start the chat."
                    return
                }
                self.askedQuestion = question
                self.askedWithSelection = selection != nil
                self.phase = .answering
                self.follow(chat.id, hub: hub)
            case let .failure(failure):
                self.error = AgentHub.message(for: failure)
            }
        }
    }

    private func follow(_ id: String, hub: AgentHub) {
        chatID = id
        working = true
        let transcript = ChatTranscriptModel(chatID: id, hub: hub)
        self.transcript = transcript
        // `rows` changes after the transcript's items do, so they're read as they are now.
        transcript.$rows.combineLatest(transcript.live.$text)
            .sink { [weak self, weak transcript] _, live in
                self?.answer = QuickAsk.answer(items: transcript?.items ?? [], liveText: live)
            }
            .store(in: &following)
        transcript.$usage.sink { [weak self] in self?.usage = $0 }.store(in: &following)
        hub.$chats
            .map { $0.first { $0.id == id }?.status.isActive }
            .removeDuplicates()
            .sink { [weak self] active in
                // Until the chat shows up in the list it counts as working.
                guard let self, let active else { return }
                let finished = self.working && !active
                self.working = active
                if finished { self.announceAnswer() }
            }
            .store(in: &following)
    }

    /// The answer streams into a panel that keeps focus in the question field, so VoiceOver hears
    /// nothing unless it's told the answer is in.
    private func announceAnswer() {
        guard let app = NSApp, NSWorkspace.shared.isVoiceOverEnabled else { return }
        let text = answer.text.isEmpty
            ? (answer.problem.map { "No answer: \(QuickAsk.preview($0))" } ?? "No answer.")
            : "Answer ready: \(QuickAsk.preview(answer.text))"
        NSAccessibility.post(element: app, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    var canCopy: Bool { !answer.text.isEmpty }

    func copyAnswer() {
        guard canCopy else { return }
        HubPasteboard.copy(answer.text)
    }

    func stop() {
        guard let hub = services?.hub, let chat = hub.chats.first(where: { $0.id == chatID }) else { return }
        hub.cancel(chat)
    }

    func continueInWindow() {
        guard let chatID else { return }
        onContinue?(chatID)
    }

    func openGatewaySettings() {
        services?.openSettings(.gateway)
    }

    func allowReadingSelection() {
        services?.permissions.requestAccessibility()
    }

    /// For snapshots: a question about selected code, answered.
    func loadDemo(answered: Bool) {
        reset()
        models = [
            AgentModelInfo(id: GatewayChat.defaultModel, name: "Auto"),
            AgentModelInfo(id: "anthropic/claude-sonnet-4-5", name: "Claude Sonnet 4.5"),
        ]
        gatewayLoaded = true
        modelID = GatewayChat.defaultModel
        selection = QuickAsk.Selection(text: String(repeating: "let line = value\n", count: 13) + "}", appName: "Xcode")
        guard answered else {
            question = "Why does this view controller never deinit?"
            return
        }
        askedQuestion = "Why does this view controller never deinit?"
        askedWithSelection = true
        phase = .answering
        chatID = "demo-quick-ask"
        answer = QuickAsk.Answer(text: """
            The closure you pass to `NotificationCenter.addObserver(forName:object:queue:using:)` captures `self` strongly, \
            and the center keeps that closure until you remove the observer, so the controller is never released.

            Capture `self` weakly and keep the token to remove it:

            ```swift
            token = center.addObserver(forName: .didSync, object: nil,
                                       queue: .main) { [weak self] _ in
                self?.reload()
            }
            ```
            """)
        usage = ChatUsage(costAmount: 0.0021, costCurrency: "USD")
    }
}

// MARK: - Selected text

enum SelectedText {
    /// The text selected in the app in front, read through Accessibility. Nothing from SkyDock
    /// itself or from a password field.
    static func current() -> QuickAsk.Selection? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        guard let focused = attribute(kAXFocusedUIElementAttribute, of: system),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement // swiftlint:disable:this force_cast
        AXUIElementSetMessagingTimeout(element, 0.3)
        if attribute(kAXSubroleAttribute, of: element) as? String == kAXSecureTextFieldSubrole as String { return nil }
        return QuickAsk.Selection(raw: attribute(kAXSelectedTextAttribute, of: element) as? String, appName: app.localizedName)
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
