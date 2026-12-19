import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

// Shared context in the chat window: the notes and files (artifacts) this chat's agents share,
// and handing the chat's work to another agent.

// MARK: - Model

/// The notes and artifacts within one chat's reach (its task, its folder, and notes for every
/// chat), kept current as agents write them.
final class ChatContextModel: ObservableObject {
    @Published private(set) var notes: [MemoryEntry] = []
    @Published private(set) var artifacts: [ArtifactRecord] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// A note just deleted, offered for Undo.
    @Published var deleted: MemoryEntry?
    @Published var query = "" {
        didSet { scheduleReload(after: 0.25) }
    }

    let chatID: String
    private weak var hub: AgentHub?
    private var subscription: AnyCancellable?
    private var reloadWork: DispatchWorkItem?

    init(chatID: String, hub: AgentHub) {
        self.chatID = chatID
        self.hub = hub
        subscription = hub.stream.sink { [weak self] event in
            if case let .context(area, _, _) = event, area == "memory" || area == "artifacts" || area == "handoff" {
                self?.scheduleReload(after: 0.3)
            }
        }
        reload()
    }

    private func scheduleReload(after delay: TimeInterval) {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func reload() {
        guard let hub else { return }
        loading = true
        let query = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
        hub.call(DaemonMethod.memoryList, .object(dropNils: [
            ("chatId", .string(chatID)), ("query", query.isEmpty ? nil : .string(query)), ("limit", 300),
        ])) { [weak self] result in
            guard let self else { return }
            self.loading = false
            switch result {
            case let .success(value):
                self.notes = Self.sorted((try? value["entries"]?.decode([MemoryEntry].self)) ?? [])
                self.error = nil
            case let .failure(failure):
                self.error = AgentHub.message(for: failure)
            }
        }
        hub.call(DaemonMethod.artifactsList, ["chatId": .string(chatID), "limit": 300]) { [weak self] result in
            guard let self, case let .success(value) = result else { return }
            self.artifacts = ((try? value["artifacts"]?.decode([ArtifactRecord].self)) ?? []).sorted { $0.createdAt > $1.createdAt }
        }
    }

    /// Pinned first, then the newest.
    static func sorted(_ notes: [MemoryEntry]) -> [MemoryEntry] {
        notes.sorted { lhs, rhs in lhs.pinned != rhs.pinned ? lhs.pinned : lhs.updatedAt > rhs.updatedAt }
    }

    func notes(in scope: MemoryScope) -> [MemoryEntry] { notes.filter { $0.scope == scope } }

    func pin(_ note: MemoryEntry, _ pinned: Bool) {
        update(note.id) { $0.pinned = pinned }
        hub?.call(DaemonMethod.memoryPin, ["id": .string(note.id), "pinned": .bool(pinned)]) { [weak self] result in
            if case let .failure(error) = result {
                self?.hub?.reportError("Couldn't pin the note", error)
                self?.reload()
            }
        }
    }

    func delete(_ note: MemoryEntry) {
        notes.removeAll { $0.id == note.id }
        deleted = note
        hub?.call(DaemonMethod.memoryDelete, ["id": .string(note.id)]) { [weak self] result in
            if case let .failure(error) = result {
                self?.hub?.reportError("Couldn't delete the note", error)
                self?.reload()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            if self?.deleted?.id == note.id { self?.deleted = nil }
        }
    }

    func undoDelete() {
        guard let note = deleted else { return }
        deleted = nil
        hub?.call(DaemonMethod.memoryDelete, ["id": .string(note.id), "restore": true]) { [weak self] result in
            if case let .failure(error) = result { self?.hub?.reportError("Couldn't restore the note", error) }
            self?.reload()
        }
    }

    /// Saves a new note, or a new version of one (`expectedVersion` guards against overwriting
    /// an agent's newer edit).
    func save(scope: MemoryScope, key: String, content: String, tags: [String], pinned: Bool, expectedVersion: Int?,
              completion: @escaping (String?) -> Void) {
        hub?.call(DaemonMethod.memoryWrite, .object(dropNils: [
            ("chatId", .string(chatID)), ("scope", .string(scope.rawValue)), ("key", .string(key)),
            ("content", .string(content)), ("tags", .array(tags.map(JSONValue.string))), ("pinned", .bool(pinned)),
            ("expectedVersion", expectedVersion.map { JSONValue($0) }),
        ])) { [weak self] result in
            switch result {
            case .success:
                self?.reload()
                completion(nil)
            case let .failure(error):
                completion(AgentHub.message(for: error))
            }
        }
    }

    func deleteArtifact(_ artifact: ArtifactRecord) {
        artifacts.removeAll { $0.id == artifact.id }
        hub?.call(DaemonMethod.artifactsDelete, ["id": .string(artifact.id)]) { [weak self] result in
            if case let .failure(error) = result {
                self?.hub?.reportError("Couldn't delete the file", error)
                self?.reload()
            }
        }
    }

    private func update(_ id: String, _ change: (inout MemoryEntry) -> Void) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        change(&notes[index])
        notes = Self.sorted(notes)
    }
}

// MARK: - Inspector

/// The panel beside a chat: shared notes and files.
struct ChatContextInspector: View {
    let chat: ChatSession
    @ObservedObject var hub: AgentHub
    @StateObject private var model: ChatContextModel
    @State private var tab = Tab.notes
    @State private var editing: NoteDraft?
    @State private var viewing: ArtifactRecord?
    @State private var deletingArtifact: ArtifactRecord?

