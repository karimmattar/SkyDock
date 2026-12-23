import AppKit
import SwiftUI
import SkyDockKit

/// Settings → AI → Agents: the agent service, providers and keys, approvals, remote (A2A) agents,
/// automations, agents in a terminal, and the notifications and usage all agents share.
/// MCP servers, profiles and SkyDock's own MCP endpoint are AI → Tools.
struct AgentHubSettings: View {
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @State private var confirmTurnOff = false

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Agents in SkyDock",
                          footer: "SkyDock runs Claude, GPT (Codex), Gemini and Antigravity for you in a background service, so chats and automations keep going when SkyDock restarts. Chats stay on this Mac, and API keys in your Keychain.") {
                ToggleRow(title: "Run agents from SkyDock",
                          subtitle: "Chats and automations in the Agents tab, approvals in the notch.",
                          isOn: Binding(get: { settings.prefs.agentHubEnabled }, set: { on in
                              if !on && (hub.runningCount > 0 || hub.waitingCount > 0 || hub.automations.contains(where: \.isRunning)) {
                                  confirmTurnOff = true
                              } else {
                                  settings.prefs.agentHubEnabled = on
                              }
                          }))
                if settings.prefs.agentHubEnabled {
                    ServiceStatusRow(hub: hub)
                }
            }
            if settings.prefs.agentHubEnabled {
                ProvidersGroup(hub: hub)
                SettingsGroup(title: "Approvals",
                              footer: "While the approval card shows: ⌘↵ Allow Once, ⇧⌘↵ Allow for the rest of the chat, ⌘⌫ Deny. Allow works only after the card has been up for a moment, so a shortcut meant for another app can't approve something you haven't seen.") {
                    ToggleRow(title: "Answer with keyboard shortcuts", isOn: $settings.prefs.permissionHotkeysEnabled)
                }
                RemoteAgentsGroups(hub: hub)
                SettingsGroup(title: "Automations") {
                    SettingRow(title: "\(hub.automations.count) automation\(hub.automations.count == 1 ? "" : "s")",
                               subtitle: "Write and manage them in the Agents window.") {
                        Button("Open Automations") { services.hubWindow.showAutomation(hub.automations.first?.id) }
                    }
                }
            }
            // Agents in a terminal report through their hooks, so they don't need the hub.
            TerminalAgentGroups(agents: services.agents)
        }
        .onAppear { services.agents.refreshInstallState() }
        .confirmationDialog("Stop running agents from SkyDock?", isPresented: $confirmTurnOff) {
            Button("Stop Agents and Turn Off", role: .destructive) { settings.prefs.agentHubEnabled = false }
        } message: {
            Text("Agents are working right now. Turning this off stops them.")
        }
    }
}

/// Settings → AI → Tools: MCP servers and profiles for agents and chats, their secrets, and
/// SkyDock's own MCP tools for other apps. They run in the agent service, so they need the hub.
struct AIToolsSettings: View {
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices

    var body: some View {
        SettingsPage {
            if settings.prefs.agentHubEnabled {
                MCPSettingsGroups(hub: hub)
            } else {
                SettingsGroup(title: "Tools",
                              footer: "MCP servers give agents and chats with a model tools, such as a browser, a database or your issue tracker. They run in the agent service.") {
                    SettingRow(title: "Agents are off", subtitle: "Turn on “Run agents from SkyDock” in Agents to add MCP servers.") {
                        Button("Agents") { services.openSettings(.agentHub) }
                    }
                }
            }
        }
    }
}

private struct ServiceStatusRow: View {
    @ObservedObject var hub: AgentHub

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                Spacer()
                Button("Restart") { hub.restartService() }
                    .help("Stops every agent, then starts the service again")
                Button("Show Log") {
                    let log = URL(fileURLWithPath: SkyDockHome.logsDirectory()).appendingPathComponent("skydockd.log")
                    if FileManager.default.fileExists(atPath: log.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([log])
                    } else {
                        NSWorkspace.shared.open(URL(fileURLWithPath: SkyDockHome.directory()))
                    }
                }
            }
            if let daemon = hub.daemon, hub.isConnected {
                Text("Version \(daemon.version) · \(daemon.runningChats) running · \(daemon.waitingChats) waiting · \(daemon.agentProcesses) agent processes\(daemon.preventingSleep ? " · keeping your Mac awake" : "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let note = hub.note {
                StatusNote(text: note, kind: .warning, symbol: "info.circle").font(.caption)
                Button("Open Login Items") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(url) }
                }
                .font(.caption)
            }
        }
    }

    private var title: String {
        switch hub.connection {
        case .connected: return "The agent service is running"
        case .connecting: return "Starting the agent service…"
        case .off: return "Off"
        case let .failed(message): return message
        }
    }

    private var color: Color {
        switch hub.connection {
        case .connected: return .success
        case .connecting: return .warning
        case .off: return .secondary
        case .failed: return .failure
        }
    }
}

