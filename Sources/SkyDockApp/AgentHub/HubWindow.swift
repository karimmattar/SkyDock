import AppKit
import SwiftUI
import SkyDockKit

/// What the agents window shows.
final class HubWindowModel: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case chats = "Chats", automations = "Automations"
        var id: String { rawValue }
    }

    @Published var section: Section = .chats
    @Published var selectedChatID: String?
    @Published var selectedAutomationID: String?
    /// A new automation being written (not saved yet).
    @Published var automationDraft: Automation?
    /// The New Chat sheet, when open.
    @Published var newChat: NewChatDraft?
    /// Files waiting to be added to a chat's message box, by chat id.
    @Published var pendingAttachments: [String: [URL]] = [:]
    @Published var showArchived = false
    /// Bumped to put the cursor in the start screen's box (New Chat).
    @Published var startFocus = 0
    /// The ⌘K search is open.
    @Published var searching = false
    /// A folder's project settings, when open.
    @Published var project: ProjectRef?
}

struct NewChatDraft: Identifiable {
    let id = UUID()
    var folder: String?
    var attachments: [URL]
}

/// The pop-out window: every chat and automation, with room to read and write.
final class HubWindowController: NSWindowController, NSWindowDelegate {
    let model = HubWindowModel()
    private let services: AppServices

    init(services: AppServices) {
        self.services = services
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "SkyDock Agents"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 860, height: 540)
        window.collectionBehavior = [.fullScreenPrimary]
        super.init(window: window)
        let root = HubWindowView(model: model, hub: services.hub)
            .environmentObject(services.settings)
            .environmentObject(services)
        let hosting = NSHostingController(rootView: root)
        // The chat's title, subtitle and actions live in the window's toolbar (Liquid Glass on
        // macOS 26), the way the system's own apps show them.
        if #available(macOS 14.0, *) { hosting.sceneBridgingOptions = [.toolbars, .title] }
        window.contentViewController = hosting
        window.toolbarStyle = .unified
        window.delegate = self
        window.setFrameAutosaveName("SkyDockAgents")
        let restored = window.setFrameUsingName("SkyDockAgents")
            && NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) }
        if !restored { window.place(contentSize: NSSize(width: 1040, height: 700)) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show() {
        services.dock.collapse()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func showChat(_ id: String?) {
        model.section = .chats
        if let id { model.selectedChatID = id }
        show()
    }

    /// New chat with these files: a dropped folder becomes the folder to work in.
    func compose(_ urls: [URL]) {
        var folder: String?
        var files: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if isDirectory.boolValue, folder == nil { folder = url.path } else { files.append(url) }
        }
        model.section = .chats
        model.newChat = NewChatDraft(folder: folder, attachments: files)
        show()
    }

    func attach(_ urls: [URL], to chatID: String) {
        model.section = .chats
        model.selectedChatID = chatID
        model.pendingAttachments[chatID, default: []].append(contentsOf: urls)
        show()
    }

    func showAutomation(_ id: String?) {
        model.section = .automations
        if let id {
            model.automationDraft = nil
            model.selectedAutomationID = id
        } else {
            model.selectedAutomationID = nil
            model.automationDraft = AutomationDraftFactory.make(hub: services.hub)
        }
        show()
    }
}

// MARK: - Root

struct HubWindowView: View {
    @ObservedObject var model: HubWindowModel
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices

    var body: some View {
        Group {
            if LiquidGlass.isSuppressed {
                // Snapshots can't capture macOS 26's floating glass sidebar (as in Settings), so
                // they draw the same list as a plain column.
                HStack(spacing: 0) {
                    HubSidebar(model: model, hub: hub).frame(width: 290).background(Color.uiSidebar)
                    UIHairline(vertical: true)
                    page
                }
            } else {
                NavigationSplitView {
                    HubSidebar(model: model, hub: hub)
                        .uiSidebarColumn()
                        .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 400)
                } detail: {
                    page
                }
            }
        }
        .uiWindow()
        .background {
            // ⌘K from anywhere in the window.
            Button("Search Chats and Commands") { model.searching = true }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .sheet(isPresented: $model.searching) {
            HubSearchSheet(model: model, hub: hub, services: services)
        }
        .sheet(item: $model.project) { ref in
            ProjectSettingsSheet(path: ref.path, hub: hub) { model.project = nil }
        }
        .sheet(item: $model.newChat) { draft in
            NewChatSheet(draft: draft, hub: hub) { created in
                model.newChat = nil
                if let created { model.selectedChatID = created.id }
            }
            .environmentObject(services)
        }
    }

