import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

// MARK: - Transcript model

/// Text and thinking that are still streaming. Kept apart from the transcript so a streamed
/// word redraws only the live reply, not every row.
final class LiveOutput: ObservableObject {
    @Published fileprivate(set) var text = ""
    @Published fileprivate(set) var thought = ""
}

/// Follows one chat: loads its recent events, then applies live output as it arrives.
/// The folding itself is `TranscriptBuilder` and `TranscriptLayout` (SkyDockKit, unit-tested).
final class ChatTranscriptModel: ObservableObject {
    @Published private(set) var rows: [TranscriptLayout.Row] = []
    /// Rows that start the agent's answer to a message (they carry its name).
    @Published private(set) var turnStarts: Set<String> = []
    /// The last row is your message: the agent hasn't answered yet.
    @Published private(set) var awaitingFirstOutput = false
    @Published private(set) var modes: [SessionModeInfo] = []
    @Published private(set) var models: [AgentModelInfo] = []
    @Published private(set) var usage: ChatUsage?
    @Published private(set) var loading = true
    @Published private(set) var loadError: String?
    /// True when older events weren't loaded.
    @Published private(set) var truncated = false
    /// After Show Earlier, the row that was first, to keep in view while the earlier ones load.
    @Published private(set) var keepInView: String?
    let live = LiveOutput()

    var items: [TranscriptItem] { builder.items }
    var markdown: String { builder.markdown }
    var isEmpty: Bool { rows.isEmpty && live.text.isEmpty && live.thought.isEmpty }

    /// Your last message, for ↑ in the message box.
    var lastUserMessage: String? {
        for item in builder.items.reversed() {
            if case let .user(text, _) = item.content, !text.isEmpty { return text }
        }
        return nil
    }

    let chatID: String
    private weak var hub: AgentHub?
    private var builder = TranscriptBuilder()
    private var subscription: AnyCancellable?
    private var loaded = false
    private var buffered: [SessionEvent] = []
    private var liveWork: DispatchWorkItem?
    static let pageSize = 400
    /// The most events the agent service sends at once.
    static let maxEvents = 2000
    private(set) var limit = ChatTranscriptModel.pageSize
    var canShowEarlier: Bool { truncated && limit < Self.maxEvents }

    init(chatID: String, hub: AgentHub) {
        self.chatID = chatID
        self.hub = hub
        subscription = hub.stream.sink { [weak self] event in self?.receive(event) }
        load()
    }

    /// Events and unsaved text come from one snapshot. Events that arrive while it loads are
    /// kept and applied after it (by sequence number, so none is applied twice); streamed text
    /// from that moment is already in the snapshot.
    func load() {
        guard let hub else { return }
        loading = true
        loaded = false
        buffered = []
        hub.call(DaemonMethod.sessionsEvents, ["id": .string(chatID), "tail": true, "limit": JSONValue(limit)]) { [weak self] result in
            guard let self else { return }
            self.loading = false
            switch result {
            case let .success(value):
                let events = (try? value["events"]?.decode([SessionEvent].self)) ?? []
                var builder = TranscriptBuilder()
                builder.reset(events: events, liveText: value[path: "live", "text"]?.stringValue ?? "",
                              liveThought: value[path: "live", "thought"]?.stringValue ?? "")
                for event in self.buffered { builder.apply(event) }
                self.buffered = []
                self.builder = builder
                self.truncated = events.count >= self.limit
                self.loaded = true
                self.loadError = nil
                self.itemsChanged()
            case let .failure(error):
                self.loadError = AgentHub.message(for: error)
                self.keepInView = nil
            }
        }
        refreshOptions()
    }

    /// Loads more of the chat's history, up to what the agent service sends at once, keeping the
    /// row that was first where it was.
    func showEarlier() {
        guard canShowEarlier, !loading else { return }
        keepInView = rows.first { if case .item = $0 { return true } else { return false } }?.id
        limit = min(Self.maxEvents, limit * 2)
        load()
    }

    /// The view has scrolled back to the row it was asked to keep in view.
    func keptInView() { keepInView = nil }

