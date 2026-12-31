import AppKit
import SwiftUI
import SkyDockKit

// The Agents window's start screen: one box to ask a model anything (through the LLM gateway,
// no folder needed) or to give an agent a task in a folder.

/// A chat's icon: its agent's, or the gateway's mark for chats with a model.
struct ChatIcon: View {
    let chat: ChatSession
    var size: CGFloat = 20

    var body: some View {
        if chat.transport == .llm {
            GatewayChatMark(size: size)
        } else {
            AgentIcon(kind: chat.provider.agentKind, size: size)
        }
    }
}

/// The mark of chats that go through the gateway: SkyDock's sky blue, never a provider's color.
struct GatewayChatMark: View {
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [.brandSky, .brandDeepSky], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .accessibilityHidden(true)
    }
}

/// Who answers a message sent from the start screen.
enum StartTarget: Hashable {
    /// A model through the gateway (`skydock/auto`, a route or `provider/model`).
    case gateway(String)
    /// An agent working in a folder.
    case agent(AgentProvider)
}

/// One starter under the box.
private struct Starter: Identifiable {
    let id: String
    let symbol: String
    let title: String
    let detail: String
    let prompt: String
    let needsFolder: Bool
}

struct HubStartView: View {
    @ObservedObject var hub: AgentHub
    @ObservedObject var model: HubWindowModel
    @EnvironmentObject var services: AppServices
    @State private var draft = ""
    @State private var attachments: [URL] = []
    @State private var target: StartTarget = .gateway(GatewayChat.defaultModel)
    @State private var folder = ""
    @State private var gateway: GatewayStatusInfo?
    @State private var sending = false
    @State private var error: String?
    @State private var chosen = false
    /// MCP profiles a chat with a model can take its tools from.
    @State private var profiles: [MCPProfile] = []
    /// The profile chats with a model start with ("" for none), kept between launches.
    @AppStorage("hub.start.toolProfile") private var toolProfileID = ""

    private static let starters = [
        Starter(id: "explain", symbol: "lightbulb", title: "Explain something", detail: "Any model · no folder",
                prompt: "Explain how HTTP/3 differs from HTTP/2, in two short paragraphs.", needsFolder: false),
        Starter(id: "write", symbol: "pencil.line", title: "Help me write", detail: "Any model · no folder",
                prompt: "Rewrite this so it's clear and friendly:\n\n", needsFolder: false),
        Starter(id: "fix", symbol: "checkmark.diamond", title: "Fix the failing tests", detail: "An agent in your project",
                prompt: "Run the tests, find out why any fail, and fix them.", needsFolder: true),
    ]

    /// The models the gateway can answer with: routes, Auto, Local, then each provider's.
    private var gatewayModels: [AgentModelInfo] { gateway.map { GatewayChat.models($0.config) } ?? [] }

    /// Folders of recent chats, newest first.
    private var recentFolders: [String] {
        var seen = Set<String>()
        return hub.chats.filter(\.hasFolder).sorted { $0.updatedAt > $1.updatedAt }.map(\.workspacePath)
            .filter { seen.insert($0).inserted }.prefix(8).map { $0 }
    }

    private var isGateway: Bool { if case .gateway = target { return true } else { return false } }

    /// The tool profile a new chat with a model gets, when it still exists.
    private var toolProfile: MCPProfile? { profiles.first { $0.id == toolProfileID } }

    private var targetName: String {
        switch target {
        case let .gateway(id): return AgentModelInfo.name(of: id, in: gatewayModels) ?? GatewayChat.label(forModel: id)
        case let .agent(provider): return provider.displayName
        }
    }