    /// The page, with a word above it when the agent service isn't there. Only the page: over the
    /// whole window the strip would cover the sidebar's search field.
    private var page: some View {
        detail
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) { connectionBanner }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.section {
        case .chats:
            if let id = model.selectedChatID, let chat = hub.chats.first(where: { $0.id == id }) {
                ChatDetailView(chat: chat, hub: hub, model: model)
                    .id(id)
            } else {
                HubStartView(hub: hub, model: model)
            }
        case .automations:
            if let draft = model.automationDraft {
                AutomationDetailView(item: HubAutomation(automation: draft), isNew: true, hub: hub, model: model)
                    .id("draft-\(draft.id)")
            } else if let id = model.selectedAutomationID, let item = hub.automations.first(where: { $0.id == id }) {
                AutomationDetailView(item: item, isNew: false, hub: hub, model: model)
                    .id(id)
            } else {
                HubPlaceholder(symbol: "clock.arrow.2.circlepath", title: "Choose an automation",
                               message: "Automations run an agent on a schedule, a keyboard shortcut, a folder change or a webhook, each in its own git worktree.")
                    .navigationTitle("Automations")
            }
        }
    }

    @ViewBuilder
    private var connectionBanner: some View {
        switch hub.connection {
        case .connected:
            EmptyView()
        case .connecting:
            banner(StatusNote(text: "Connecting to SkyDock's agent service…", kind: .info, symbol: "hourglass"), action: nil)
        case .off:
            banner(StatusNote(text: "Agents are off. Turn on “Run agents from SkyDock” in Settings → AI → Agents.", kind: .info, symbol: "power"), action: nil)
        case let .failed(message):
            banner(StatusNote(text: message, kind: .warning)) { hub.restartService() }
        }
    }

    private func banner(_ note: StatusNote, action: (() -> Void)?) -> some View {
        HStack(spacing: DS.Space.s) {
            note.font(.callout).lineLimit(2)
            Spacer()
            if let action { Button("Try Again", action: action) }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.s)
        .background(Color.uiSurface)
        .overlay(alignment: .bottom) { UIHairline() }
    }
}

/// What a pane shows with nothing chosen.
struct HubPlaceholder: View {
    let symbol: String
    let title: String
    var message: String?

    var body: some View {
        VStack(spacing: 6) {
            UITile(symbol: symbol, size: 40, tint: .uiMuted).padding(.bottom, 6)
            Text(title).font(.title3.weight(.medium))
            if let message {
                Text(message).foregroundStyle(Color.uiMuted).multilineTextAlignment(.center).frame(maxWidth: 380)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Detail chrome

extension View {
    /// A pane's title, subtitle and actions. In the app they go in the window's toolbar, so the
    /// system draws them (Liquid Glass on macOS 26) and content scrolls under them. Snapshots
    /// can't draw a window's toolbar, so there they're a header above the content instead.
    func detailChrome<Leading: View, Actions: View>(title: String, subtitle: String,
                                                    @ViewBuilder leading: () -> Leading,
                                                    @ViewBuilder actions: () -> Actions) -> some View {
        modifier(DetailChrome(title: title, subtitle: subtitle, leading: leading(), actions: actions()))
    }
}

private struct DetailChrome<Leading: View, Actions: View>: ViewModifier {
    let title: String
    let subtitle: String
    let leading: Leading
    let actions: Actions

    func body(content: Content) -> some View {
        if LiquidGlass.isSuppressed {
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.m) {
                    leading
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        Text(title).font(.headline).lineLimit(1)
                        Text(subtitle).font(.caption).foregroundStyle(Color.uiMuted).lineLimit(1)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: DS.Space.s)
                    HStack(spacing: DS.Space.xxs) { actions }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.uiIcon)
                        .fixedSize()
                }
                .padding(.horizontal, DS.Space.l)
                .padding(.vertical, 10)
                UIHairline()
                content
            }
        } else {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .toolbar {
                    // The system draws its own toolbar buttons.
                    ToolbarItemGroup(placement: .primaryAction) { Group { actions }.buttonStyle(.automatic).tint(.uiInk) }
                }
        }
    }
}

extension View {
    /// A panel on the trailing side, such as a chat's notes and files: the system inspector on
    /// macOS 14 and later (it resizes, and takes its place beside the toolbar), a fixed column
    /// before, and in snapshots.
    func sidePanel<Panel: View>(isPresented: Binding<Bool>, @ViewBuilder panel: () -> Panel) -> some View {
        modifier(SidePanel(isPresented: isPresented, panel: panel()))
    }
}

private struct SidePanel<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let panel: Panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *), !LiquidGlass.isSuppressed {
            content.inspector(isPresented: $isPresented) {
                panel.inspectorColumnWidth(min: 260, ideal: 300, max: 420)
            }
        } else {
            HStack(spacing: 0) {
                content
                if isPresented {
                    UIHairline(vertical: true)
                    panel
                        .frame(width: 290)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
        }
    }
}

// MARK: - Sidebar