    /// The modes and models the chat's agent offers (they're known once its session is open),
    /// and what it has spent.
    func refreshOptions() {
        hub?.call(DaemonMethod.sessionsGet, ["id": .string(chatID)]) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            self.modes = (try? value["modes"]?.decode([SessionModeInfo].self)) ?? []
            self.models = (try? value["models"]?.decode([AgentModelInfo].self)) ?? []
            if let usage = try? value["usage"]?.decode(ChatUsage.self) { self.usage = usage }
        }
    }

    private func receive(_ event: HubStreamEvent) {
        switch event {
        case let .event(saved) where saved.sessionID == chatID:
            if loaded {
                if builder.apply(saved) { itemsChanged() }
            } else {
                buffered.append(saved)
            }
        case let .delta(sessionID, kind, text) where sessionID == chatID && loaded:
            builder.appendLive(kind: kind, text: text)
            scheduleLive()
        case let .tool(sessionID, call) where sessionID == chatID && loaded:
            builder.updateTool(call)
            itemsChanged()
        case let .usage(sessionID, usage) where sessionID == chatID:
            self.usage = usage
        default:
            break
        }
    }

    private func itemsChanged() {
        let rows = TranscriptLayout.rows(builder.items)
        self.rows = rows
        var starts = Set<String>()
        var afterPrompt = false
        for row in rows {
            if case let .item(item) = row {
                switch item.content {
                case .user, .handoff:
                    afterPrompt = true
                    continue
                case .info, .turnEnd, .handoffSent, .error:
                    continue
                default:
                    break
                }
            }
            if afterPrompt {
                starts.insert(row.id)
                afterPrompt = false
            }
        }
        turnStarts = starts
        awaitingFirstOutput = afterPrompt
        flushLive()
    }

    /// Streamed text arrives word by word: redraw at most twenty times a second.
    private func scheduleLive() {
        guard liveWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.flushLive() }
        liveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func flushLive() {
        liveWork?.cancel()
        liveWork = nil
        if live.text != builder.liveText { live.text = builder.liveText }
        if live.thought != builder.liveThought { live.thought = builder.liveThought }
    }
}

// MARK: - Chat detail

struct ChatDetailView: View {
    let chat: ChatSession
    @ObservedObject var hub: AgentHub
    @ObservedObject var model: HubWindowModel
    @StateObject private var transcript: ChatTranscriptModel
    @State private var draft = ""
    @State private var attachments: [URL] = []
    @State private var sending = false
    @State private var confirmDelete = false
    @State private var showHandoff = false
    @State private var renaming = false
    @State private var renameText = ""
    @State private var focusToken = 0
    @State private var scrollToken = 0
    @AppStorage("SkyDock.agentHub.showContext") private var showContext = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(chat: ChatSession, hub: AgentHub, model: HubWindowModel) {
        self.chat = chat
        self.hub = hub
        self.model = model
        _transcript = StateObject(wrappedValue: ChatTranscriptModel(chatID: chat.id, hub: hub))
    }

    private var waiting: Bool { chat.status == .awaitingApproval || hub.hasPending(chat.id) }

    private var placeholder: String {
        let name = chat.agentName
        if waiting { return "\(name) is waiting for your answer above" }
        return chat.status.isActive ? "\(name) is working…" : "Message \(name)"
    }

    var body: some View {
        TranscriptView(transcript: transcript, hub: hub, chat: chat,
                       actions: TranscriptActions(openChat: open, reuse: { text in
                           draft = text
                           focusToken += 1
                       }, regenerate: chat.transport == .llm ? {
                           scrollToken += 1
                           hub.regenerate(chat)
                       } : nil),
                       scrollToken: scrollToken,
                       accessory: AnyView(composer))
            .frame(minWidth: 380)
            .sidePanel(isPresented: contextShown) { ChatContextInspector(chat: chat, hub: hub) }
            .detailChrome(title: chat.title, subtitle: subtitle) {
                ChatIcon(chat: chat, size: 28)
            } actions: {
                actions
            }
            .onAppear(perform: takePendingAttachments)
            .onChange(of: model.pendingAttachments[chat.id]?.count ?? 0) { _ in takePendingAttachments() }
            .onChange(of: chat.status) { _ in transcript.refreshOptions() }
            .onChange(of: chat.model) { _ in transcript.refreshOptions() }
            .sheet(isPresented: $showHandoff) {
                HandoffSheet(chat: chat, hub: hub) { created in
                    showHandoff = false
                    if let created { model.selectedChatID = created.id }
                }
            }
            .alert("Rename Chat", isPresented: $renaming) {
                TextField("Title", text: $renameText)
                Button("Rename") { hub.rename(chat, to: renameText) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete “\(chat.title)”?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) {
                    model.selectedChatID = nil
                    hub.delete(chat)
                }
            } message: {
                Text("The transcript is removed from this Mac, and the agent's own copy is deleted where it supports that.")
            }
    }

