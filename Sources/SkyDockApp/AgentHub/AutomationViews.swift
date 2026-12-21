import AppKit
import Combine
import SwiftUI
import SkyDockKit

enum AutomationDraftFactory {
    /// A new automation: read-only, in its own worktree, on the most recent chat's folder.
    static func make(hub: AgentHub) -> Automation {
        let recent = hub.chats.first { $0.transport == .acp }
        return Automation(name: "", provider: recent?.provider ?? .claude, workspacePath: recent?.workspacePath ?? "",
                          promptTemplate: "", trigger: .manual, triggerConfig: [:], permissionPolicy: .readOnly,
                          isolation: .worktree, timeoutSeconds: 900)
    }

    static let cronPresets: [(title: String, expression: String)] = [
        ("Every hour", "0 * * * *"),
        ("Every weekday at 9:00", "0 9 * * 1-5"),
        ("Every day at 18:00", "0 18 * * *"),
        ("Every Monday at 8:00", "0 8 * * 1"),
        ("Every 15 minutes", "*/15 * * * *"),
    ]
}

/// One automation: its settings, its runs, and the live output of the one that's running.
struct AutomationDetailView: View {
    let item: HubAutomation
    let isNew: Bool
    @ObservedObject var hub: AgentHub
    @ObservedObject var model: HubWindowModel

    @State private var edited: Automation
    @State private var runs: [AutomationRun] = []
    @State private var saving = false
    @State private var error: String?
    @State private var profiles: [MCPProfile] = []
    @State private var remotes: [A2AAgentRecord] = []
    @State private var confirmDelete = false
    @State private var cancellable: AnyCancellable?
    @AppStorage("SkyDock.agentHub.showRuns") private var showRuns = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(item: HubAutomation, isNew: Bool, hub: AgentHub, model: HubWindowModel) {
        self.item = item
        self.isNew = isNew
        self.hub = hub
        self.model = model
        _edited = State(initialValue: item.automation)
    }

    private var changed: Bool { isNew || edited != item.automation }

    var body: some View {
        editor
        // Runs sit beside the settings in the inspector, like a chat's notes and files, so the
        // form keeps the window's full height at any width.
        .sidePanel(isPresented: runsShown) { runsPanel }
        .detailChrome(title: edited.name.isEmpty ? "New Automation" : edited.name, subtitle: subtitle) {
            Image(systemName: HubFormat.symbol(for: edited.trigger)).font(.title2).foregroundStyle(Color.accentColor)
        } actions: {
            headerActions
        }
        .onAppear(perform: setUp)
        .onChange(of: item.automation) { saved in
            // Picks up changes made elsewhere (Pause in the island) unless there are unsaved edits.
            if !changed || edited.updatedAt < saved.updatedAt { edited = saved }
        }
        .confirmationDialog("Delete “\(item.automation.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive, action: delete)
        } message: {
            Text("Its runs are deleted too. Chats its runs created are kept.")
        }
    }

    /// A new automation has no runs, so the panel stays closed until it's saved.
    private var runsShown: Binding<Bool> {
        Binding(get: { showRuns && !isNew }, set: { on in
            withAnimation(reduceMotion ? nil : DS.Motion.content) { showRuns = on }
        })
    }

    private var subtitle: String {
        isNew ? "Not saved yet" : HubFormat.triggerSummary(HubAutomation(automation: edited, nextRunAt: item.nextRunAt))
    }

    @ViewBuilder
    private var headerActions: some View {
        if !isNew {
            Toggle("Enabled", isOn: Binding(get: { item.automation.enabled }, set: { hub.setAutomation(item, enabled: $0) }))
                .toggleStyle(.switch)
                .help(item.automation.enabled ? "Pause it" : "Turn it back on")
            if item.isRunning, let runID = item.activeRunID {
                Button { hub.cancelRun(runID) } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Stop this run")
            } else {
                Button { hub.runAutomation(item) } label: { Label("Run Now", systemImage: "play.fill") }
                    .disabled(changed)
                    .help(changed ? "Save your changes first" : "Run it now")
            }
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                .help("Delete")
            Toggle(isOn: runsShown) {
                Label("Runs", systemImage: "sidebar.trailing")
            }
            .toggleStyle(.button)
            .help(showRuns ? "Hide runs" : "Show its runs and live output")
        }
    }

    // MARK: Editor