    enum Tab: String, CaseIterable, Identifiable {
        case notes = "Notes", files = "Files"
        var id: String { rawValue }
    }

    init(chat: ChatSession, hub: AgentHub) {
        self.chat = chat
        self.hub = hub
        _model = StateObject(wrappedValue: ChatContextModel(chatID: chat.id, hub: hub))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { tab in
                        Text(title(for: tab)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if tab == .notes {
                    Button {
                        editing = NoteDraft(scope: chat.taskID == nil ? .workspace : .task)
                    } label: { Image(systemName: "plus") }
                    .help("New note")
                    .accessibilityLabel("New note")
                }
            }
            .padding(10)
            if tab == .notes {
                SidebarSearchField(text: $model.query, placeholder: "Search notes")
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
            Divider()
            switch tab {
            case .notes: notesList
            case .files: filesList
            }
            if let deleted = model.deleted {
                Divider()
                HStack {
                    Text("Deleted “\(deleted.key)”").font(.caption).lineLimit(1)
                    Spacer()
                    Button("Undo") { model.undoDelete() }.font(.caption)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.bar)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $editing) { draft in
            NoteEditorSheet(draft: draft, hasTask: chat.taskID != nil, model: model) { editing = nil }
        }
        .sheet(item: $viewing) { artifact in
            ArtifactViewer(artifact: artifact, hub: hub) { viewing = nil }
        }
        .confirmationDialog(deletingArtifact.map { "Delete “\($0.name)”?" } ?? "",
                            isPresented: Binding(get: { deletingArtifact != nil }, set: { if !$0 { deletingArtifact = nil } })) {
            Button("Delete", role: .destructive) {
                if let artifact = deletingArtifact { model.deleteArtifact(artifact) }
                deletingArtifact = nil
            }
        } message: {
            Text("Agents that saved a link to it won't be able to read it any more.")
        }
    }

    private func title(for tab: Tab) -> String {
        switch tab {
        case .notes: return model.notes.isEmpty ? "Notes" : "Notes (\(model.notes.count))"
        case .files: return model.artifacts.isEmpty ? "Files" : "Files (\(model.artifacts.count))"
        }
    }

    // MARK: Notes

    private var notesList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: []) {
                if let error = model.error {
                    StatusNote(text: error).font(.caption)
                }
                ForEach([MemoryScope.task, .workspace, .global]) { scope in
                    let notes = model.notes(in: scope)
                    if !notes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(sectionTitle(scope)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(notes) { note in
                                NoteRow(note: note, pin: { model.pin(note, !note.pinned) },
                                        edit: { editing = NoteDraft(editing: note) },
                                        delete: { model.delete(note) })
                            }
                        }
                    }
                }
                if model.notes.isEmpty && !model.loading {
                    EmptyContextView(symbol: "note.text",
                                     title: model.query.isEmpty ? "No notes yet" : "No notes match",
                                     message: model.query.isEmpty
                                        ? "Agents keep decisions, conventions and findings here with SkyDock's memory tools, so the next agent doesn't start from scratch. You can add notes too."
                                        : nil)
                }
            }
            .padding(10)
        }
    }

    private func sectionTitle(_ scope: MemoryScope) -> String {
        switch scope {
        case .task: return "THIS TASK"
        case .workspace: return "THIS FOLDER"
        case .global: return "EVERY CHAT"
        }
    }

    // MARK: Files

    private var filesList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(model.artifacts) { artifact in
                    ArtifactRow(artifact: artifact, open: { viewing = artifact }, delete: { deletingArtifact = artifact })
                }
                if model.artifacts.isEmpty && !model.loading {
                    EmptyContextView(symbol: "doc.on.doc",
                                     title: "No files yet",
                                     message: "Plans, reviews and logs that agents save with skydock_artifact_put show up here, for this task and this folder.")
                }
            }
            .padding(10)
        }
    }
}