    private func open(_ chatID: String) {
        guard hub.chats.contains(where: { $0.id == chatID }) else { return }
        model.selectedChatID = chatID
    }

    /// The message box, floating over the end of the transcript.
    private var composer: some View {
        ChatComposer(text: $draft, attachments: $attachments, running: chat.status.isActive, sending: sending,
                     placeholder: placeholder, send: send, stop: { hub.cancel(chat) },
                     lastMessage: { transcript.lastUserMessage }, focusToken: focusToken)
    }

    private var contextShown: Binding<Bool> {
        Binding(get: { showContext }, set: { on in
            withAnimation(reduceMotion ? nil : DS.Motion.content) { showContext = on }
        })
    }

    // MARK: Title and actions

    /// Under the title: the agent, the folder, what it's doing and what it has used.
    private var subtitle: String {
        var parts = [chat.agentName, chat.hasFolder ? (chat.workspacePath as NSString).lastPathComponent : "No folder"]
        if waiting {
            parts.append("Needs you")
        } else if chat.status == .running {
            parts.append("Working…")
        } else if chat.status == .error {
            parts.append(chat.lastError.map { "Error: " + Format.summarize($0, limit: 60) } ?? "Error")
        }
        if chat.origin == .automation { parts.append("Automation") } else if chat.origin == .mcp { parts.append("Started by an agent") }
        if chat.taskID != nil { parts.append("Shared task") }
        if let usage = transcript.usage {
            if let used = usage.contextTokens, let size = usage.contextSize, size > 0 {
                parts.append("\(Int((min(1, Double(used) / Double(size)) * 100).rounded()))% of context")
            }
            if let amount = usage.costAmount { parts.append(UsageBadge.cost(amount, currency: usage.costCurrency)) }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var actions: some View {
        if chat.transport == .acp {
            modelPicker
            modePicker
        } else if chat.transport == .llm {
            modelPicker
        }
        if chat.status.isActive {
            Button { hub.cancel(chat) } label: { Label("Stop", systemImage: "stop.fill") }
                .help("Stop the agent (⌘.)")
                .keyboardShortcut(".", modifiers: .command)
        }
        Button { showHandoff = true } label: { Label("Hand Off", systemImage: "arrowshape.turn.up.right") }
            .help(chat.status.isActive ? "Hand off once \(chat.agentName) has finished"
                                       : "Hand this work to another agent")
            .disabled(chat.transport != .acp || chat.status.isActive)
        Toggle(isOn: contextShown) {
            Label("Notes & Files", systemImage: "sidebar.trailing")
        }
        .toggleStyle(.button)
        .help(showContext ? "Hide notes and files" : "Show the notes and files agents share")
        moreMenu
    }

    private var moreMenu: some View {
        Menu {
            Button("Rename…", action: startRename)
            if chat.hasFolder {
                Button("Show Folder in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: chat.workspacePath)])
                }
                if chat.transport == .acp {
                    Button("Project Settings…") { model.project = ProjectRef(path: chat.workspacePath) }
                }
            }
            Button("Fork") { hub.fork(chat) { model.selectedChatID = $0.id } }
            Button("Resume") { hub.resume(chat) }.disabled(chat.status.isActive)
            Button("Hand Off…") { showHandoff = true }.disabled(chat.transport != .acp || chat.status.isActive)
            Divider()
            Button("Copy Transcript") { HubPasteboard.copy(transcript.markdown) }
            Button("Save Transcript…", action: saveTranscript)
            Button("Reload") { transcript.load() }
            Divider()
            Button(chat.archived ? "Unarchive" : "Archive") { hub.archive(chat, !chat.archived) }
            Button("Delete…", role: .destructive) { confirmDelete = true }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }

    @ViewBuilder
    private var modePicker: some View {
        let modes = transcript.modes.isEmpty ? ProviderCatalog.profile(for: chat.provider).knownModes : transcript.modes
        if !modes.isEmpty {
            Menu {
                ForEach(modes) { mode in
                    Button {
                        hub.setMode(chat, mode.id)
                    } label: {
                        if mode.id == chat.permissionMode { Label(mode.name, systemImage: "checkmark") } else { Text(mode.name) }
                    }
                    .help(mode.detail ?? "")
                }
            } label: {
                Label(modes.first { $0.id == chat.permissionMode }?.name ?? chat.permissionMode ?? "Mode",
                      systemImage: "shield.lefthalf.filled")
                    .labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .help("What the agent may do without asking")
        }
    }

    @ViewBuilder
    private var modelPicker: some View {
        let models = transcript.models
        if !models.isEmpty {
            Menu {
                ForEach(models) { option in
                    Button {
                        hub.setModel(chat, option.id)
                    } label: {
                        if option.id == chat.model { Label(option.name, systemImage: "checkmark") } else { Text(option.name) }
                    }
                    .help(option.detail ?? "")
                }
            } label: {
                Label(AgentModelInfo.name(of: chat.model, in: models) ?? "Model", systemImage: "cpu")
                    .labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .help(chat.transport == .llm ? "The model that answers in this chat" : "The model \(chat.provider.agentName) uses in this chat")
        }
    }

    // MARK: Actions

    private func startRename() {
        renameText = chat.title
        renaming = true
    }

    private func saveTranscript() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = chat.title.replacingOccurrences(of: "/", with: "-") + ".md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ("# " + chat.title + "\n\n" + transcript.markdown + "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            hub.reportError("Couldn't save the transcript", error)
        }
    }

    private func takePendingAttachments() {
        guard let urls = model.pendingAttachments.removeValue(forKey: chat.id), !urls.isEmpty else { return }
        for url in urls where !attachments.contains(url) { attachments.append(url) }
        focusToken += 1
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !chat.status.isActive, !sending else { return }
        sending = true
        let sentDraft = draft
        let files = attachments
        scrollToken += 1
        hub.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": .string(text),
                                               "attachments": ChatComposer.json(for: files)], timeout: 60) { result in
            sending = false
            switch result {
            case .success:
                if draft == sentDraft { draft = "" }
                attachments.removeAll { files.contains($0) }
                focusToken += 1
            case let .failure(error):
                hub.reportError("Couldn't send the message", error)
            }
        }
    }
}

/// What an agent reported spending, as text.
enum UsageBadge {
    static func cost(_ amount: Double, currency: String?) -> String {
        let code = (currency ?? "USD").uppercased()
        if amount > 0 && amount < 0.01 { return "<" + 0.01.formatted(.currency(code: code)) }
        return amount.formatted(.currency(code: code).precision(.fractionLength(2)))
    }
}

// MARK: - Transcript

struct TranscriptView: View {
    @ObservedObject var transcript: ChatTranscriptModel
    @ObservedObject var hub: AgentHub
    let chat: ChatSession
    var compact = false
    var actions = TranscriptActions()
    /// Bumped to jump to the end (you just sent a message).
    var scrollToken = 0
    /// Shown in a bar over the end of the transcript, such as the message box. On macOS 26 the
    /// transcript scrolls under it, behind the system's scroll edge effect.
    var accessory: AnyView?
    /// Following new output: true while the end is in view.
    @State private var pinned = true
    @State private var tracker = ScrollTracker()
    @State private var viewport: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let columnWidth: CGFloat = 820
    private static let bottomID = "transcript-bottom"
    private static let space = "transcript"