// MARK: - Providers

private struct ProvidersGroup: View {
    @ObservedObject var hub: AgentHub
    @State private var checking: Set<AgentProvider> = []
    @State private var settings: [AgentProvider: ProviderSettings] = [:]
    @State private var gateway: GatewayStatusInfo?

    var body: some View {
        SettingsGroup(title: "Agents",
                      footer: "SkyDock installs Claude's and Codex's adapters and Gemini CLI at the versions it was tested with, and Node.js if your Mac needs it, from npm and nodejs.org. Antigravity's CLI comes from Google and updates itself. Sign in with each agent's own CLI (Sign In… opens it in Terminal), or save an API key here: it goes to your Keychain and only to that agent. With both, choose which one chats and automations use. Check runs a quick test session and lists the agent's models.") {
            ForEach(AgentProvider.allCases) { provider in
                ProviderRow(provider: provider, status: hub.providers.first { $0.provider == provider },
                            checking: checking.contains(provider), hub: hub,
                            settings: settings[provider] ?? ProviderSettings(provider: provider),
                            gateway: gateway, saveSettings: save) {
                    check(provider)
                }
            }
            HStack {
                Toggle("Install and update agents for me", isOn: Binding(get: { hub.autoInstallAdapters },
                                                                         set: { hub.setAutoInstallAdapters($0) }))
                    .help("Off: SkyDock installs an agent only when you click Install")
                    .disabled(!hub.isConnected)
                Spacer()
                Button("Check All") { AgentProvider.allCases.forEach(check) }
                    .disabled(!checking.isEmpty || !hub.isConnected)
            }
        }
        .onAppear(perform: loadSettings)
        .onChange(of: hub.isConnected) { connected in if connected { loadSettings() } }
    }

    private func loadSettings() {
        hub.call(DaemonMethod.providersSettings) { result in
            guard case let .success(value) = result else { return }
            let list = (try? value["settings"]?.decode([ProviderSettings].self)) ?? []
            settings = Dictionary(list.map { ($0.provider, $0) }, uniquingKeysWith: { _, last in last })
        }
        hub.call(DaemonMethod.gatewayStatus) { result in
            if case let .success(value) = result { gateway = GatewayStatusInfo(value) }
        }
    }

    private func save(_ updated: ProviderSettings) {
        settings[updated.provider] = updated
        guard let json = try? JSONValue(encoding: updated) else { return }
        hub.call(DaemonMethod.providersSetSettings, ["settings": json]) { result in
            if case let .failure(error) = result { hub.reportError("Couldn't save \(updated.provider.displayName)'s settings", error) }
            loadSettings()
        }
    }

    private func check(_ provider: AgentProvider) {
        checking.insert(provider)
        hub.call(DaemonMethod.providersCheck, ["provider": .string(provider.rawValue)], timeout: 120) { result in
            checking.remove(provider)
            if case let .failure(error) = result { hub.reportError("Couldn't check \(provider.displayName)", error) }
            hub.reloadProviders()
        }
    }
}

private struct ProviderRow: View {
    let provider: AgentProvider
    let status: ProviderStatus?
    let checking: Bool
    @ObservedObject var hub: AgentHub
    let settings: ProviderSettings
    let gateway: GatewayStatusInfo?
    let saveSettings: (ProviderSettings) -> Void
    let check: () -> Void
    @State private var key = ""
    @State private var editingKey = false

    private var models: [AgentModelInfo] {
        var models = status?.models ?? []
        if let saved = settings.defaultModel, !models.contains(where: { $0.id == saved }) {
            models.append(AgentModelInfo(id: saved, name: saved))
        }
        return models
    }