    private var editor: some View {
        Form {
            Section("What it does") {
                TextField("Name", text: $edited.name, prompt: Text("Nightly review"))
                Picker("Agent", selection: agentBinding) {
                    ForEach(AgentProvider.allCases) { Text($0.displayName).tag("acp:\($0.rawValue)") }
                    if !remotes.isEmpty {
                        Divider()
                        ForEach(remotes) { Text("\($0.name) (remote)").tag("a2a:\($0.id)") }
                    }
                }
                if edited.transport == .acp {
                    FolderField(title: "Folder", path: $edited.workspacePath)
                }
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text("Prompt")
                    TextArea(text: $edited.promptTemplate,
                             prompt: "What the agent does each time, such as: Review today's commits in {{project}}.",
                             minHeight: 110)
                    Text("Fill in with {{date}}, {{time}}, {{project}}, {{workspace}}, {{trigger}}, {{input}} (text sent with a webhook or Run), {{changed_files}} (folder changes).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("When it runs") {
                Picker("Trigger", selection: $edited.trigger) {
                    ForEach(AutomationTrigger.allCases) { Text($0.title).tag($0) }
                }
                triggerFields
            }
            Section {
                Picker("Approvals", selection: $edited.permissionPolicy) {
                    ForEach(PermissionPolicy.allCases) { Text($0.title).tag($0) }
                }
                if edited.permissionPolicy == .allowEditsInWorktree {
                    TextField("Allowed commands and tools", text: allowedToolsBinding,
                              prompt: Text("git status, npm test, mcp:github"))
                    Text("Edits inside its worktree are allowed. Commands run only if they start with one of these; MCP tools need mcp:<server>. Everything else is refused.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Isolation", selection: $edited.isolation) {
                    Text("Its own git worktree").tag(IsolationMode.worktree)
                    Text("The folder itself").tag(IsolationMode.none)
                }
                .disabled(edited.transport == .a2a)
                Stepper(value: timeoutMinutes, in: 1...360) {
                    Text("Time limit: \(timeoutMinutes.wrappedValue) min")
                }
                if edited.transport == .acp {
                    HStack {
                        Toggle("Spending limit", isOn: budgetEnabled)
                        Spacer()
                        if edited.maxCostUSD != nil {
                            TextField("Spending limit", value: budgetAmount, format: .currency(code: "USD"))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 96)
                            Text("per run").foregroundStyle(.secondary)
                        }
                    }
                    .help("Stops a run once its agent reports spending this much. Agents that don't report cost aren't limited.")
                    Picker("Agent mode", selection: modeBinding) {
                        Text("Agent default").tag("")
                        ForEach(ProviderCatalog.profile(for: edited.provider).knownModes) { Text($0.name).tag($0.id) }
                    }
                    if !modelChoices.isEmpty {
                        Picker("Model", selection: modelBinding) {
                            Text("Default").tag("")
                            Divider()
                            ForEach(modelChoices) { Text($0.name).tag($0.id) }
                        }
                    }
                    Picker("MCP tools", selection: profileBinding) {
                        Text("Default").tag("")
                        ForEach(profiles) { Text($0.name).tag($0.id) }
                    }
                }
                Toggle("Offer it to remote agents (A2A)", isOn: $edited.exposed)
            } header: {
                Text("Safety")
            } footer: {
                Text("Runs nobody watches answer the agent's requests with these rules. With “Ask me”, a request waits 5 minutes in the island, then is refused. A spending limit stops a run once its agent reports spending that much (agents that don't report cost aren't limited). Your Mac stays awake while it runs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // Save and Revert float over the form's end: glass on macOS 26, a bar before.
        .bottomBar {
            HStack {
                if let message = error ?? edited.validationError(), changed {
                    StatusNote(text: message, kind: error == nil ? .info : .error)
                        .font(.callout)
                        .lineLimit(2)
                }
                Spacer()
                if isNew {
                    Button("Cancel") { model.automationDraft = nil }.glassButtonStyle()
                } else if changed {
                    Button("Revert") { edited = item.automation; error = nil }.glassButtonStyle()
                }
                Button(action: save) {
                    if saving { ProgressView().controlSize(.small) } else { Text(isNew ? "Create" : "Save") }
                }
                .prominentGlassButtonStyle()
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!changed || saving || edited.validationError() != nil)
            }
            .padding(DS.Space.m)
        }
    }

    @ViewBuilder
    private var triggerFields: some View {
        switch edited.trigger {
        case .manual:
            Text("Run it from the island, the Command Bar, the CLI (skydock automation run), or from another agent with SkyDock's MCP tools.")
                .font(.caption).foregroundStyle(.secondary)
        case .cron:
            HStack {
                // The label in the body font; only the expression is monospaced.
                LabeledContent("Schedule") {
                    TextField("Schedule", text: configString("expression"), prompt: Text("0 9 * * 1-5"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .font(.system(.body, design: .monospaced))
                }
                Menu("Presets") {
                    ForEach(AutomationDraftFactory.cronPresets, id: \.expression) { preset in
                        Button(preset.title) { setConfig("expression", .string(preset.expression)) }
                    }
                }
                .fixedSize()
            }
            Text(cronPreview).font(.caption).foregroundStyle(.secondary)
        case .hotkey:
            HStack {
                Text("Shortcut")
                Spacer()
                KeyRecorder(combo: hotkeyBinding)
            }
            Text("Works everywhere while SkyDock is open.").font(.caption).foregroundStyle(.secondary)
        case .fsevent:
            FolderField(title: "Watch", path: configPath("path", fallback: edited.workspacePath))
            Stepper(value: configInt("debounce", default: 2), in: 1...300) {
                Text("Wait for \(configInt("debounce", default: 2).wrappedValue) s of quiet")
            }
            Stepper(value: configInt("cooldown", default: 30), in: 0...86_400, step: 30) {
                Text("At most once every \(configInt("cooldown", default: 30).wrappedValue) s")
            }
        case .webhook:
            if isNew {
                Text("Save it to get its address and token.").font(.caption).foregroundStyle(.secondary)
            } else if let url = item.webhookURL {
                CopyRow(title: "URL", value: url)
                if let token = item.webhookToken {
                    CopyRow(title: "Token", value: token, secret: true)
                    CopyRow(title: "Try it", value: "curl -X POST -H 'Authorization: Bearer \(token)' -d 'input text' \(url)", secret: true)
                }
                Text("Only apps on this Mac can reach it. POST text or JSON; it becomes {{input}}.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("The agent service's local server isn't running.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var cronPreview: String {
        guard let expression = edited.triggerConfig["expression"]?.stringValue, !expression.isEmpty else {
            return "Minute, hour, day of month, month, day of week. In your time zone."
        }
        do {
            let schedule = try CronSchedule(expression)
            guard let next = schedule.nextFire(after: Date()) else { return "This schedule never runs." }
            let nextText = "Next run: \(next.formatted(date: .abbreviated, time: .shortened))"
            return schedule.summary().map { "\($0). \(nextText)" } ?? nextText
        } catch {
            return "\(error)"
        }
    }

    // MARK: Runs

    private var runsPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let active = runs.first(where: { $0.status == .running }), let sessionID = active.sessionID,
               let chat = hub.chats.first(where: { $0.id == sessionID }) {
                HStack {
                    Label("Live output", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                    Spacer()
                    Button("Open Chat") { openChat(sessionID) }
                }
                .padding(.horizontal, DS.Space.l)
                .padding(.top, DS.Space.m)
                LiveTail(chat: chat, hub: hub)
                    .frame(height: 260)
                    .contentCard(padding: 0)
                    .padding(DS.Space.m)
                Divider()
            }
            Text("Runs").font(.headline).padding(.horizontal, DS.Space.l).padding(.top, DS.Space.m)
            if runs.isEmpty {
                Text("No runs yet. Run Now in the toolbar starts one.")
                    .font(.callout).foregroundStyle(.secondary).padding(DS.Space.l)
                Spacer()
            } else {
                List(runs) { run in RunRow(run: run, hub: hub, openChat: openChat) }
                    .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func openChat(_ id: String) {
        model.section = .chats
        model.selectedChatID = id
    }

    // MARK: Bindings

    private var agentBinding: Binding<String> {
        Binding(get: {
            edited.transport == .a2a ? "a2a:\(edited.a2aAgentID ?? "")" : "acp:\(edited.provider.rawValue)"
        }, set: { tag in
            if tag.hasPrefix("a2a:") {
                let id = String(tag.dropFirst(4))
                edited.transport = .a2a
                edited.a2aAgentID = id
                if let remote = remotes.first(where: { $0.id == id }) { edited.provider = remote.provider }
                edited.isolation = .none
                if edited.permissionPolicy == .allowEditsInWorktree { edited.permissionPolicy = .readOnly }
            } else if let provider = AgentProvider(rawValue: String(tag.dropFirst(4))) {
                edited.transport = .acp
                edited.a2aAgentID = nil
                edited.provider = provider
                edited.permissionMode = nil
                edited.model = nil
            }
        })
    }

    private var allowedToolsBinding: Binding<String> {
        Binding(get: { edited.allowedTools.joined(separator: ", ") }, set: { text in
            edited.allowedTools = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        })
    }

    private var budgetEnabled: Binding<Bool> {
        Binding(get: { edited.maxCostUSD != nil }, set: { on in edited.maxCostUSD = on ? (edited.maxCostUSD ?? 5) : nil })
    }

    private var budgetAmount: Binding<Double> {
        Binding(get: { edited.maxCostUSD ?? 5 }, set: { edited.maxCostUSD = min(max($0, 0.01), 10_000) })
    }

    private var timeoutMinutes: Binding<Int> {
        Binding(get: { max(1, edited.timeoutSeconds / 60) }, set: { edited.timeoutSeconds = $0 * 60 })
    }

    private var modeBinding: Binding<String> {
        Binding(get: { edited.permissionMode ?? "" }, set: { edited.permissionMode = $0.isEmpty ? nil : $0 })
    }

    private var modelBinding: Binding<String> {
        Binding(get: { edited.model ?? "" }, set: { edited.model = $0.isEmpty ? nil : $0 })
    }

    /// The provider's models from its last check, plus the saved one if it's no longer listed.
    private var modelChoices: [AgentModelInfo] {
        var models = hub.providers.first { $0.provider == edited.provider }?.models ?? []
        if let saved = edited.model, !models.contains(where: { $0.id == saved }) {
            models.append(AgentModelInfo(id: saved, name: saved))
        }
        return models
    }

    private var profileBinding: Binding<String> {
        Binding(get: { edited.mcpProfileID ?? "" }, set: { edited.mcpProfileID = $0.isEmpty ? nil : $0 })
    }

    private var hotkeyBinding: Binding<KeyCombo> {
        Binding(get: {
            KeyCombo(keyCode: UInt32(edited.triggerConfig["keyCode"]?.intValue ?? 0),
                     modifiers: UInt32(edited.triggerConfig["modifiers"]?.intValue ?? 0))
        }, set: { combo in
            setConfig("keyCode", JSONValue(Int(combo.keyCode)))
            setConfig("modifiers", JSONValue(Int(combo.modifiers)))
        })
    }

    private func configString(_ key: String) -> Binding<String> {
        Binding(get: { edited.triggerConfig[key]?.stringValue ?? "" }, set: { setConfig(key, .string($0)) })
    }

    private func configPath(_ key: String, fallback: String) -> Binding<String> {
        Binding(get: { edited.triggerConfig[key]?.stringValue ?? fallback }, set: { setConfig(key, .string($0)) })
    }

    private func configInt(_ key: String, default value: Int) -> Binding<Int> {
        Binding(get: { edited.triggerConfig[key]?.intValue ?? value }, set: { setConfig(key, JSONValue($0)) })
    }

    private func setConfig(_ key: String, _ value: JSONValue) {
        let base: JSONValue = edited.triggerConfig.objectValue == nil ? [:] : edited.triggerConfig
        edited.triggerConfig = base.setting(key, to: value)
    }

    // MARK: Actions

    private func setUp() {
        hub.call(DaemonMethod.mcpProfilesList) { result in
            if case let .success(value) = result { profiles = (try? value["profiles"]?.decode([MCPProfile].self)) ?? [] }
        }
        hub.call(DaemonMethod.a2aAgentsList) { result in
            if case let .success(value) = result { remotes = (try? value["agents"]?.decode([A2AAgentRecord].self)) ?? [] }
        }
        guard !isNew else { return }
        loadRuns()
        let id = item.id
        cancellable = hub.stream.sink { event in
            guard case let .run(run) = event, run.automationID == id else { return }
            if let index = runs.firstIndex(where: { $0.id == run.id }) { runs[index] = run } else { runs.insert(run, at: 0) }
        }
    }

    private func loadRuns() {
        hub.call(DaemonMethod.automationsRuns, ["automationId": .string(item.id), "limit": 50]) { result in
            if case let .success(value) = result { runs = (try? value["runs"]?.decode([AutomationRun].self)) ?? [] }
        }
    }

    private func save() {
        error = nil
        saving = true
        var automation = edited
        if automation.trigger == .fsevent, automation.triggerConfig["path"]?.stringValue == nil {
            automation.triggerConfig = (automation.triggerConfig.objectValue == nil ? [:] : automation.triggerConfig)
                .setting("path", to: .string(automation.workspacePath))
        }
        automation.workspacePath = (automation.workspacePath as NSString).expandingTildeInPath
        hub.save(automation) { result in
            saving = false
            switch result {
            case let .success(saved):
                edited = saved
                if isNew {
                    model.automationDraft = nil
                    model.selectedAutomationID = saved.id
                }
            case let .failure(failure):
                error = AgentHub.message(for: failure)
            }
        }
    }

    private func delete() {
        let id = item.id
        hub.call(DaemonMethod.automationsDelete, ["id": .string(id)]) { result in
            switch result {
            case .success:
                if model.selectedAutomationID == id { model.selectedAutomationID = nil }
            case let .failure(failure):
                hub.reportError("Couldn't delete the automation", failure)
            }
        }
    }
}

/// The editor beside the runs when the window is wide enough, else one under the other.
struct RunRow: View {
    let run: AutomationRun
    @ObservedObject var hub: AgentHub
    let openChat: (String) -> Void
    @State private var confirmDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if run.status == .running {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                } else {
                    Image(systemName: HubFormat.symbol(for: run.status)).foregroundStyle(HubFormat.color(for: run.status))
                }
                Text(HubFormat.title(for: run.status)).fontWeight(.medium)
                Spacer(minLength: DS.Space.xs)
                Text(run.startedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(run.startedAt.formatted(date: .complete, time: .shortened))
            }
            if let summary = run.summary ?? run.error, !summary.isEmpty {
                Text(summary).font(.caption).foregroundStyle(run.error == nil ? Color.secondary : Color.failure).lineLimit(3)
                    .textSelection(.enabled)
            }
            HStack(spacing: DS.Space.s) {
                Text([run.trigger, run.finishedAt.map { Format.duration($0.timeIntervalSince(run.startedAt)) }]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: DS.Space.xs)
                if let sessionID = run.sessionID {
                    Button("Transcript") { openChat(sessionID) }.buttonStyle(.link).font(.caption)
                }
                if let worktree = run.worktreePath {
                    Button("Show Changes") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree)]) }
                        .buttonStyle(.link).font(.caption)
                        .help("Its worktree: \(worktree)")
                    Button("Discard…") { confirmDiscard = true }
                        .buttonStyle(.link).font(.caption)
                        .help("Remove the worktree and its changes")
                        .confirmationDialog("Discard this run's changes?", isPresented: $confirmDiscard) {
                            Button("Discard Changes", role: .destructive) {
                                hub.call(DaemonMethod.automationsDiscardWorktree, ["runId": .string(run.id)], timeout: 60) { result in
                                    if case let .failure(error) = result { hub.reportError("Couldn't remove the worktree", error) }
                                }
                            }
                        } message: {
                            Text("The worktree and everything the agent changed in it are deleted. Your own working copy isn't touched.")
                        }
                }
                if run.status == .running {
                    Button("Stop") { hub.cancelRun(run.id) }.buttonStyle(.link).font(.caption)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// The running automation's output, as it streams.
struct LiveTail: View {
    let chat: ChatSession
    @ObservedObject var hub: AgentHub
    @StateObject private var transcript: ChatTranscriptModel

    init(chat: ChatSession, hub: AgentHub) {
        self.chat = chat
        self.hub = hub
        _transcript = StateObject(wrappedValue: ChatTranscriptModel(chatID: chat.id, hub: hub))
    }

    var body: some View {
        TranscriptView(transcript: transcript, hub: hub, chat: chat, compact: true)
            .id(chat.id)
    }
}

struct FolderField: View {
    let title: String
    @Binding var path: String

    var body: some View {
        HStack {
            TextField(title, text: $path, prompt: Text("~/Projects/app"))
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
                if panel.runModal() == .OK, let url = panel.url { path = url.path }
            }
        }
    }
}

/// A value with a copy button; secrets stay hidden until shown.
struct CopyRow: View {
    let title: String
    let value: String
    var secret = false
    @State private var revealed = false

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(secret && !revealed ? String(repeating: "•", count: 16) : value)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
            if secret {
                Button { revealed.toggle() } label: { Image(systemName: revealed ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless)
                    .help(revealed ? "Hide" : "Show")
                    .accessibilityLabel(revealed ? "Hide \(title.lowercased())" : "Show \(title.lowercased())")
            }
            CopyButton(text: { value }, label: "Copy \(title.lowercased())", concealed: secret)
        }
    }
}