struct HubSidebar: View {
    @ObservedObject var model: HubWindowModel
    @ObservedObject var hub: AgentHub
    @State private var query = ""
    @State private var grouping = Grouping.project
    @State private var renaming: ChatSession?
    @State private var renameText = ""
    @State private var deleting: ChatSession?
    /// Chats whose conversation (not just title) has the search words, from the agent service.
    @State private var contentMatches: Set<String> = []
    @State private var contentSearch: DispatchWorkItem?

    enum Grouping: String, CaseIterable, Identifiable {
        case project = "Project", recent = "Recent"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s) {
                UISegmented("Show", selection: $model.section,
                            segments: HubWindowModel.Section.allCases.map { .init(value: $0, title: $0.rawValue) }, fills: true)
                if model.section == .chats {
                    Menu {
                        Picker("Group by", selection: $grouping) {
                            ForEach(Grouping.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Show Archived", isOn: $model.showArchived)
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.uiIcon)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Group and filter")
                    .accessibilityLabel("Group and filter")
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.s)
            if LiquidGlass.isSuppressed {
                // Snapshots have no toolbar to hold the search field.
                SidebarSearchField(text: $query, placeholder: searchPrompt)
                    .padding(.horizontal, DS.Space.m)
                    .padding(.bottom, DS.Space.s)
            }

            switch model.section {
            case .chats: chatList
            case .automations: automationList
            }
        }
        .modifier(SidebarChrome(query: $query, prompt: searchPrompt) { newButton })
        .onChange(of: query) { searchConversations($0) }
        .alert("Rename Chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Rename") {
                if let chat = renaming { hub.rename(chat, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleting.map { "Delete “\($0.title)”?" } ?? "", isPresented: Binding(get: { deleting != nil },
                                                                                               set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let chat = deleting {
                    if model.selectedChatID == chat.id { model.selectedChatID = nil }
                    hub.delete(chat)
                }
                deleting = nil
            }
        } message: {
            Text("The transcript is removed from this Mac, and the agent's own copy is deleted where it supports that.")
        }
    }

    private var searchPrompt: String { model.section == .chats ? "Search chats" : "Search automations" }

    @ViewBuilder private var newButton: some View {
        if model.section == .chats {
            Button {
                model.selectedChatID = nil
                model.startFocus += 1
            } label: { Label("New Chat", systemImage: "square.and.pencil") }
            .keyboardShortcut("n", modifiers: .command)
            .help("New chat (⌘N)")
            .disabled(!hub.isConnected)
        } else {
            Button {
                model.selectedAutomationID = nil
                model.automationDraft = AutomationDraftFactory.make(hub: hub)
            } label: { Label("New Automation", systemImage: "clock.badge.plus") }
            .keyboardShortcut("n", modifiers: .command)
            .help("New automation (⌘N)")
            .disabled(!hub.isConnected)
        }
    }

    // MARK: Chats

    private var filteredChats: [ChatSession] {
        hub.chats.filter {
            (model.showArchived || !$0.archived) && (ChatGrouping.matches($0, query: query) || contentMatches.contains($0.id))
        }
    }

    /// Looks for the words in every chat's messages and answers too, a moment after typing stops.
    private func searchConversations(_ text: String) {
        contentSearch?.cancel()
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 2 else {
            contentMatches = []
            return
        }
        let work = DispatchWorkItem {
            hub.call(DaemonMethod.sessionsList, ["query": .string(words), "includeArchived": true, "limit": 300]) { result in
                guard query.trimmingCharacters(in: .whitespacesAndNewlines) == words, case let .success(value) = result else { return }
                contentMatches = Set(((try? value["sessions"]?.decode([ChatSession].self)) ?? []).map(\.id))
            }
        }
        contentSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private var chatList: some View {
        VStack(spacing: 0) {
            let groups = grouping == .project ? ChatGrouping.byProject(filteredChats) : ChatGrouping.byRecency(filteredChats)
            List(selection: $model.selectedChatID) {
                ForEach(groups, id: \.title) { group in
                    Section {
                        ForEach(group.chats) { chat in
                            SidebarChatRow(chat: chat, waiting: chat.status == .awaitingApproval || hub.hasPending(chat.id))
                                .quietSelection(model.selectedChatID == chat.id)
                                .tag(chat.id)
                                .contextMenu { contextMenu(for: chat) }
                        }
                    } header: {
                        Text(group.title).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.uiFaint)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .overlay {
                if filteredChats.isEmpty {
                    Text(query.isEmpty ? "No chats yet" : "No chats match").foregroundStyle(Color.uiMuted)
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for chat: ChatSession) -> some View {
        Button("Rename…") {
            renameText = chat.title
            renaming = chat
        }
        Button("Fork") { hub.fork(chat) { model.selectedChatID = $0.id } }
        if !chat.status.isActive {
            Button("Resume") { hub.resume(chat) }
        } else {
            Button("Stop") { hub.cancel(chat) }
        }
        Divider()
        if chat.hasFolder {
            Button("Show Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: chat.workspacePath)]) }
            if chat.transport == .acp {
                Button("Project Settings…") { model.project = ProjectRef(path: chat.workspacePath) }
            }
        }
        Button("Copy Chat ID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(chat.id, forType: .string)
        }
        Divider()
        Button(chat.archived ? "Unarchive" : "Archive") { hub.archive(chat, !chat.archived) }
        Button("Delete…", role: .destructive) { deleting = chat }
    }

    // MARK: Automations

    private var filteredAutomations: [HubAutomation] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return hub.automations }
        return hub.automations.filter { item in
            let text = (item.automation.name + " " + item.automation.promptTemplate + " " + item.automation.workspacePath).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    private var automationList: some View {
        List(selection: Binding(get: { model.automationDraft == nil ? model.selectedAutomationID : nil },
                                set: { id in
                                    // Losing the selection isn't a choice: an open draft stays.
                                    if id == nil, model.automationDraft != nil { return }
                                    model.automationDraft = nil
                                    model.selectedAutomationID = id
                                })) {
            ForEach(filteredAutomations) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: HubFormat.symbol(for: item.automation.trigger))
                            .foregroundStyle(item.automation.enabled ? Color.uiInk : .uiFaint)
                            .frame(width: 16)
                        Text(item.automation.name).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 4)
                        SidebarRunBadge(run: item.lastRun, running: item.isRunning)
                    }
                    Text(HubFormat.triggerSummary(item)).font(.caption).foregroundStyle(Color.uiMuted).lineLimit(1)
                        .padding(.leading, 22)
                }
                .padding(.vertical, 3)
                .quietSelection(model.automationDraft == nil && model.selectedAutomationID == item.id)
                .tag(item.id)
                .contextMenu {
                    Button("Run Now") { hub.runAutomation(item) }
                    Button(item.automation.enabled ? "Pause" : "Resume") { hub.setAutomation(item, enabled: !item.automation.enabled) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .overlay {
            if filteredAutomations.isEmpty {
                Text(hub.automations.isEmpty ? "No automations yet" : "No automations match").foregroundStyle(Color.uiMuted)
            }
        }
    }
}

/// The sidebar's search field and New button. In the app they're the system's: the search
/// field at the top of the sidebar (Liquid Glass on macOS 26, ⌘F reaches it) and the button in
/// the toolbar. Snapshots have no toolbar, so the sidebar draws its own search field there.
private struct SidebarChrome<NewButton: View>: ViewModifier {
    @Binding var query: String
    let prompt: String
    @ViewBuilder let newButton: NewButton

    func body(content: Content) -> some View {
        if LiquidGlass.isSuppressed {
            content
        } else {
            content
                .searchable(text: $query, placement: .sidebar, prompt: prompt)
                .toolbar { ToolbarItem(placement: .primaryAction) { newButton.buttonStyle(.automatic).tint(.uiInk) } }
        }
    }
}

struct SidebarChatRow: View {
    let chat: ChatSession
    let waiting: Bool

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if chat.status == .running && !waiting {
                    UISpinner()
                } else {
                    ChatIcon(chat: chat, size: 16)
                }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.title).foregroundStyle(Color.uiInk).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(Color.uiFaint).lineLimit(1)
            }
            Spacer(minLength: 2)
            if waiting {
                UIBadge(text: "Needs you", tone: .warning, live: true).help("Waiting for your approval")
            } else if chat.status == .error {
                UIBadge(text: "Failed", tone: .danger).help(chat.lastError ?? "Error")
            } else if chat.archived {
                Image(systemName: "archivebox").foregroundStyle(Color.uiMuted)
            }
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        [chat.agentName, chat.origin == .automation ? "automation" : (chat.origin == .mcp ? "started by an agent" : nil),
         HubFormat.relative(chat.updatedAt)].compactMap { $0 }.joined(separator: " · ")
    }
}

struct SidebarRunBadge: View {
    let run: AutomationRun?
    let running: Bool

    var body: some View {
        if running {
            UISpinner(size: 13)
        } else if let run {
            Image(systemName: HubFormat.symbol(for: run.status))
                .foregroundStyle(HubFormat.color(for: run.status))
                .help("Last run: \(HubFormat.title(for: run.status)), \(HubFormat.relative(run.finishedAt ?? run.startedAt))")
        }
    }
}

struct SidebarSearchField: View {
    @Binding var text: String
    var placeholder: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.uiFaint)
            TextField("", text: $text, prompt: Text(placeholder).foregroundColor(.uiPlaceholder)).textFieldStyle(.plain)
        }
        .uiField()
        .accessibilityLabel(placeholder)
    }
}