struct EmptyContextView: View {
    let symbol: String
    let title: String
    var message: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tertiary).accessibilityHidden(true)
            Text(title).font(.callout.weight(.semibold))
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .padding(.horizontal, 8)
    }
}

struct NoteRow: View {
    let note: MemoryEntry
    let pin: () -> Void
    let edit: () -> Void
    let delete: () -> Void
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if note.pinned {
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(FeatureArea.agents.tint).accessibilityLabel("Pinned")
                }
                Text(note.key).font(.callout.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 4)
                if hovering {
                    HStack(spacing: 2) {
                        Button(action: pin) { Image(systemName: note.pinned ? "pin.slash" : "pin") }
                            .help(note.pinned ? "Unpin" : "Pin: agents get it up front")
                            .accessibilityLabel(note.pinned ? "Unpin" : "Pin")
                        Button(action: edit) { Image(systemName: "pencil") }.help("Edit").accessibilityLabel("Edit")
                        Button(action: delete) { Image(systemName: "trash") }.help("Delete").accessibilityLabel("Delete")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            Text(RenderedBlock.inline(note.content))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 4)
                .textSelection(.enabled)
                .onTapGesture { expanded.toggle() }
            if !note.tags.isEmpty {
                Text(note.tags.map { "#" + $0 }.joined(separator: " ")).font(.caption2).foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
            Text(byline).font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard(padding: DS.Space.m)
        .onHover { hovering = $0 }
        .contextMenu {
            Button(note.pinned ? "Unpin" : "Pin", action: pin)
            Button("Edit…", action: edit)
            Button("Copy") { HubPasteboard.copy(note.content) }
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: note.pinned ? "Unpin" : "Pin", pin)
        .accessibilityAction(named: "Edit", edit)
        .accessibilityAction(named: "Delete", delete)
    }

    private var byline: String {
        let who = note.source == "user" ? "You" : (AgentProvider(rawValue: note.source)?.displayName ?? note.source)
        var parts = [who, HubFormat.relative(note.updatedAt)]
        if note.version > 1 { parts.append("v\(note.version)") }
        return parts.joined(separator: " · ")
    }
}

struct ArtifactRow: View {
    let artifact: ArtifactRecord
    let open: () -> Void
    let delete: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: Self.symbol(for: artifact.kind))
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    if !artifact.summary.isEmpty {
                        Text(artifact.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(byline).font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCard(padding: DS.Space.m)
            .contentShape(RoundedRectangle.continuous(DS.Radius.card))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open", action: open)
            Button("Copy ID") { HubPasteboard.copy(artifact.id) }
            Divider()
            Button("Delete…", role: .destructive, action: delete)
        }
        .accessibilityHint("Opens the file")
    }

    private var byline: String {
        let who = artifact.source == "user" ? "You" : (AgentProvider(rawValue: artifact.source)?.displayName ?? artifact.source)
        let size = ByteCountFormatter.string(fromByteCount: Int64(artifact.sizeBytes), countStyle: .file)
        return [artifact.kind, size, who, HubFormat.relative(artifact.createdAt)].joined(separator: " · ")
    }

    static func symbol(for kind: String) -> String {
        switch kind {
        case "plan": return "list.bullet.clipboard"
        case "diff": return "plusminus"
        case "review": return "checkmark.bubble"
        case "log": return "text.alignleft"
        case "spec": return "doc.richtext"
        case "report": return "chart.bar.doc.horizontal"
        case "data": return "tablecells"
        default: return "doc.text"
        }
    }
}

// MARK: - Note editor

struct NoteDraft: Identifiable {
    let id = UUID()
    var scope: MemoryScope
    var key = ""
    var content = ""
    var tags = ""
    var pinned = false
    /// The note being edited (its key and scope stay).
    var original: MemoryEntry?

    init(scope: MemoryScope) { self.scope = scope }