    var body: some View {
        ScrollViewReader { proxy in
            if let accessory {
                scroller(proxy).bottomBar {
                    VStack(spacing: DS.Space.s) {
                        if showsJump { jumpButton(proxy) }
                        accessory
                            .frame(maxWidth: Self.columnWidth)
                    }
                    .padding(.horizontal, DS.Space.xl)
                    .padding(.top, DS.Space.s)
                    .padding(.bottom, DS.Space.m)
                    .frame(maxWidth: .infinity)
                }
            } else {
                scroller(proxy).overlay(alignment: .bottom) {
                    if showsJump { jumpButton(proxy).padding(.bottom, 10) }
                }
            }
        }
    }

    private var showsJump: Bool { !pinned && !transcript.rows.isEmpty }

    private func scroller(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: compact ? 10 : 18) {
                if transcript.truncated {
                    HStack(spacing: 8) {
                        Text("Showing the latest \(transcript.limit) events.")
                        if transcript.canShowEarlier {
                            Button("Show Earlier") { transcript.showEarlier() }
                                .buttonStyle(.link)
                                .disabled(transcript.loading)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                if let error = transcript.loadError {
                    HStack {
                        StatusNote(text: error)
                        Button("Try Again") { transcript.load() }
                    }
                }
                ForEach(transcript.rows) { row in
                    TranscriptRowView(row: row, chat: chat, startsTurn: transcript.turnStarts.contains(row.id),
                                      isLive: row.id == transcript.rows.last?.id, hub: hub, compact: compact,
                                      actions: actions)
                        .id(row.id)
                }
                LiveOutputView(live: transcript.live, chat: chat,
                               showsHeader: transcript.awaitingFirstOutput && !compact,
                               waiting: chat.status == .awaitingApproval || hub.hasPending(chat.id)) {
                    if pinned { scrollToEnd(proxy, animated: false) }
                }
                if transcript.loading && transcript.rows.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if !compact && transcript.isEmpty && !chat.status.isActive && transcript.loadError == nil {
                    EmptyChatView(chat: chat)
                }
                Color.clear.frame(height: 1).id(Self.bottomID)
            }
            .padding(.horizontal, compact ? 10 : DS.Space.xxl)
            .padding(.vertical, compact ? 10 : DS.Space.xl)
            .frame(maxWidth: compact ? .infinity : Self.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: TranscriptFrameKey.self, value: geometry.frame(in: .named(Self.space)))
            })
        }
        .coordinateSpace(name: Self.space)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: TranscriptViewportKey.self, value: geometry.size.height)
        })
        .onPreferenceChange(TranscriptViewportKey.self) { viewport = $0 }
        .onPreferenceChange(TranscriptFrameKey.self) { frame in track(frame) }
        .modifier(ScrollEndObserver { atEnd in if atEnd != pinned { pinned = atEnd } })
        .onChange(of: transcript.rows.count) { _ in if pinned { scrollToEnd(proxy, animated: false) } }
        .onChange(of: transcript.rows.last) { _ in if pinned { scrollToEnd(proxy, animated: false) } }
        .onChange(of: scrollToken) { _ in
            pinned = true
            scrollToEnd(proxy, animated: true)
        }
        .onChange(of: transcript.loading) { loading in
            guard !loading else { return }
            DispatchQueue.main.async {
                if let kept = transcript.keepInView {
                    pinned = false
                    proxy.scrollTo(kept, anchor: .top)
                    transcript.keptInView()
                } else {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
        }
        .onAppear { DispatchQueue.main.async { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
    }

    private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            pinned = true
            scrollToEnd(proxy, animated: true)
        } label: {
            Label(chat.status.isActive ? "New output" : "Jump to latest", systemImage: "arrow.down")
        }
        .glassButtonStyle()
        .controlSize(.small)
        .transition(.opacity)
        .help("Scroll to the newest message")
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated && !reduceMotion {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            } else {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
    }

    /// Before macOS 15: stops following when you scroll up, and follows again when you scroll
    /// back to the end. Changes in the content's height (new output) aren't scrolling, so they
    /// don't count. (macOS 15 and later use `ScrollEndObserver`.)
    private func track(_ frame: CGRect) {
        if #available(macOS 15.0, *) { return }
        defer { tracker.height = frame.height }
        guard abs(frame.height - tracker.height) < 0.5, viewport > 0 else { return }
        let atEnd = frame.maxY - viewport < 80
        if atEnd != pinned { pinned = atEnd }
    }
}

/// Whether the end of a scroll view is in sight, from the scroll view itself (macOS 15 and
/// later), so a bar the content scrolls under is accounted for. Content growing (new output)
/// isn't the person scrolling, so it doesn't count.
private struct ScrollEndObserver: ViewModifier {
    let changed: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: ScrollEndState.self) { geometry in
                ScrollEndState(contentHeight: geometry.contentSize.height,
                               remaining: geometry.contentSize.height
                                   - (geometry.visibleRect.maxY - geometry.contentInsets.bottom))
            } action: { old, new in
                guard abs(old.contentHeight - new.contentHeight) < 0.5 else { return }
                changed(new.remaining < 80)
            }
        } else {
            content
        }
    }
}

