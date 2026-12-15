import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

// MARK: - Transcript model

/// Follows one chat: loads its recent events, then applies live output as it arrives.
/// The folding itself is `TranscriptBuilder` (SkyDockKit), which is unit-tested.
final class ChatTranscriptModel: ObservableObject {
    @Published private(set) var transcript = TranscriptBuilder()
    @Published private(set) var modes: [SessionModeInfo] = []
    @Published private(set) var models: [AgentModelInfo] = []
    @Published private(set) var loading = true
    @Published private(set) var loadError: String?
    /// True when older events weren't loaded.
    @Published private(set) var truncated = false

    var items: [TranscriptItem] { transcript.items }
    var liveText: String { transcript.liveText }
    var liveThought: String { transcript.liveThought }
    var markdown: String { transcript.markdown }

    let chatID: String
    private weak var hub: AgentHub?
    private var subscription: AnyCancellable?
    private var loaded = false
    private var buffered: [SessionEvent] = []
    static let pageSize = 400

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
        hub.call(DaemonMethod.sessionsEvents, ["id": .string(chatID), "tail": true, "limit": JSONValue(Self.pageSize)]) { [weak self] result in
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
                self.transcript = builder
                self.truncated = events.count >= Self.pageSize
                self.loaded = true
                self.loadError = nil
            case let .failure(error):
                self.loadError = AgentHub.message(for: error)
            }
        }
        refreshOptions()
    }

    /// The modes and models the chat's agent offers (they're known once its session is open).
    func refreshOptions() {
        hub?.call(DaemonMethod.sessionsGet, ["id": .string(chatID)]) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            self.modes = (try? value["modes"]?.decode([SessionModeInfo].self)) ?? []
            self.models = (try? value["models"]?.decode([AgentModelInfo].self)) ?? []
        }
    }

    private func receive(_ event: HubStreamEvent) {
        switch event {
        case let .event(saved) where saved.sessionID == chatID:
            if loaded { transcript.apply(saved) } else { buffered.append(saved) }
        case let .delta(sessionID, kind, text) where sessionID == chatID && loaded:
            transcript.appendLive(kind: kind, text: text)
        case let .tool(sessionID, call) where sessionID == chatID && loaded:
            transcript.updateTool(call)
        default:
            break
        }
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

    init(chat: ChatSession, hub: AgentHub, model: HubWindowModel) {
        self.chat = chat
        self.hub = hub
        self.model = model
        _transcript = StateObject(wrappedValue: ChatTranscriptModel(chatID: chat.id, hub: hub))
    }

    private var waiting: Bool { chat.status == .awaitingApproval || hub.hasPending(chat.id) }

    private var placeholder: String {
        let name = chat.provider.displayName
        if chat.status == .awaitingApproval || hub.pending.contains(where: { $0.sessionID == chat.id }) {
            return "\(name) is waiting for your answer above"
        }
        return chat.status.isActive ? "\(name) is working…" : "Message \(name)"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            TranscriptView(transcript: transcript, hub: hub, chat: chat)
            Divider()
            ChatComposer(text: $draft, attachments: $attachments, running: chat.status.isActive, sending: sending,
                         placeholder: placeholder, send: send, stop: { hub.cancel(chat) })
        }
        .onAppear(perform: takePendingAttachments)
        .onChange(of: model.pendingAttachments[chat.id]?.count ?? 0) { _ in takePendingAttachments() }
        .onChange(of: chat.status) { _ in transcript.refreshOptions() }
        .onChange(of: chat.model) { _ in transcript.refreshOptions() }
        .confirmationDialog("Delete “\(chat.title)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                model.selectedChatID = nil
                hub.delete(chat)
            }
        } message: {
            Text("The transcript is removed from this Mac, and the agent's own copy is deleted where it supports that.")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            AgentIcon(kind: chat.provider.agentKind, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(chat.title).font(.headline).lineLimit(1)
                    ChatStatusChip(status: chat.status, waiting: waiting)
                }
                HStack(spacing: 6) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: chat.workspacePath)])
                    } label: {
                        Label((chat.workspacePath as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.link)
                    .help("Show in Finder")
                    if let error = chat.lastError, chat.status == .error {
                        Text(error).foregroundStyle(.red).lineLimit(1).help(error)
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 8)
            if chat.transport == .acp {
                modelPicker
                modePicker
            }
            if chat.status.isActive {
                Button { hub.cancel(chat) } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Stop the agent (⌘.)")
                    .keyboardShortcut(".", modifiers: .command)
            }
            Menu {
                Button("Fork") { hub.fork(chat) { model.selectedChatID = $0.id } }
                Button("Resume") { hub.resume(chat) }.disabled(chat.status.isActive)
                Divider()
                Button("Copy Transcript") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(transcript.markdown, forType: .string)
                }
                Button("Reload") { transcript.load() }
                Divider()
                Button(chat.archived ? "Unarchive" : "Archive") { hub.archive(chat, !chat.archived) }
                Button("Delete…", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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
            }
            .fixedSize()
            .help("The model \(chat.provider.agentName) uses in this chat")
        }
    }

    private func takePendingAttachments() {
        guard let urls = model.pendingAttachments.removeValue(forKey: chat.id), !urls.isEmpty else { return }
        for url in urls where !attachments.contains(url) { attachments.append(url) }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !chat.status.isActive else { return }
        sending = true
        let files = attachments
        hub.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": .string(text),
                                               "attachments": ChatComposer.json(for: files)], timeout: 60) { result in
            sending = false
            switch result {
            case .success:
                draft = ""
                attachments = []
            case let .failure(error):
                hub.reportError("Couldn't send the message", error)
            }
        }
    }
}