    init(editing note: MemoryEntry) {
        scope = note.scope
        key = note.key
        content = note.content
        tags = note.tags.joined(separator: ", ")
        pinned = note.pinned
        original = note
    }
}

struct NoteEditorSheet: View {
    @State var draft: NoteDraft
    let hasTask: Bool
    @ObservedObject var model: ChatContextModel
    let done: () -> Void
    @State private var saving = false
    @State private var error: String?
    @State private var confirmSecret = false

    init(draft: NoteDraft, hasTask: Bool, model: ChatContextModel, done: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        self.hasTask = hasTask
        self.model = model
        self.done = done
    }

    private var tags: [String] {
        draft.tags.split(whereSeparator: { $0 == "," || $0 == " " }).map { $0.trimmingCharacters(in: .whitespaces) }
            .map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
    }

    private var validation: String? {
        MemoryEntry.validationError(key: draft.key, content: draft.content, tags: tags)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.original == nil ? "New Note" : "Edit Note").font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Picker("Shared with", selection: $draft.scope) {
                    Text("This task's chats").tag(MemoryScope.task)
                    Text("Chats in this folder").tag(MemoryScope.workspace)
                    Text("Every chat").tag(MemoryScope.global)
                }
                .disabled(draft.original != nil)
                if draft.scope == .task && !hasTask && draft.original == nil {
                    Text("Saving makes this chat a task, so chats it hands off to see the note too.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextField("Title", text: $draft.key, prompt: Text("Test command"))
                    .disabled(draft.original != nil)
                Section("Note") {
                    TextArea(text: $draft.content, prompt: "What agents should know, such as how to run the tests",
                             minHeight: 120)
                }
                TextField("Tags", text: $draft.tags, prompt: Text("testing, ci"))
                Toggle("Pin: hand it to agents up front", isOn: $draft.pinned)
            }
            .formStyle(.grouped)
            if let error {
                StatusNote(text: error, kind: .error).font(.callout)
                    .padding(.horizontal, DS.Space.xl)
            }
            SheetButtons {
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(action: attemptSave) {
                    if saving { ProgressView().controlSize(.small) } else { Text("Save") }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(saving || validation != nil)
                .help(validation ?? "Save (⌘↵)")
            }
        }
        .frame(width: 480)
        .capsuleButtons()
        .confirmationDialog("This looks like a password or API key.", isPresented: $confirmSecret) {
            Button("Save Anyway", role: .destructive, action: save)
        } message: {
            Text("Notes reach every agent they're shared with. Keep keys in Settings → Agent Hub instead, where they stay in your Keychain.")
        }
    }

    private func attemptSave() {
        if SecretScanner.looksSecret(draft.content) || SecretScanner.looksSecret(draft.key) {
            confirmSecret = true
        } else {
            save()
        }
    }

    private func save() {
        saving = true
        error = nil
        model.save(scope: draft.scope, key: draft.key.trimmingCharacters(in: .whitespacesAndNewlines), content: draft.content,
                   tags: tags, pinned: draft.pinned, expectedVersion: draft.original?.version) { failure in
            saving = false
            if let failure {
                error = failure.contains("version") || failure.contains("changed")
                    ? "An agent changed this note while you were editing. Close and open it again to see its version."
                    : failure
            } else {
                done()
            }
        }
    }
}

// MARK: - Artifact viewer

struct ArtifactViewer: View {
    let artifact: ArtifactRecord
    @ObservedObject var hub: AgentHub
    let done: () -> Void
    @State private var content = ""
    @State private var nextOffset: Int?
    @State private var loading = true
    @State private var error: String?
    @State private var asText = false