private struct ScrollEndState: Equatable {
    var contentHeight: CGFloat
    var remaining: CGFloat
}

private final class ScrollTracker {
    var height: CGFloat = 0
}

private struct TranscriptFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private struct TranscriptViewportKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The reply still streaming, the agent's thinking, or a sign that it's working.
struct LiveOutputView: View {
    @ObservedObject var live: LiveOutput
    let chat: ChatSession
    let showsHeader: Bool
    let waiting: Bool
    let grew: () -> Void

    var body: some View {
        let working = chat.status == .running && !waiting
        VStack(alignment: .leading, spacing: 8) {
            if showsHeader && (working || !live.text.isEmpty || !live.thought.isEmpty) {
                AgentTurnHeader(chat: chat, date: nil)
            }
            if !live.thought.isEmpty {
                ThoughtView(text: live.thought, live: true)
            }
            if !live.text.isEmpty {
                LiveMarkdown(text: live.text)
            }
            if working && live.text.isEmpty {
                WorkingIndicator(text: "\(chat.agentName) is working…")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: live.text.count / 160) { _ in grew() }
        .onChange(of: live.thought.isEmpty) { _ in grew() }
    }
}

/// Markdown that changes as it streams: parsed each time instead of cached.
struct LiveMarkdown: View {
    let text: String