struct ChatStatusChip: View {
    let status: ChatStatus
    let waiting: Bool

    var body: some View {
        let (title, color): (String, Color) = waiting ? ("Needs you", .orange) : {
            switch status {
            case .idle: return ("Ready", .secondary)
            case .running: return ("Working", .blue)
            case .awaitingApproval: return ("Needs you", .orange)
            case .error: return ("Error", .red)
            }
        }()
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}

// MARK: - Transcript

struct TranscriptView: View {
    @ObservedObject var transcript: ChatTranscriptModel
    @ObservedObject var hub: AgentHub
    let chat: ChatSession
    var compact = false
    @State private var follow = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 8 : 12) {
                    if transcript.truncated {
                        Text("Showing the latest \(ChatTranscriptModel.pageSize) events.")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                    if let error = transcript.loadError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    ForEach(transcript.items) { item in
                        TranscriptRow(item: item, hub: hub, compact: compact)
                    }
                    if !transcript.liveThought.isEmpty {
                        ThoughtView(text: transcript.liveThought, live: true)
                    }
                    if !transcript.liveText.isEmpty {
                        MarkdownText(text: transcript.liveText)
                    }
                    if chat.status == .running && transcript.liveText.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("\(chat.provider.displayName) is working…").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if transcript.loading && transcript.items.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    // Room under the last row for the follow button, so it never covers a button.
                    Color.clear.frame(height: chat.status.isActive ? 36 : 1).id("bottom")
                }
                .padding(compact ? 10 : 16)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottomTrailing) {
                Toggle(isOn: $follow) { Image(systemName: "arrow.down.to.line") }
                    .toggleStyle(.button)
                    .help(follow ? "Following new output (click to stop)" : "Follow new output")
                    .padding(10)
                    .opacity(chat.status.isActive ? 1 : 0)
            }
            .onChange(of: transcript.items.count) { _ in scroll(proxy) }
            .onChange(of: transcript.liveText.count / 200) { _ in scroll(proxy) }
            .onAppear { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: transcript.loading) { loading in
                if !loading { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard follow else { return }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }
}

struct TranscriptRow: View {
    let item: TranscriptItem
    @ObservedObject var hub: AgentHub
    var compact = false