    private static let page = 2_000
    private var isMarkdown: Bool { artifact.mimeType.contains("markdown") || artifact.kind == "plan" || artifact.kind == "spec" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: ArtifactRow.symbol(for: artifact.kind)).font(.title2).foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.name).font(.headline).lineLimit(1)
                    Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if isMarkdown {
                    Picker("", selection: $asText) {
                        Text("Formatted").tag(false)
                        Text("Text").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                CopyButton(text: { content }, label: "Copy", showsTitle: true).buttonStyle(.bordered)
                Button("Save As…", action: saveAs).disabled(content.isEmpty)
            }
            .padding(DS.Space.l)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let error {
                        StatusNote(text: error)
                    }
                    if isMarkdown && !asText {
                        MarkdownView(text: content)
                    } else {
                        Text(content)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if nextOffset != nil {
                        Button("Load More", action: loadMore).frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
            }
            Divider()
            SheetButtons {
                if !artifact.summary.isEmpty {
                    Text(artifact.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            } content: {
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 480, idealHeight: 620)
        .capsuleButtons()
        .onAppear { load(offset: 0) }
    }

    private var details: String {
        let who = artifact.source == "user" ? "You" : (AgentProvider(rawValue: artifact.source)?.displayName ?? artifact.source)
        let size = ByteCountFormatter.string(fromByteCount: Int64(artifact.sizeBytes), countStyle: .file)
        return "\(artifact.kind) · \(artifact.lineCount) lines · \(size) · \(who) · \(ChatTime.short(artifact.createdAt))"
    }

    private func loadMore() {
        if let nextOffset { load(offset: nextOffset) }
    }

    private func load(offset: Int) {
        loading = true
        hub.call(DaemonMethod.artifactsGet, ["id": .string(artifact.id), "offsetLines": JSONValue(offset),
                                             "maxLines": JSONValue(Self.page)]) { result in
            loading = false
            switch result {
            case let .success(value):
                let chunk = value["content"]?.stringValue ?? ""
                content = offset == 0 ? chunk : content + "\n" + chunk
                nextOffset = value["nextOffset"]?.intValue
            case let .failure(failure):
                error = AgentHub.message(for: failure)
            }
        }
    }

    /// Saves the whole artifact, loading what isn't shown yet.
    private func saveAs() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = artifact.name.contains(".") ? artifact.name : artifact.name + (isMarkdown ? ".md" : ".txt")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        hub.call(DaemonMethod.artifactsGet, ["id": .string(artifact.id), "offsetLines": 0, "maxLines": 20_000]) { result in
            switch result {
            case let .success(value):
                do {
                    try (value["content"]?.stringValue ?? content).write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    hub.reportError("Couldn't save the file", error)
                }
            case let .failure(failure):
                hub.reportError("Couldn't read the file", failure)
            }
        }
    }
}

// MARK: - Handoff

/// Moves a chat's work to another agent: it gets a short summary (goal, progress, the folder's
/// changes, shared notes and files) instead of the whole transcript, and both chats share notes.
struct HandoffSheet: View {
    let chat: ChatSession
    @ObservedObject var hub: AgentHub
    let done: (ChatSession?) -> Void

    @State private var target: AgentProvider
    @State private var instruction = ""
    @State private var modelID = ""
    @State private var preview: String?
    @State private var showPreview = false
    @State private var loadingPreview = false
    @State private var starting = false
    @State private var error: String?

    init(chat: ChatSession, hub: AgentHub, done: @escaping (ChatSession?) -> Void) {
        self.chat = chat
        self.hub = hub
        self.done = done
        let ready = AgentProvider.allCases.filter { provider in
            provider != chat.provider && hub.status(of: provider).map { $0.state == .ready || $0.state == .found } == true
        }
        _target = State(initialValue: ready.first ?? AgentProvider.allCases.first { $0 != chat.provider } ?? chat.provider)
    }

    /// Short labels for common next steps, and the instruction each fills in.
    private var suggestions: [(label: String, text: String)] {
        [("Review", "Review the changes so far and point out problems."),
         ("Write tests", "Write tests for what was changed."),
         ("Continue", "Continue where it left off."),
         ("Explain", "Explain the approach and what's left to do.")]
    }

    private var status: ProviderStatus? { hub.status(of: target) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            form.padding([.horizontal, .top], DS.Space.xl)
            SheetButtons {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(action: start) {
                    if starting { ProgressView().controlSize(.small) } else { Text("Hand Off to \(target.displayName)") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(starting || chat.status.isActive || instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || status?.state == .missing)
            }
        }
        .frame(width: 640)
        .capsuleButtons()
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Hand Off to Another Agent").font(.title2.weight(.semibold))
                Text("The next agent gets a short summary of this chat (the goal, where it got to, the folder's changes, shared notes and files) instead of the whole transcript. Both chats then share notes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                ForEach(AgentProvider.allCases) { provider in
                    ProviderTile(provider: provider, status: hub.status(of: provider), selected: provider == target,
                                 current: provider == chat.provider) {
                        target = provider
                        modelID = ""
                        preview = nil
                    }
                }
            }

            if let status, status.state == .needsAuth {
                HStack {
                    StatusNote(text: "\(target.agentName) needs you to sign in.", symbol: "person.crop.circle.badge.exclamationmark")
                        .font(.callout)
                    Spacer()
                    if status.canSignInInTerminal { Button("Sign In…") { hub.signIn(target) } }
                }
            } else if let status, status.state == .missing {
                StatusNote(text: "\(target.agentName) isn't installed. Install it in Settings → Agent Hub.")
                    .font(.callout)
            }

            if let models = status?.models, !models.isEmpty {
                HStack(spacing: DS.Space.s) {
                    Text("Model")
                    Picker("Model", selection: $modelID) {
                        Text("Default").tag("")
                        Divider()
                        ForEach(models) { option in Text(option.name).tag(option.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer(minLength: 0)
                }
            }

            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text("What should \(target.displayName) do next?").font(.callout.weight(.semibold))
                TextArea(text: $instruction, prompt: "Pick a suggestion below, or write your own", minHeight: 90)
                    .accessibilityLabel("Instruction for \(target.displayName)")
                HStack(spacing: DS.Space.xs + 2) {
                    ForEach(suggestions, id: \.label) { suggestion in
                        Button(suggestion.label) { instruction = suggestion.text }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(suggestion.text)
                    }
                }
            }

            DisclosureGroup(isExpanded: $showPreview) {
                Group {
                    if loadingPreview {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                    } else if let preview {
                        ScrollView {
                            MarkdownView(text: preview).padding(10)
                        }
                        .frame(height: 220)
                        .contentCard(radius: DS.Radius.group, padding: 0)
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack {
                    Text("Preview what SkyDock sends").font(.callout)
                    if showPreview && !loadingPreview {
                        Button("Refresh", action: loadPreview).buttonStyle(.link).font(.caption)
                    }
                }
            }
            .onChange(of: showPreview) { open in if open && preview == nil { loadPreview() } }

            if chat.status.isActive {
                StatusNote(text: "\(chat.agentName) is still working. Stop it or wait for it to finish first.",
                           symbol: "hourglass")
                    .font(.callout)
            }
            if let error {
                StatusNote(text: error, kind: .error).font(.callout)
            }
        }
    }

    private func loadPreview() {
        loadingPreview = true
        hub.handoff(chat, to: target, instruction: instruction.isEmpty ? "(your instruction)" : instruction, preview: true) { result in
            loadingPreview = false
            switch result {
            case let .success(value): preview = value["markdown"]?.stringValue
            case let .failure(failure): error = AgentHub.message(for: failure)
            }
        }
    }

    private func start() {
        starting = true
        error = nil
        hub.handoff(chat, to: target, instruction: instruction.trimmingCharacters(in: .whitespacesAndNewlines),
                    model: modelID.isEmpty ? nil : modelID) { result in
            starting = false
            switch result {
            case let .success(value): done(try? value["session"]?.decode(ChatSession.self))
            case let .failure(failure): error = AgentHub.message(for: failure)
            }
        }
    }
}

/// An agent to pick: its icon, name and whether it's ready.
struct ProviderTile: View {
    let provider: AgentProvider
    let status: ProviderStatus?
    let selected: Bool
    var current = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                AgentIcon(kind: provider.agentKind, size: 24)
                Text(provider.displayName).font(.callout.weight(.medium))
                Label {
                    Text(caption).foregroundStyle(.secondary)
                } icon: {
                    if let symbol = captionSymbol { Image(systemName: symbol.name).foregroundStyle(symbol.color) }
                }
                .labelStyle(CompactLabelStyle())
                .font(.caption2)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(RoundedRectangle.continuous(DS.Radius.card).fill(selected ? Color.accentColor.opacity(0.12) : Color.groupFill))
            .overlay(RoundedRectangle.continuous(DS.Radius.card)
                .strokeBorder(selected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle.continuous(DS.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(provider.displayName), \(caption)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var caption: String {
        if current { return "This chat" }
        switch status?.state {
        case .ready: return "Ready"
        case .found: return "Installed"
        case .needsAuth: return "Needs sign-in"
        case .missing: return "Not installed"
        case .failed: return "Didn't start"
        case nil: return "Not checked"
        }
    }

    /// Status shown as a symbol in its color; the words stay secondary so they read on any background.
    private var captionSymbol: (name: String, color: Color)? {
        if current { return nil }
        switch status?.state {
        case .ready: return ("checkmark.circle.fill", .success)
        case .needsAuth, .failed, .missing: return ("exclamationmark.triangle.fill", .warning)
        default: return nil
        }
    }
}

/// Icon and title close together, for small captions.
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}