    /// Redrawn up to twenty times a second while a reply streams: the settled part (up to the last
    /// paragraph that can't change) comes from the cache, so only the paragraph being written is
    /// parsed again, however long the reply gets.
    var body: some View {
        let (settled, tail) = MarkdownParser.streamingSplit(text)
        MarkdownBlocksView(blocks: (settled.isEmpty ? [] : MarkdownCache.shared.blocks(for: settled)) + RenderedBlock.make(tail))
    }
}

/// A new chat before its first message.
struct EmptyChatView: View {
    let chat: ChatSession

    var body: some View {
        VStack(spacing: 10) {
            ChatIcon(chat: chat, size: 44)
            Text(chat.hasFolder ? "Start working with \(chat.agentName)" : "Ask \(chat.agentName) anything")
                .font(.title3.weight(.semibold))
            Text(chat.hasFolder
                 ? "It works in \((chat.workspacePath as NSString).lastPathComponent). Describe what you want, attach files or screenshots, and approve what it asks to do."
                 : chat.mcpProfileID == nil
                 ? "It answers with one of your models, with no folder and no tools. Attach images or text files to ask about them."
                 : "It answers with one of your models, with no folder. It may use your profile's tools, and asks you before each call.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

// MARK: - New chat

/// Who a new chat talks to: a local agent, or a remote one over A2A.
enum ChatTarget: Hashable {
    case provider(AgentProvider)
    case remote(id: String, name: String, provider: AgentProvider)
}

struct NewChatSheet: View {
    let draft: NewChatDraft
    @ObservedObject var hub: AgentHub
    let done: (ChatSession?) -> Void

    @State private var target = ChatTarget.provider(.claude)
    @State private var folder = ""
    @State private var mode = ""
    /// Empty: the default model (yours in Settings, else the agent's own).
    @State private var modelID = ""
    @State private var profileID = ""
    @State private var prompt = ""
    @State private var attachments: [URL] = []
    @State private var profiles: [MCPProfile] = []
    @State private var remotes: [A2AAgentRecord] = []
    @State private var starting = false
    @State private var error: String?
    @EnvironmentObject private var services: AppServices

    private var provider: AgentProvider {
        switch target {
        case let .provider(provider): return provider
        case let .remote(_, _, provider): return provider
        }
    }

    private var isRemote: Bool { if case .remote = target { return true } else { return false } }

    private var status: ProviderStatus? { hub.providers.first { $0.provider == provider } }

    private var modes: [SessionModeInfo] {
        if let modes = status?.modes, !modes.isEmpty { return modes }
        return ProviderCatalog.profile(for: provider).knownModes
    }

    /// Folders of recent chats, newest first.
    private var recentFolders: [String] {
        var seen = Set<String>()
        return hub.chats.filter(\.hasFolder).sorted { $0.updatedAt > $1.updatedAt }.map(\.workspacePath)
            .filter { seen.insert($0).inserted }.prefix(8).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New Chat").font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Picker("Agent", selection: $target) {
                    ForEach(AgentProvider.allCases) { provider in
                        Text("\(provider.displayName) (\(provider.agentName))").tag(ChatTarget.provider(provider))
                    }
                    if !remotes.isEmpty {
                        Divider()
                        ForEach(remotes) { remote in
                            Text("\(remote.name) (remote)").tag(ChatTarget.remote(id: remote.id, name: remote.name, provider: remote.provider))
                        }
                    }
                }
                if !isRemote, let status { providerNote(status) }
                if !isRemote {
                    // What the agent runs on is the agent's setting, chosen once in Settings.
                    LabeledContent("Runs on") {
                        HStack(spacing: 8) {
                            Text(hub.chatModelsSummary(for: provider)).foregroundStyle(.secondary)
                            Button("Change…") { services.openSettings(.agentHub) }
                        }
                    }
                    .help("Set in Settings → AI → Agents, for all \(provider.displayName) chats")
                }
                if !isRemote {
                    HStack {
                        TextField("Folder", text: $folder, prompt: Text("The project folder the agent works in"))
                        Menu("Recent") {
                            ForEach(recentFolders, id: \.self) { path in
                                Button((path as NSString).abbreviatingWithTildeInPath) { folder = path }
                            }
                        }
                        .fixedSize()
                        .disabled(recentFolders.isEmpty)
                        Button("Choose…", action: chooseFolder)
                    }
                    Picker("Permissions", selection: $mode) {
                        ForEach(modes) { mode in
                            Text(mode.isUnrestricted ? "\(mode.name) (no approvals)" : mode.name).tag(mode.id)
                        }
                    }
                    if let detail = modes.first(where: { $0.id == mode })?.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    if let models = status?.models, !models.isEmpty, !hub.usesPinnedSkyDockModel(provider) {
                        Picker("Model", selection: $modelID) {
                            Text("Default").tag("")
                            Divider()
                            ForEach(models) { option in Text(option.name).tag(option.id) }
                        }
                    }
                    Picker("MCP tools", selection: $profileID) {
                        ForEach(profiles) { profile in Text(profile.name).tag(profile.id) }
                    }
                    .disabled(profiles.isEmpty)
                }
                Section("First message") {
                    TextArea(text: $prompt, prompt: "What would you like done? You can also send it later.",
                             minHeight: 96)
                    HStack {
                        if !attachments.isEmpty { AttachmentChips(attachments: $attachments) }
                        Spacer()
                        Button("Attach…", action: chooseFiles)
                    }
                }
            }
            .formStyle(.grouped)
            if let error {
                StatusNote(text: error, kind: .error).padding(.horizontal, DS.Space.xl)
            }
            SheetButtons {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(action: start) {
                    if starting { ProgressView().controlSize(.small) } else { Text("Start Chat") }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(starting || (!isRemote && folder.isEmpty))
            }
        }
        .frame(width: 560)
        .frame(minHeight: 600)
        .capsuleButtons()
        .onAppear(perform: setUp)
        .onChange(of: target) { _ in
            mode = defaultMode()
            modelID = defaultModel()
        }
        .onChange(of: folder) { _ in
            mode = defaultMode()
            modelID = defaultModel()
        }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            FileDrops.load(providers) { urls in add(urls) }
            return true
        }
    }

    @ViewBuilder
    private func providerNote(_ status: ProviderStatus) -> some View {
        switch status.state {
        case .ready, .found:
            EmptyView()
        case .missing:
            if let adapter = status.adapter, adapter.state == .installing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text((adapter.detail ?? "SkyDock is installing \(provider.agentName)") + "…").font(.caption)
                }
            } else if let adapter = status.adapter, adapter.testedVersion != nil {
                HStack {
                    StatusNote(text: adapter.state == .failed ? (adapter.detail ?? "\(provider.agentName) didn't install.")
                                                              : "\(provider.agentName) isn't installed yet.")
                        .font(.caption)
                    Spacer()
                    Button(adapter.state == .failed ? "Try Again" : "Install") { hub.installAdapter(provider) }
                        .help(adapter.size.map { "Downloads about \($0)" } ?? "")
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    StatusNote(text: "\(provider.agentName) isn't installed.")
                    Text(status.installHint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        case .needsAuth:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    StatusNote(text: "\(provider.agentName) needs you to sign in.", symbol: "person.crop.circle.badge.exclamationmark")
                    Spacer()
                    if status.canSignInInTerminal {
                        Button("Sign In…") { hub.signIn(provider) }
                            .help("Opens \(provider.agentName)'s sign-in in Terminal; check again when you're done")
                    }
                }
                Text(status.detail ?? ProviderCatalog.profile(for: provider).signInHint).font(.caption).textSelection(.enabled)
            }
        case .failed:
            StatusNote(text: status.detail ?? "\(provider.agentName) didn't start last time.")
                .font(.caption)
        }
    }