    var body: some View {
        switch item.content {
        case let .user(text, attachments):
            VStack(alignment: .trailing, spacing: 4) {
                if !text.isEmpty {
                    Text(text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.16)))
                }
                if !attachments.isEmpty {
                    Label(attachments.joined(separator: ", "), systemImage: "paperclip")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 60)
        case let .assistant(text):
            MarkdownText(text: text)
        case let .thought(text):
            ThoughtView(text: text, live: false)
        case let .tool(entry):
            ToolRow(entry: entry)
        case let .plan(lines):
            VStack(alignment: .leading, spacing: 3) {
                Label("Plan", systemImage: "list.bullet.clipboard").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: line.status == "completed" ? "checkmark.circle.fill"
                              : line.status == "in_progress" ? "circle.dotted" : "circle")
                            .foregroundStyle(line.status == "completed" ? .green : .secondary)
                            .font(.caption)
                        Text(line.content).font(.callout)
                            .strikethrough(line.status == "completed", color: .secondary)
                            .foregroundStyle(line.status == "completed" ? .secondary : .primary)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.08)))
        case let .permission(request, decision, decidedBy):
            ChatPermissionRow(request: request, decision: decision, decidedBy: decidedBy, hub: hub)
        case let .error(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        case let .info(message):
            Text(message).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).multilineTextAlignment(.center)
        case let .turnEnd(reason):
            HStack {
                VStack { Divider() }
                Text(Self.title(forStop: reason)).font(.caption).foregroundStyle(.secondary).fixedSize()
                VStack { Divider() }
            }
        }
    }

    static func title(forStop reason: String) -> String {
        switch reason {
        case "cancelled": return "Stopped"
        case "max_tokens": return "Stopped: reached its output limit"
        case "max_turn_requests": return "Stopped: reached its step limit"
        case "refusal": return "The agent declined"
        default: return "Stopped (\(reason))"
        }
    }
}

struct ThoughtView: View {
    let text: String
    let live: Bool
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(live ? "Thinking…" : "Thought", systemImage: "brain").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }
}

struct ToolRow: View {
    let entry: ToolEntry
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    statusIcon.frame(width: 14)
                    Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 14)
                    Text(entry.title).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if entry.output != nil || !entry.locations.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                ForEach(entry.locations, id: \.self) { path in
                    Text(path).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let output = entry.output, !output.isEmpty {
                    ScrollView(.horizontal) {
                        Text(String(output.prefix(8000)))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .frame(maxHeight: 220)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.secondary.opacity(0.18)))
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch entry.status {
        case "completed": Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case "failed": Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case "in_progress": ProgressView().controlSize(.mini)
        default: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        }
    }

    private var symbol: String {
        switch entry.kind {
        case "read": return "doc.text"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "move": return "arrow.right.doc.on.clipboard"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "fetch": return "globe"
        case "think": return "brain"
        default: return "wrench.and.screwdriver"
        }
    }
}

struct ChatPermissionRow: View {
    let request: PermissionRequest
    let decision: String?
    let decidedBy: String?
    @ObservedObject var hub: AgentHub

    var body: some View {
        let open = decision == nil && hub.pending.contains { $0.id == request.id }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(request.action).font(.callout.weight(.semibold)).lineLimit(2)
            }
            if let detail = request.detail, !detail.isEmpty {
                Text(detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(4)
                    .textSelection(.enabled)
            }
            if open {
                HStack {
                    Button("Deny", role: .destructive) { hub.respond(request, .deny) }
                    Spacer()
                    Button("Allow Session") { hub.respond(request, .allowSession) }
                        .help("Allow this, and the same kind of request, for the rest of this chat")
                    Button("Allow Once") { hub.respond(request, .allowOnce) }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Text(outcome).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(open ? 0.12 : 0.05)))
    }

    private var outcome: String {
        let verb: String
        switch decision {
        case "allow_once": verb = "Allowed once"
        case "allow_session": verb = "Allowed for this chat"
        case "deny": verb = "Denied"
        default: return "Not answered"
        }
        switch decidedBy {
        case "policy": return verb + " by the automation's rules"
        case "timeout": return verb + " (no answer in time)"
        default: return verb
        }
    }
}