    /// Under the box: who answers, where, and what they may do.
    private var summary: String {
        switch target {
        case let .gateway(id):
            if gateway != nil, gatewayModels.isEmpty {
                return "Add a provider in Settings → AI → Models to chat with a model."
            }
            let first = gateway.flatMap { GatewayChat.firstProvider(forModel: id, in: $0.config)?.name }
            let tools = toolProfile.map { "tools from \($0.name), and asks you before each call" } ?? "no tools"
            return "\(targetName) answers with your models\(first.map { " (\($0) first)" } ?? ""). No folder, \(tools)."
        case let .agent(provider):
            guard !folder.isEmpty else { return "Choose the folder \(provider.displayName) works in." }
            let project = hub.project(for: (folder as NSString).expandingTildeInPath)
            let modeID = project?.defaults(for: provider).permissionMode ?? ProviderCatalog.defaultMode(for: provider)
            let mode = ProviderCatalog.profile(for: provider).knownModes.first { $0.id == modeID }
            let asks = mode?.isUnrestricted == true ? "works without asking" : "asks before it edits files or runs commands"
            let follows = project?.promptPreamble != nil ? " It gets this project's instructions." : ""
            let models = hub.settings(for: provider).chatAuth == .gateway ? " with \(hub.chatModelsSummary(for: provider))" : ""
            return "\(provider.displayName) works in \((folder as NSString).lastPathComponent)\(models) and \(asks).\(follows)"
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.l) {
                VStack(spacing: DS.Space.m) {
                    GatewayChatMark(size: 44)
                    Text("What should we work on?")
                        .font(.system(size: 28, weight: .semibold))
                        .tracking(-0.5)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.top, hub.pending.isEmpty ? 84 : 48)
                .padding(.bottom, DS.Space.s)
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ChatComposer(text: $draft, attachments: $attachments, running: false, sending: sending,
                                 placeholder: "Ask anything, or describe a task for an agent…", send: send, stop: {},
                                 focusToken: model.startFocus, chips: AnyView(chips), minTextHeight: 52)
                    Text(summary).font(.caption).foregroundStyle(Color.uiFaint).padding(.horizontal, DS.Space.xs)
                    if let error {
                        StatusNote(text: error, kind: .error).font(.callout).padding(.horizontal, DS.Space.xs)
                    }
                }
                starterCards
                AgentInbox(hub: hub) { model.selectedChatID = $0 }
                Spacer(minLength: 40)
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, DS.Space.xxl)
            .frame(maxWidth: .infinity)
            .background(alignment: .top) { GlowBackdrop().frame(height: 420) }
        }
        .navigationTitle("New Chat")
        .onAppear(perform: setUp)
        .onChange(of: hub.isConnected) { connected in
            if connected {
                loadGateway()
                loadProfiles()
            }
        }
    }

    // MARK: Pieces

    private var chips: some View {
        HStack(spacing: 6) {
            targetMenu
            // A chat with a model has tools but no folder. The folder stays offered, so it's clear
            // how to work in one: choosing a folder hands the chat to an agent.
            if isGateway { toolsMenu }
            folderMenu
        }
    }

    private var targetMenu: some View {
        Menu {
            Section("Your models") {
                if gatewayModels.isEmpty {
                    Button("Add Models…") { services.openSettings(.gateway) }
                } else {
                    ForEach(gatewayModels) { option in
                        Button { choose(.gateway(option.id)) } label: {
                            menuItem(option.detail.map { "\(option.name) · \($0)" } ?? option.name, selected: target == .gateway(option.id))
                        }
                    }
                }
            }
            Section("Agents in a folder") {
                ForEach(AgentProvider.allCases) { provider in
                    Button { choose(.agent(provider)) } label: {
                        menuItem("\(provider.displayName) · \(provider.agentName)", selected: target == .agent(provider))
                    }
                }
            }
            Divider()
            Button("More Options…") { model.newChat = NewChatDraft(folder: folder.isEmpty ? nil : folder, attachments: attachments) }
        } label: {
            HStack(spacing: 5) {
                switch target {
                case .gateway: GatewayChatMark(size: 14)
                case let .agent(provider): AgentIcon(kind: provider.agentKind, size: 14)
                }
                Text(targetName).lineLimit(1)
                UIMenuChevron()
            }
        }
        .uiMenuChip()
        .font(.callout.weight(.medium))
        .uiField(height: 24, horizontal: 8)
        .fixedSize()
        .help(isGateway ? "The model that answers" : "The agent that does the work")
        .accessibilityLabel("Answered by \(targetName)")
    }

    /// Which MCP profile's tools a chat with a model may use. SkyDock's own tools stay with
    /// agents in a folder, so only the profile's servers count.
    private var toolsMenu: some View {
        Menu {
            Button { toolProfileID = "" } label: { menuItem("No Tools", selected: toolProfile == nil) }
            let usable = profiles.filter { !$0.serverIDs.isEmpty }
            if !usable.isEmpty {
                Section("Tools from a profile") {
                    ForEach(usable) { profile in
                        Button { toolProfileID = profile.id } label: { menuItem(profile.name, selected: toolProfileID == profile.id) }
                    }
                }
            }
            Divider()
            Button("Edit Profiles…") { services.openSettings(.aiTools) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "wrench.and.screwdriver")
                Text(toolProfile?.name ?? "No tools").lineLimit(1)
                UIMenuChevron()
            }
        }
        .uiMenuChip()
        .font(.callout.weight(.medium))
        .uiField(height: 24, horizontal: 8)
        .fixedSize()
        .help("MCP tools the model may use. It asks you before each call.")
        .accessibilityLabel(toolProfile.map { "Tools from \($0.name)" } ?? "No tools")
    }

    private var folderMenu: some View {
        Menu {
            if isGateway {
                Text("A model can't work in a folder.")
                Text("Choosing one switches to \(folderAgent.displayName), which can.")
                Divider()
            }
            ForEach(recentFolders, id: \.self) { path in
                Button { pick(folder: path) } label: {
                    menuItem((path as NSString).abbreviatingWithTildeInPath, selected: !isGateway && folder == path)
                }
            }
            if !recentFolders.isEmpty { Divider() }
            Button("Choose…", action: chooseFolder)
            if !folder.isEmpty, !isGateway {
                Divider()
                Button("Project Settings…") { model.project = ProjectRef(path: (folder as NSString).expandingTildeInPath) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                Text(isGateway ? "No folder" : folder.isEmpty ? "Choose a folder" : (folder as NSString).lastPathComponent)
                    .lineLimit(1)
                UIMenuChevron()
            }
        }
        .uiMenuChip()
        .font(.callout.weight(.medium))
        .uiField(height: 24, horizontal: 8)
        .fixedSize()
        .help(isGateway ? "A model can't work in a folder. Choose one to hand the chat to an agent."
                        : folder.isEmpty ? "The project folder the agent works in" : folder)
    }

    @ViewBuilder
    private func menuItem(_ title: String, selected: Bool) -> some View {
        if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    private var starterCards: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            ForEach(Self.starters) { starter in
                Button { use(starter) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Image(systemName: starter.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.uiMuted)
                            .frame(height: 18).padding(.bottom, 4)
                            .accessibilityHidden(true)
                        Text(starter.title).font(.body.weight(.medium)).foregroundStyle(Color.uiInk)
                        Text(starter.detail).font(.caption).foregroundStyle(Color.uiFaint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(UICardButtonStyle())
                .help(starter.prompt)
            }
        }
    }

    // MARK: Actions

    private func setUp() {
        if folder.isEmpty, let recent = recentFolders.first { folder = recent }
        if !chosen, let last = hub.chats.filter({ $0.origin == .user }).max(by: { $0.updatedAt < $1.updatedAt }) {
            target = last.transport == .llm ? .gateway(last.model ?? GatewayChat.defaultModel) : .agent(last.provider)
        }
        loadGateway()
        loadProfiles()
    }

    private func loadProfiles() {
        hub.call(DaemonMethod.mcpProfilesList) { result in
            guard case let .success(value) = result else { return }
            profiles = (try? value["profiles"]?.decode([MCPProfile].self)) ?? []
        }
    }

    private func loadGateway() {
        hub.call(DaemonMethod.gatewayStatus) { result in
            guard case let .success(value) = result, let status = GatewayStatusInfo(value) else { return }
            gateway = status
            // A model the gateway no longer offers falls back to Auto.
            if case let .gateway(id) = target, !GatewayChat.models(status.config).contains(where: { $0.id == id }) {
                target = .gateway(GatewayChat.defaultModel)
            }
        }
    }

    private func choose(_ next: StartTarget) {
        chosen = true
        target = next
        error = nil
        if case .agent = next, folder.isEmpty, let recent = recentFolders.first { folder = recent }
    }

    private func use(_ starter: Starter) {
        draft = starter.prompt
        if starter.needsFolder {
            if isGateway { choose(.agent(.claude)) }
        } else if !isGateway {
            choose(.gateway(GatewayChat.defaultModel))
        }
        model.startFocus += 1
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pick(folder: url.path)
    }

    /// The agent a folder hands a chat with a model to: the folder's project's agent, else the
    /// agent of your last chat in a folder, else the first one that's ready (Claude when none is).
    private var folderAgent: AgentProvider {
        if !folder.isEmpty, let provider = hub.project(for: (folder as NSString).expandingTildeInPath)?.provider {
            return provider
        }
        let ready = Set(hub.providers.filter { $0.state == .ready }.map(\.provider))
        if let last = hub.chats.filter({ $0.hasFolder && $0.origin == .user }).max(by: { $0.updatedAt < $1.updatedAt })?.provider,
           ready.isEmpty || ready.contains(last) {
            return last
        }
        return AgentProvider.allCases.first(where: ready.contains) ?? .claude
    }

    /// A folder whose project names an agent switches to it, unless you picked one yourself.
    /// With a model, a folder always switches to an agent: a model can't work in one.
    private func pick(folder path: String) {
        let wasGateway = isGateway
        folder = path
        if let provider = hub.project(for: (path as NSString).expandingTildeInPath)?.provider, !chosen || wasGateway {
            target = .agent(provider)
        } else if wasGateway {
            target = .agent(folderAgent)
        }
        if wasGateway { chosen = true }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !sending else { return }
        var params: [(String, JSONValue?)] = [
            ("prompt", .string(text)),
            ("attachments", attachments.isEmpty ? nil : ChatComposer.json(for: attachments)),
        ]
        switch target {
        case let .gateway(id):
            params += [("transport", "llm"), ("model", .string(id)),
                       ("mcpProfileId", toolProfile.map { JSONValue.string($0.id) })]
        case let .agent(provider):
            guard !folder.isEmpty else {
                error = "Choose the folder \(provider.displayName) works in."
                return
            }
            params += [("provider", .string(provider.rawValue)), ("workspacePath", .string((folder as NSString).expandingTildeInPath))]
        }
        error = nil
        sending = true
        hub.call(DaemonMethod.sessionsCreate, .object(dropNils: params), timeout: 60) { result in
            sending = false
            switch result {
            case let .success(value):
                draft = ""
                attachments = []
                if let chat = try? value["session"]?.decode(ChatSession.self) { model.selectedChatID = chat.id }
            case let .failure(failure):
                error = AgentHub.message(for: failure)
            }
        }
    }
}

/// What agents are up to, under the start screen's box: requests waiting for you, each with its
/// answer buttons, then chats at work.
private struct AgentInbox: View {
    @ObservedObject var hub: AgentHub
    let open: (String) -> Void
    /// Allow works only after the requests have been on screen for a moment, as everywhere.
    @State private var armed = false

    private var running: [ChatSession] {
        hub.chats.filter { $0.status == .running && !hub.hasPending($0.id) && !$0.archived }
    }

    var body: some View {
        let pending = Array(hub.pending.prefix(3)), working = Array(running.prefix(4))
        if !pending.isEmpty || !working.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                if !pending.isEmpty {
                    group("Needs you", count: hub.pending.count, tone: .warning) {
                        ForEach(Array(pending.enumerated()), id: \.element.id) { index, request in
                            if index > 0 { UIHairline() }
                            requestRow(request)
                        }
                    }
                }
                if !working.isEmpty {
                    group("Running", count: running.count, tone: .neutral) {
                        ForEach(Array(working.enumerated()), id: \.element.id) { index, chat in
                            if index > 0 { UIHairline() }
                            chatRow(chat)
                        }
                    }
                }
            }
            .padding(.top, DS.Space.s)
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + AgentHub.armingDelay) { armed = true } }
            // A request that just arrived gets the same moment before Allow works.
            .onChange(of: hub.pending.map(\.id)) { _ in
                armed = false
                DispatchQueue.main.asyncAfter(deadline: .now() + AgentHub.armingDelay) { armed = true }
            }
        }
    }

    private func group<Rows: View>(_ title: String, count: Int, tone: UITone, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: 6) {
                Text(title).font(.callout.weight(.medium)).foregroundStyle(Color.uiMuted)
                UIBadge(text: "\(count)", tone: tone)
            }
            .padding(.horizontal, DS.Space.xs)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows() }.uiCard(radius: DS.Radius.panel)
        }
    }

    private func requestRow(_ request: PermissionRequest) -> some View {
        HStack(spacing: 10) {
            AgentIcon(kind: request.provider.agentKind, size: 18)
            Button { open(request.sessionID) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(request.action).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text("\(request.provider.displayName) · \(request.project)").font(.caption).foregroundStyle(Color.uiFaint).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(request.detail ?? "Open the chat")
            Group {
                Button("Deny") { hub.respond(request, .deny) }.buttonStyle(.uiGhost)
                Button("Allow Once") { hub.respond(request, .allowOnce) }.buttonStyle(.uiPrimary).disabled(!armed)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 10)
    }

    private func chatRow(_ chat: ChatSession) -> some View {
        Button { open(chat.id) } label: {
            HStack(spacing: 10) {
                ChatIcon(chat: chat, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(chat.title).fontWeight(.medium).lineLimit(1)
                    Text("\(chat.agentName) · \(chat.projectName)").font(.caption).foregroundStyle(Color.uiFaint).lineLimit(1)
                }
                Spacer(minLength: DS.Space.s)
                UISpinner(size: 13)
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(chat.title), \(chat.agentName), working")
    }
}