    private func setUp() {
        attachments = draft.attachments
        if let folder = draft.folder { self.folder = folder } else if let recent = recentFolders.first { folder = recent }
        if let provider = hub.project(for: folder)?.provider {
            target = .provider(provider)
        } else if let last = hub.chats.filter({ $0.origin == .user && $0.hasFolder }).max(by: { $0.updatedAt < $1.updatedAt }) {
            target = .provider(last.provider)
        }
        mode = defaultMode()
        modelID = defaultModel()
        hub.reloadProviders()
        hub.call(DaemonMethod.mcpProfilesList) { result in
            guard case let .success(value) = result else { return }
            profiles = (try? value["profiles"]?.decode([MCPProfile].self)) ?? []
            profileID = profiles.first(where: \.isDefault)?.id ?? profiles.first?.id ?? ""
        }
        hub.call(DaemonMethod.a2aAgentsList) { result in
            guard case let .success(value) = result else { return }
            remotes = ((try? value["agents"]?.decode([A2AAgentRecord].self)) ?? []).filter(\.enabled)
        }
    }

    /// The folder's project mode for this agent, else the agent's default.
    private func defaultMode() -> String {
        if !isRemote, let wanted = hub.project(for: folder)?.defaults(for: provider).permissionMode,
           modes.contains(where: { $0.id == wanted }) {
            return wanted
        }
        let fallback = ProviderCatalog.defaultMode(for: provider)
        return modes.contains { $0.id == fallback } ? fallback : (modes.first?.id ?? fallback)
    }