/// Markdown for agent replies: paragraphs with inline styles, and fenced code blocks.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(HubText.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case let .code(code, language):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language.isEmpty ? "code" : language).font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                            } label: { Image(systemName: "doc.on.doc").font(.caption) }
                            .buttonStyle(.borderless)
                            .help("Copy")
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 5)
                        ScrollView(.horizontal) {
                            Text(code).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(8)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.1)))
                case let .prose(prose):
                    Text(Self.attributed(prose)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: - Composer

struct ChatComposer: View {
    @Binding var text: String
    @Binding var attachments: [URL]
    let running: Bool
    let sending: Bool
    let placeholder: String
    let send: () -> Void
    let stop: () -> Void
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty { AttachmentChips(attachments: $attachments) }
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: chooseFiles) { Image(systemName: "paperclip") }
                    .buttonStyle(.borderless)
                    .help("Attach files, screenshots or folders")
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder).foregroundStyle(.tertiary).padding(.top, 1).padding(.leading, 5).allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 40, maxHeight: 160)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if running {
                    Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
                        .help("Stop the agent")
                } else {
                    Button(action: send) {
                        if sending { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(sending || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty))
                    .help("Send (⌘↵)")
                }
            }
        }
        .padding(10)
        .background(dropTargeted ? Color.accentColor.opacity(0.1) : Color.clear)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            FileDrops.load(providers) { urls in
                for url in urls where !attachments.contains(url) { attachments.append(url) }
            }
            return true
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !attachments.contains(url) { attachments.append(url) }
    }

    static func json(for urls: [URL]) -> JSONValue {
        .array(urls.map { ["path": .string($0.path), "name": .string($0.lastPathComponent)] })
    }
}

struct AttachmentChips: View {
    @Binding var attachments: [URL]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments, id: \.self) { url in
                    HStack(spacing: 4) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 14, height: 14)
                        Text(url.lastPathComponent).font(.caption).lineLimit(1)
                        Button {
                            attachments.removeAll { $0 == url }
                        } label: { Image(systemName: "xmark.circle.fill").font(.caption) }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    .help(url.path)
                }
            }
        }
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
        return hub.chats.sorted { $0.updatedAt > $1.updatedAt }.map(\.workspacePath).filter { seen.insert($0).inserted }.prefix(8).map { $0 }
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
                    if let models = status?.models, !models.isEmpty {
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
                    TextEditor(text: $prompt)
                        .font(.body)
                        .frame(minHeight: 90)
                    HStack {
                        if !attachments.isEmpty { AttachmentChips(attachments: $attachments) }
                        Spacer()
                        Button("Attach…", action: chooseFiles)
                    }
                }
            }
            .formStyle(.grouped)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(action: start) {
                    if starting { ProgressView().controlSize(.small) } else { Text("Start Chat") }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(starting || (!isRemote && folder.isEmpty))
            }
            .padding(20)
        }
        .frame(width: 560)
        .frame(minHeight: 520)
        .onAppear(perform: setUp)
        .onChange(of: target) { _ in
            mode = defaultMode()
            modelID = ""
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
                    Label(adapter.state == .failed ? (adapter.detail ?? "\(provider.agentName) didn't install.")
                                                   : "\(provider.agentName) isn't installed yet.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                    Spacer()
                    Button(adapter.state == .failed ? "Try Again" : "Install") { hub.installAdapter(provider) }
                        .help(adapter.size.map { "Downloads about \($0)" } ?? "")
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(provider.agentName) isn't installed.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(status.installHint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        case .needsAuth:
            VStack(alignment: .leading, spacing: 4) {
                Label("\(provider.agentName) needs you to sign in.", systemImage: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.orange)
                Text(status.detail ?? ProviderCatalog.profile(for: provider).signInHint).font(.caption).textSelection(.enabled)
            }
        case .failed:
            Label(status.detail ?? "\(provider.agentName) didn't start last time.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
        }
    }

    private func setUp() {
        attachments = draft.attachments
        if let folder = draft.folder { self.folder = folder } else if let recent = recentFolders.first { folder = recent }
        if let last = hub.chats.first(where: { $0.origin == .user }) { target = .provider(last.provider) }
        mode = defaultMode()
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

    private func defaultMode() -> String {
        let fallback = ProviderCatalog.defaultMode(for: provider)
        return modes.contains { $0.id == fallback } ? fallback : (modes.first?.id ?? fallback)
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