    private func auth(_ keyPath: WritableKeyPath<ProviderSettings, AuthSource>) -> Binding<AuthSource> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in
            var updated = settings
            updated[keyPath: keyPath] = value
            saveSettings(updated)
        })
    }

    /// Choosing where sign-ins come from matters once there's a key besides the agent's own
    /// sign-in, or the agent can run through the gateway.
    private var showsAuthChoice: Bool {
        status?.hasAPIKey == true || settings.chatAuth != .auto || settings.automationAuth != .auto
            || ProviderCatalog.profile(for: provider).supportsGateway
    }

    private var gatewayModel: Binding<String> {
        Binding(get: { settings.gatewayModel ?? "" }, set: { value in
            var updated = settings
            updated.gatewayModel = value.isEmpty ? nil : value
            saveSettings(updated)
        })
    }

    /// The gateway's routes and models, and the one saved even when the gateway no longer lists it.
    private var gatewayModels: [AgentModelInfo] {
        var models = gateway.map { GatewayChat.models($0.config) } ?? []
        if let saved = settings.gatewayModel, !models.contains(where: { $0.id == saved }) {
            models.append(AgentModelInfo(id: saved, name: GatewayChat.label(forModel: saved)))
        }
        return models
    }

    private var defaultModel: Binding<String> {
        Binding(get: { settings.defaultModel ?? "" }, set: { value in
            var updated = settings
            updated.defaultModel = value.isEmpty ? nil : value
            saveSettings(updated)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AgentIcon(kind: provider.agentKind, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(provider.displayName) · \(provider.agentName)")
                    // The state's symbol in its color; the words stay readable (yellow text isn't, on white).
                    Label {
                        Text(stateText).foregroundStyle(.secondary)
                    } icon: {
                        Circle().fill(stateColor).frame(width: 6, height: 6)
                    }
                    .labelStyle(CompactLabelStyle())
                    .font(.caption)
                }
                Spacer()
                if let action = installAction {
                    Button(action.title) { hub.installAdapter(provider, force: action.force) }
                        .disabled(!hub.isConnected)
                        .help(action.help)
                }
                if let status, status.canSignInInTerminal, status.state == .needsAuth || status.state == .failed {
                    Button("Sign In…") { hub.signIn(provider) }
                        .disabled(!hub.isConnected)
                        .help("Opens \(provider.agentName)'s own sign-in in Terminal. Click Check when you're done.")
                }
                if checking || installing {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Check", action: check).disabled(!hub.isConnected)
                }
                Button(status?.hasAPIKey == true ? "Change Key…" : "Add API Key…") { editingKey.toggle() }
                    .disabled(!hub.isConnected)
                    .help(keyHelp)
            }
            if let line = adapterLine {
                Group {
                    if adapter?.state == .failed { StatusNote(text: line) } else { Text(line).foregroundStyle(.secondary) }
                }
                .font(.caption).textSelection(.enabled).padding(.leading, 26)
            }
            if let status, status.state == .missing, adapter?.testedVersion == nil {
                HStack {
                    Text(status.installHint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button { copy(status.installHint) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help("Copy")
                        .accessibilityLabel("Copy the install command")
                }
                .padding(.leading, 26)
            } else if let detail = status?.detail, status?.state != .ready, status?.state != .missing {
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.leading, 26)
            }
            if !models.isEmpty {
                Picker("Default model", selection: defaultModel) {
                    Text(AgentModelInfo.name(of: status?.currentModel, in: models).map { "\(provider.agentName)'s default (\($0))" }
                         ?? "\(provider.agentName)'s default").tag("")
                    Divider()
                    ForEach(models) { option in Text(option.name).tag(option.id) }
                }
                .help("New chats and automations with \(provider.displayName) start with this model; each chat can switch.")
                .padding(.leading, 26)
            }
            if showsAuthChoice {
                Picker("Chats sign in with", selection: auth(\.chatAuth)) {
                    ForEach(AuthSource.options(for: provider)) { Text($0.title).tag($0) }
                }
                .padding(.leading, 26)
                Picker("Automations sign in with", selection: auth(\.automationAuth)) {
                    ForEach(AuthSource.options(for: provider)) { Text($0.title).tag($0) }
                }
                .padding(.leading, 26)
                .help("For example, keep chats on your plan and bill unattended automations to the API key")
            }
            if settings.usesGateway {
                Picker("SkyDock model", selection: gatewayModel) {
                    Text(ProviderCatalog.profile(for: provider).ownGatewayModelsTitle).tag("")
                    if !gatewayModels.isEmpty { Divider() }
                    ForEach(gatewayModels) { option in Text(option.name).tag(option.id) }
                }
                .help("Every model \(provider.agentName) asks for goes here. Its own models go to the providers in Models that list them.")
                .padding(.leading, 26)
                if let gateway, !gateway.running {
                    StatusNote(text: "Sharing models with apps is off, so these runs can't start. Turn on “Share with apps on this Mac” in Settings → AI → Models.")
                        .font(.caption)
                        .padding(.leading, 26)
                }
            }
            if editingKey {
                HStack {
                    SecureField(ProviderCatalog.profile(for: provider).apiKeySecret, text: $key)
                    Button("Save") { save(key) }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    if status?.hasAPIKey == true {
                        Button("Remove", role: .destructive) { save(nil) }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var adapter: AdapterStatus? { status?.adapter }
    private var installing: Bool { adapter?.state == .installing }

    /// Install, Update or Try Again for SkyDock's adapter, when it's the one this provider runs (or would).
    private var installAction: (title: String, force: Bool, help: String)? {
        guard let adapter, let tested = adapter.testedVersion, !installing,
              adapter.source != .custom, adapter.source != .pinned else { return nil }
        let size = adapter.size.map { " (about \($0))" } ?? ""
        if adapter.state == .failed { return ("Try Again", false, "Install \(provider.agentName) \(tested)\(size)") }
        if adapter.installedVersion == nil { return ("Install", false, "Download \(provider.agentName) \(tested)\(size)") }
        if adapter.needsInstall { return ("Update", false, "Update to \(tested), the version this SkyDock was tested with") }
        return nil
    }

    /// Where the agent comes from: SkyDock's install, the person's own, or what's happening to it.
    private var adapterLine: String? {
        guard let adapter else { return nil }
        switch adapter.state {
        case .installing: return (adapter.detail ?? "Installing") + "…"
        case .failed: return adapter.detail.map { "Install failed: \($0)" } ?? "Install failed"
        case .idle: break
        }
        switch adapter.source {
        case .skydock:
            // The status line above already shows the version the agent reported.
            guard let installed = adapter.installedVersion, installed != status?.version else { return "Installed by SkyDock" }
            return "Installed by SkyDock · \(installed)"
        case .custom: return "Runs the command set for it"
        case .pinned: return "Runs your copy in ~/.skydock/bin"
        case .system:
            return adapter.testedVersion != nil ? "Runs the copy on your PATH until SkyDock installs its own" : "Runs the copy on your PATH"
        case nil:
            return adapter.testedVersion.map { _ in "SkyDock installs it for you" + (adapter.size.map { " (about \($0))" } ?? "") }
        }
    }

    /// Gemini and Antigravity read the same key, so saving it for one saves it for both.
    private var keyHelp: String {
        let secret = ProviderCatalog.profile(for: provider).apiKeySecret
        let sharing = AgentProvider.allCases.filter { $0 != provider && ProviderCatalog.profile(for: $0).apiKeySecret == secret }
        guard !sharing.isEmpty else { return "Kept in your Keychain as \(secret)" }
        return "Kept in your Keychain as \(secret), which " + sharing.map(\.displayName).joined(separator: " and ") + " also uses"
    }

    private var stateText: String {
        guard let status else { return "Not checked yet" }
        var text: String
        switch status.state {
        case .ready: text = "Ready" + (status.version.map { " · \($0)" } ?? "")
        case .found: text = "Installed · not checked yet"
        case .missing: text = "Not installed"
        case .needsAuth: text = "Needs sign-in or an API key"
        case .failed: text = "Didn't start"
        }
        if status.hasAPIKey { text += " · API key saved" }
        return text
    }

    private var stateColor: Color {
        switch status?.state {
        case .ready: return .success
        case .needsAuth, .failed: return .warning
        default: return .secondary
        }
    }

    private func save(_ value: String?) {
        let name = ProviderCatalog.profile(for: provider).apiKeySecret
        hub.call(DaemonMethod.secretsSet, .object(dropNils: [("name", .string(name)), ("value", value.map(JSONValue.string))])) { result in
            switch result {
            case .success:
                key = ""
                editingKey = false
                hub.reloadProviders()
            case let .failure(error):
                hub.reportError("Couldn't save the key", error)
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - MCP

private struct MCPSettingsGroups: View {
    @ObservedObject var hub: AgentHub
    @State private var servers: [MCPServerConfig] = []
    @State private var profiles: [MCPProfile] = []
    @State private var secretNames: [String] = []
    @State private var endpoint: (url: String?, token: String, bridge: [String])?
    @State private var editingServer: MCPServerConfig?
    @State private var editingProfile: MCPProfile?
    @State private var newSecretName = ""
    @State private var newSecretValue = ""
    @State private var confirmNewToken = false
    @State private var deletingServer: MCPServerConfig?
    @State private var deletingProfile: MCPProfile?

    var body: some View {
        Group {
            SettingsGroup(title: "SkyDock's MCP tools",
                          footer: "Agents in SkyDock get these tools on their own (list, start and delete chats, hand off tasks, run automations, show a banner). Other apps can use them too: give them the local address and token, or the command, which works without a network.") {
                if let endpoint {
                    if let url = endpoint.url { CopyRow(title: "Address", value: url) }
                    CopyRow(title: "Token", value: endpoint.token, secret: true)
                    CopyRow(title: "Command", value: "skydock mcp")
                    HStack {
                        Spacer()
                        Button("New Token…") { confirmNewToken = true }
                            .help("Apps using the old token stop working until you give them the new one")
                    }
                } else {
                    Text("Available while the agent service runs.").foregroundStyle(.secondary)
                }
            }
            SettingsGroup(title: "MCP servers",
                          footer: "Servers you add here can be given to any agent through a profile. Commands run with your login shell's PATH; secrets come from your Keychain.") {
                ForEach(servers) { server in
                    HStack {
                        Image(systemName: server.transport == .http ? "network" : "terminal").foregroundStyle(.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(server.name)
                            Text(server.transport == .http ? (server.url ?? "") : ([server.command ?? ""] + server.args).joined(separator: " "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { server.enabled }, set: { on in
                            var updated = server
                            updated.enabled = on
                            saveServer(updated)
                        })).toggleStyle(.switch).labelsHidden()
                        Button("Edit…") { editingServer = server }
                        Button(role: .destructive) { deletingServer = server } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete")
                            .accessibilityLabel("Delete \(server.name)")
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Server…") { editingServer = MCPServerConfig(name: "", transport: .stdio) }
                }
            }
            SettingsGroup(title: "MCP profiles",
                          footer: "A profile is the set of servers a chat gets. New chats use the default profile unless you pick another.") {
                ForEach(profiles) { profile in
                    HStack {
                        Image(systemName: profile.isDefault ? "star.fill" : "star").foregroundStyle(profile.isDefault ? .yellow : .secondary)
                            .onTapGesture { if !profile.isDefault { var p = profile; p.isDefault = true; saveProfile(p) } }
                            .help(profile.isDefault ? "Default for new chats" : "Make default")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(profile.name)
                            Text(profileSummary(profile)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Edit…") { editingProfile = profile }
                        Button(role: .destructive) { deletingProfile = profile } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .disabled(profile.isDefault)
                            .help(profile.isDefault ? "The default profile can't be deleted" : "Delete")
                            .accessibilityLabel("Delete \(profile.name)")
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Profile…") { editingProfile = MCPProfile(name: "") }
                }
            }
            SettingsGroup(title: "Secrets",
                          footer: "Saved in your Keychain as user.<name>. Use them in a server's environment or headers, and in remote agents' tokens. SkyDock never shows them again.") {
                if !secretNames.isEmpty {
                    Text(secretNames.joined(separator: ", ")).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
                HStack {
                    TextField("Name", text: $newSecretName, prompt: Text("user.github_token"))
                    SecureField("Value", text: $newSecretValue)
                    Button("Save", action: saveSecret)
                        .disabled(newSecretName.isEmpty || newSecretValue.isEmpty)
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: hub.configVersion) { _ in load() }
        .sheet(item: $editingServer) { server in
            MCPServerEditor(server: server, secretNames: secretNames) { saved in
                editingServer = nil
                if let saved { saveServer(saved) }
            }
            .capsuleButtons()
        }
        .sheet(item: $editingProfile) { profile in
            MCPProfileEditor(profile: profile, servers: servers) { saved in
                editingProfile = nil
                if let saved { saveProfile(saved) }
            }
            .capsuleButtons()
        }
        .confirmationDialog("Make a new token?", isPresented: $confirmNewToken) {
            Button("New Token", role: .destructive) { loadEndpoint(rotate: true) }
        } message: {
            Text("Apps that use SkyDock's tools with the current token stop working until you give them the new one. Agents in SkyDock aren't affected.")
        }
        .confirmationDialog(deletingServer.map { "Delete “\($0.name)”?" } ?? "",
                            isPresented: Binding(get: { deletingServer != nil }, set: { if !$0 { deletingServer = nil } })) {
            Button("Delete", role: .destructive) {
                if let server = deletingServer { deleteServer(server) }
                deletingServer = nil
            }
        } message: {
            Text("Profiles that include it stop offering its tools. Chats already running keep it until they restart.")
        }
        .confirmationDialog(deletingProfile.map { "Delete “\($0.name)”?" } ?? "",
                            isPresented: Binding(get: { deletingProfile != nil }, set: { if !$0 { deletingProfile = nil } })) {
            Button("Delete", role: .destructive) {
                if let profile = deletingProfile { deleteProfile(profile) }
                deletingProfile = nil
            }
        } message: {
            Text("Chats and automations that use it switch to the default profile.")
        }
    }

    private func profileSummary(_ profile: MCPProfile) -> String {
        let names = profile.serverIDs.compactMap { id in servers.first { $0.id == id }?.name }
        var parts = names
        if profile.includeSkyDockTools { parts.insert("SkyDock", at: 0) }
        return parts.isEmpty ? "No servers" : parts.joined(separator: ", ")
    }

    private func load() {
        guard hub.isConnected else { return }
        hub.call(DaemonMethod.mcpServersList) { result in
            if case let .success(value) = result { servers = (try? value["servers"]?.decode([MCPServerConfig].self)) ?? [] }
        }
        hub.call(DaemonMethod.mcpProfilesList) { result in
            if case let .success(value) = result { profiles = (try? value["profiles"]?.decode([MCPProfile].self)) ?? [] }
        }
        hub.call(DaemonMethod.secretsList) { result in
            if case let .success(value) = result { secretNames = value["names"]?.stringArrayValue ?? [] }
        }
        loadEndpoint(rotate: false)
    }

    private func loadEndpoint(rotate: Bool) {
        hub.call(DaemonMethod.mcpEndpoint, rotate ? ["rotate": true] : [:]) { result in
            guard case let .success(value) = result, let token = value["token"]?.stringValue else { return }
            endpoint = (value["url"]?.stringValue, token, value["bridgeCommand"]?.stringArrayValue ?? [])
        }
    }

    private func saveServer(_ server: MCPServerConfig) {
        guard let json = try? JSONValue(encoding: server) else { return }
        hub.call(DaemonMethod.mcpServersUpsert, ["server": json]) { result in
            if case let .failure(error) = result { hub.reportError("Couldn't save the server", error) }
            load()
        }
    }

    private func deleteServer(_ server: MCPServerConfig) {
        hub.call(DaemonMethod.mcpServersDelete, ["id": .string(server.id)]) { _ in load() }
    }

    private func saveProfile(_ profile: MCPProfile) {
        guard let json = try? JSONValue(encoding: profile) else { return }
        hub.call(DaemonMethod.mcpProfilesUpsert, ["profile": json]) { result in
            if case let .failure(error) = result { hub.reportError("Couldn't save the profile", error) }
            load()
        }
    }

    private func deleteProfile(_ profile: MCPProfile) {
        hub.call(DaemonMethod.mcpProfilesDelete, ["id": .string(profile.id)]) { result in
            if case let .failure(error) = result { hub.reportError("Couldn't delete the profile", error) }
            load()
        }
    }

    private func saveSecret() {
        var name = newSecretName.trimmingCharacters(in: .whitespaces)
        if !name.hasPrefix("user.") { name = "user." + name }
        hub.call(DaemonMethod.secretsSet, ["name": .string(name), "value": .string(newSecretValue)]) { result in
            switch result {
            case .success:
                newSecretName = ""
                newSecretValue = ""
                load()
            case let .failure(error):
                hub.reportError("Couldn't save the secret", error)
            }
        }
    }
}

/// Edits one MCP server: a command (stdio) or an address (http), with environment and secrets.
private struct MCPServerEditor: View {
    @State var server: MCPServerConfig
    let secretNames: [String]
    let done: (MCPServerConfig?) -> Void
    @State private var argsText = ""
    @State private var envText = ""
    @State private var secretEnvText = ""
    @State private var headersText = ""
    @State private var secretHeadersText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(server.name.isEmpty ? "New MCP Server" : server.name).font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $server.name, prompt: Text("github"))
                Picker("Type", selection: $server.transport) {
                    Text("Command (stdio)").tag(MCPServerTransport.stdio)
                    Text("Address (HTTP)").tag(MCPServerTransport.http)
                }
                .pickerStyle(.segmented)
                if server.transport == .stdio {
                    TextField("Command", text: Binding(get: { server.command ?? "" }, set: { server.command = $0 }),
                              prompt: Text("npx"))
                    TextField("Arguments", text: $argsText, prompt: Text("-y @modelcontextprotocol/server-github"))
                    TextField("Environment", text: $envText, prompt: Text("LOG_LEVEL=info, REGION=eu"))
                    TextField("From Keychain", text: $secretEnvText, prompt: Text("GITHUB_TOKEN=user.github_token"))
                } else {
                    TextField("Address", text: Binding(get: { server.url ?? "" }, set: { server.url = $0 }),
                              prompt: Text("https://mcp.example.com/mcp"))
                    TextField("Headers", text: $headersText, prompt: Text("X-Team=core"))
                    TextField("From Keychain", text: $secretHeadersText, prompt: Text("Authorization=user.example_token"))
                    Text("Not every agent supports HTTP servers yet; SkyDock leaves them out for those and says so in the chat.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !secretNames.isEmpty {
                    Text("Saved secrets: \(secretNames.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Enabled", isOn: $server.enabled)
            }
            .formStyle(.grouped)
            SheetButtons {
                if let message = built.validationError() { Text(message).font(.caption).foregroundStyle(.secondary) }
            } content: {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { done(built) }.keyboardShortcut(.defaultAction).disabled(built.validationError() != nil)
            }
        }
        .frame(width: 540)
        .onAppear {
            argsText = HubText.joinArguments(server.args)
            envText = HubText.pairsText(server.env)
            secretEnvText = HubText.pairsText(server.secretEnv)
            headersText = HubText.pairsText(server.headers)
            secretHeadersText = HubText.pairsText(server.secretHeaders)
        }
    }

    private var built: MCPServerConfig {
        var result = server
        result.name = server.name.trimmingCharacters(in: .whitespaces)
        result.args = HubText.splitArguments(argsText)
        result.env = HubText.pairs(envText)
        result.secretEnv = HubText.pairs(secretEnvText)
        result.headers = HubText.pairs(headersText)
        result.secretHeaders = HubText.pairs(secretHeadersText)
        if result.transport == .stdio { result.url = nil } else { result.command = nil; result.args = [] }
        return result
    }
}

private struct MCPProfileEditor: View {
    @State var profile: MCPProfile
    let servers: [MCPServerConfig]
    let done: (MCPProfile?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(profile.name.isEmpty ? "New Profile" : profile.name).font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $profile.name, prompt: Text("DB Read-Only"))
                Toggle("SkyDock's own tools", isOn: $profile.includeSkyDockTools)
                Section("Servers") {
                    if servers.isEmpty { Text("Add servers first.").foregroundStyle(.secondary) }
                    ForEach(servers) { server in
                        Toggle(server.name, isOn: Binding(get: { profile.serverIDs.contains(server.id) }, set: { on in
                            profile.serverIDs.removeAll { $0 == server.id }
                            if on { profile.serverIDs.append(server.id) }
                        }))
                    }
                }
                Toggle("Default for new chats", isOn: $profile.isDefault)
            }
            .formStyle(.grouped)
            SheetButtons {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { done(profile) }.keyboardShortcut(.defaultAction)
                    .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .frame(width: 460, height: 460)
    }
}

// MARK: - Remote agents (A2A)

private struct RemoteAgentsGroups: View {
    @ObservedObject var hub: AgentHub
    @State private var agents: [A2AAgentRecord] = []
    @State private var server: (enabled: Bool, host: String, port: Int, url: String?, token: String?, card: String?)?
    @State private var adding = false
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var provider = AgentProvider.claude
    @State private var busy = false
    @State private var deletingAgent: A2AAgentRecord?

    var body: some View {
        Group {
            SettingsGroup(title: "Remote agents",
                          footer: "Agents on other machines that speak the Agent2Agent protocol (A2A). Chat with them like any other agent, or have an automation send them work.") {
                ForEach(agents) { agent in
                    HStack {
                        AgentIcon(kind: agent.provider.agentKind, size: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(agent.name)
                            Text([agent.endpointURL ?? agent.cardURL, agent.protocolVersion.map { "A2A \($0)" },
                                  agent.skills.isEmpty ? nil : "\(agent.skills.count) skills"].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Refresh") { refresh(agent) }
                        Button(role: .destructive) { deletingAgent = agent } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Remove")
                            .accessibilityLabel("Remove \(agent.name)")
                    }
                }
                if adding {
                    TextField("Name", text: $name, prompt: Text("Build server"))
                    TextField("Address", text: $address, prompt: Text("https://agents.example.com"))
                    SecureField("Token (optional)", text: $token)
                    Picker("Shown as", selection: $provider) {
                        ForEach(AgentProvider.allCases) { Text($0.displayName).tag($0) }
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { adding = false }
                        Button("Add", action: add).disabled(name.isEmpty || address.isEmpty || busy)
                    }
                } else {
                    HStack {
                        Spacer()
                        Button("Add Remote Agent…") { adding = true }
                    }
                }
            }
            SettingsGroup(title: "Share automations over A2A",
                          footer: "Lets other A2A agents run the automations you offer (each automation has a switch for it). Requests need the token. On this Mac only, unless you share it with your network.") {
                if let server {
                    Toggle("Accept A2A requests", isOn: Binding(get: { server.enabled }, set: { setServer(enabled: $0, host: nil) }))
                    if server.enabled {
                        Toggle("Reachable from other devices on your network",
                               isOn: Binding(get: { server.host != "127.0.0.1" }, set: { setServer(enabled: true, host: $0 ? "0.0.0.0" : "127.0.0.1") }))
                        if let url = server.url { CopyRow(title: "Address", value: url) }
                        if let card = server.card { CopyRow(title: "Agent Card", value: card) }
                        if let token = server.token { CopyRow(title: "Token", value: token, secret: true) }
                    }
                } else {
                    Text("Available while the agent service runs.").foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: hub.configVersion) { _ in load() }
        .confirmationDialog(deletingAgent.map { "Remove “\($0.name)”?" } ?? "",
                            isPresented: Binding(get: { deletingAgent != nil }, set: { if !$0 { deletingAgent = nil } })) {
            Button("Remove", role: .destructive) {
                if let agent = deletingAgent { delete(agent) }
                deletingAgent = nil
            }
        } message: {
            Text("Chats with it stay in your list but can't send new messages. Automations that send it work stop until you pick another agent.")
        }
    }

    private func load() {
        guard hub.isConnected else { return }
        hub.call(DaemonMethod.a2aAgentsList) { result in
            if case let .success(value) = result { agents = (try? value["agents"]?.decode([A2AAgentRecord].self)) ?? [] }
        }
        hub.call(DaemonMethod.a2aServerSettings) { result in
            if case let .success(value) = result { apply(value) }
        }
    }

    private func apply(_ value: JSONValue) {
        server = (value["enabled"]?.boolValue ?? false, value["host"]?.stringValue ?? "127.0.0.1", value["port"]?.intValue ?? 0,
                  value["url"]?.stringValue, value["token"]?.stringValue, value["cardURL"]?.stringValue)
    }

    private func setServer(enabled: Bool, host: String?) {
        var params: [(String, JSONValue?)] = [("enabled", .bool(enabled))]
        if let host { params.append(("host", .string(host))) }
        hub.call(DaemonMethod.a2aServerSetSettings, .object(dropNils: params)) { result in
            switch result {
            case let .success(value): apply(value)
            case let .failure(error): hub.reportError("Couldn't change A2A sharing", error)
            }
        }
    }

    private func add() {
        busy = true
        let record = A2AAgentRecord(name: name.trimmingCharacters(in: .whitespaces), cardURL: address.trimmingCharacters(in: .whitespaces),
                                    provider: provider)
        guard let json = try? JSONValue(encoding: record) else { return }
        hub.call(DaemonMethod.a2aAgentsUpsert, .object(dropNils: [("agent", json), ("authToken", token.isEmpty ? nil : .string(token))]),
                 timeout: 60) { result in
            busy = false
            switch result {
            case let .success(value):
                adding = false
                name = ""
                address = ""
                token = ""
                if let warning = value["warning"]?.stringValue {
                    hub.reportError("Added, but SkyDock couldn't reach it yet", JSONRPCError(code: 0, message: warning))
                }
                load()
            case let .failure(error):
                hub.reportError("Couldn't add the agent", error)
            }
        }
    }

    private func refresh(_ agent: A2AAgentRecord) {
        hub.call(DaemonMethod.a2aAgentsRefresh, ["id": .string(agent.id)], timeout: 60) { result in
            if case let .failure(error) = result { hub.reportError("Couldn't reach \(agent.name)", error) }
            load()
        }
    }

    private func delete(_ agent: A2AAgentRecord) {
        hub.call(DaemonMethod.a2aAgentsDelete, ["id": .string(agent.id)]) { _ in load() }
    }
}