    /// The folder's project model for this agent ("" for the default).
    private func defaultModel() -> String {
        isRemote ? "" : (hub.project(for: folder)?.defaults(for: provider).model ?? "")
    }

    private func add(_ urls: [URL]) {
        for url in urls {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if isDirectory.boolValue && folder.isEmpty { folder = url.path } else if !attachments.contains(url) { attachments.append(url) }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if !folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: folder) }
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        if panel.runModal() == .OK { for url in panel.urls where !attachments.contains(url) { attachments.append(url) } }
    }

    private func start() {
        error = nil
        starting = true
        var params: [(String, JSONValue?)] = [
            ("prompt", prompt.isEmpty ? nil : .string(prompt)),
            ("attachments", attachments.isEmpty ? nil : ChatComposer.json(for: attachments)),
        ]
        switch target {
        case let .provider(provider):
            let path = (folder as NSString).expandingTildeInPath
            params += [("provider", .string(provider.rawValue)), ("workspacePath", .string(path)),
                       ("permissionMode", mode.isEmpty ? nil : .string(mode)),
                       ("model", modelID.isEmpty ? nil : .string(modelID)),
                       ("mcpProfileId", profileID.isEmpty ? nil : .string(profileID))]
        case let .remote(id, _, provider):
            params += [("transport", "a2a"), ("a2aAgentId", .string(id)), ("provider", .string(provider.rawValue))]
        }
        hub.call(DaemonMethod.sessionsCreate, .object(dropNils: params), timeout: 60) { result in
            starting = false
            switch result {
            case let .success(value):
                done(try? value["session"]?.decode(ChatSession.self))
            case let .failure(failure):
                error = AgentHub.message(for: failure)
            }
        }
    }
}
