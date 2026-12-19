import AppKit
import SwiftUI
import SkyDockKit

// Settings → AI → Models: the person's own model providers and keys (the LLM gateway), with
// fallback between providers and limits on each. SkyDock's chats use them directly; other apps
// can too, through an OpenAI-compatible address on this Mac that's off until turned on.

/// A provider as the agent service reports it, with its key state and usage.
struct GatewayProviderInfo: Decodable, Identifiable, Equatable {
    var id: String
    var name: String
    var preset: String
    var enabled: Bool
    var isLocal: Bool
    var needsKey: Bool
    var keySet: Bool
    var models: [String]
    var usage: GatewayProviderUsage?
    var blocked: String?
    var keysURL: String?
    var note: String?
}

/// `gateway.status`.
struct GatewayStatusInfo: Equatable {
    var enabled: Bool
    var running: Bool
    var port: Int
    var url: String?
    var error: String?
    var config: GatewayConfig
    var providers: [GatewayProviderInfo]

    init?(_ json: JSONValue) {
        guard let config = try? json["config"]?.decode(GatewayConfig.self) else { return nil }
        self.config = config
        enabled = json["enabled"]?.boolValue ?? false
        running = json["running"]?.boolValue ?? false
        port = json["port"]?.intValue ?? GatewayConfig.defaultPort
        url = json["url"]?.stringValue
        error = json["error"]?.stringValue
        providers = (try? json["providers"]?.decode([GatewayProviderInfo].self)) ?? []
    }
}

/// A small tile for a provider: its own color only here, never in text or controls.
struct GatewayProviderMark: View {
    let preset: String
    let isLocal: Bool
    var size: CGFloat = 22

    static func tint(_ preset: String) -> Color {
        switch preset {
        case "openai": return Color(hex: 0x10A37F)
        case "anthropic": return Color(hex: 0xD97757)
        case "google": return Color(hex: 0x4285F4)
        case "groq": return Color(hex: 0xF55036)
        case "openrouter": return Color(hex: 0x6467F2)
        case "mistral": return Color(hex: 0xFA520F)
        case "cerebras": return Color(hex: 0xF15A29)
        case "deepseek": return Color(hex: 0x4D6BFE)
        case "ollama", "lmstudio": return Color(nsColor: .systemGray)
        default: return .brandSky
        }
    }

    var body: some View {
        Image(systemName: isLocal ? "desktopcomputer" : "cloud.fill")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(Self.tint(preset).gradient))
            .accessibilityHidden(true)
    }
}

struct GatewaySettings: View {
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @State private var status: GatewayStatusInfo?
    @State private var token: String?
    @State private var recent: [GatewayRequestRecord] = []
    @State private var portText = ""
    @State private var refreshing: Set<String> = []
    @State private var editingProvider: GatewayProvider?
    @State private var keyProvider: GatewayProviderInfo?
    @State private var editingRoute: GatewayRoute?
    @State private var removingProvider: GatewayProviderInfo?
    @State private var choosingModel: GatewayProviderInfo?
    @State private var confirmNewToken = false

    var body: some View {
        SettingsPage {
            if !settings.prefs.agentHubEnabled {
                SettingsGroup(title: "Models") {
                    SettingRow(title: "Models run in SkyDock's agent service",
                               subtitle: "Turn on “Run agents from SkyDock” in Agents to use them.") {
                        Button("Agents") { services.openSettings(.agentHub) }
                    }
                }
            } else if let status {
                providersGroup(status)
                routesGroup(status)
                GatewayUsageGroup(hub: hub, providers: status.providers)
                endpointGroup(status)
                activityGroup(status)
            } else {
                SettingsGroup(title: "Models") {
                    Text(hub.isConnected ? "Loading…" : "Available while the agent service runs.").foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: hub.configVersion) { _ in load() }
        .onChange(of: hub.isConnected) { _ in load() }
        .onChange(of: hub.gatewayActivity) { _ in loadActivity() }
        .sheet(item: $editingProvider) { provider in
            GatewayProviderEditor(provider: provider, isNew: status?.config.provider(provider.id) == nil) { saved in
                editingProvider = nil
                if let saved { saveProvider(saved) }
            }
            .capsuleButtons()
        }
        .sheet(item: $choosingModel) { provider in
            DefaultModelPicker(provider: provider) { model in
                choosingModel = nil
                if let model { setDefaultModel(provider.id, model) }
            }
            .capsuleButtons()
        }
        .sheet(item: $keyProvider) { provider in
            GatewayKeySheet(provider: provider) { value in
                keyProvider = nil
                if let value { setKey(provider, value) }
            }
            .capsuleButtons()
        }
        .sheet(item: $editingRoute) { route in
            GatewayRouteEditor(route: route, providers: status?.config.providers.filter(\.enabled) ?? [],
                               isNew: status?.config.route(route.name) == nil) { saved in
                editingRoute = nil
                if let saved { saveRoute(saved, replacing: route.name) }
            }
            .capsuleButtons()
        }
        .confirmationDialog("Make a new key for other apps?", isPresented: $confirmNewToken) {
            Button("New Key", role: .destructive) { loadToken(rotate: true) }
        } message: {
            Text("Apps that use these models with the current key stop working until you give them the new one.")
        }
        .confirmationDialog(removingProvider.map { "Remove “\($0.name)”?" } ?? "",
                            isPresented: Binding(get: { removingProvider != nil }, set: { if !$0 { removingProvider = nil } })) {
            Button("Remove", role: .destructive) {
                if let provider = removingProvider { removeProvider(provider.id) }
                removingProvider = nil
            }
        } message: {
            Text("Routes stop using it. Its API key stays in your Keychain.")
        }
    }

    // MARK: Sections

    @ViewBuilder
    private func endpointGroup(_ status: GatewayStatusInfo) -> some View {
        SettingsGroup(title: "Let other apps use these models",
                      footer: "One OpenAI-compatible address for apps and tools on this Mac, in front of your own provider keys, with the routes above. Only this Mac can reach it, and only with the key. SkyDock's own chats don't need it. SkyDock keeps when each request ran, its model, tokens and cost, never what was said.") {
            ToggleRow(title: "Share with apps on this Mac", subtitle: "Apps that speak the OpenAI API, and agents set to sign in with SkyDock's models.",
                      isOn: Binding(get: { status.enabled }, set: { on in
                          var config = status.config
                          config.enabled = on
                          save(config)
                      }))
            if status.enabled {
                HStack(spacing: 8) {
                    Circle().fill(status.running ? Color.success : Color.failure).frame(width: 8, height: 8)
                    Text(status.running ? "Running" : (status.error ?? "Not running"))
                        .foregroundStyle(status.running ? .primary : .secondary)
                    Spacer()
                }
                if let url = status.url { CopyRow(title: "Base URL", value: url) }
                if let token { CopyRow(title: "API key", value: token, secret: true) }
                SettingRow(title: "Port", subtitle: "Apps keep working only while it stays the same.") {
                    HStack(spacing: 6) {
                        TextField("Port", text: $portText)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                            .onSubmit { savePort(status) }
                        if Int(portText) != status.port {
                            Button("Apply") { savePort(status) }
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("New Key…") { confirmNewToken = true }
                        .help("Apps using the old key stop working until you give them the new one")
                }
            }
        }
    }

    @ViewBuilder
    private func providersGroup(_ status: GatewayStatusInfo) -> some View {
        SettingsGroup(title: "Providers",
                      footer: "Chat with these models in SkyDock: Quick Ask, and New Chat in the Agents window. One key per provider, in your Keychain; Anthropic, OpenAI and Gemini share the key your agents use. When a provider is busy, at one of your limits, out of credits or down, requests move to the next one in their route before any text arrives.") {
            if status.providers.isEmpty {
                Text("Add the providers you have accounts with, or a local server such as Ollama.")
                    .foregroundStyle(.secondary)
            }
            ForEach(status.providers) { provider in
                providerRow(provider, config: status.config)
            }
            HStack {
                Spacer()
                Menu("Add Provider") {
                    ForEach(GatewayPresets.all.filter { preset in !status.providers.contains { $0.id == preset.id } }, id: \.id) { preset in
                        Button(preset.name) { addPreset(preset) }
                    }
                    Divider()
                    Button("Other (OpenAI-compatible)…") {
                        editingProvider = GatewayProvider(id: uniqueID("custom", in: status.config), name: "", baseURL: "https://")
                    }
                }
                .fixedSize()
            }
        }
    }

    private func providerRow(_ provider: GatewayProviderInfo, config: GatewayConfig) -> some View {
        HStack(spacing: 10) {
            GatewayProviderMark(preset: provider.preset, isLocal: provider.isLocal)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name)
                Label {
                    Text(providerLine(provider, limits: config.provider(provider.id)?.limits)).foregroundStyle(.secondary)
                } icon: {
                    Circle().fill(providerColor(provider)).frame(width: 6, height: 6)
                }
                .labelStyle(CompactLabelStyle())
                .font(.caption)
                .lineLimit(1)
            }
            Spacer()
            if refreshing.contains(provider.id) { ProgressView().controlSize(.small) }
            if provider.needsKey && !provider.keySet {
                Button("Add Key…") { keyProvider = provider }
            }
            Toggle(provider.name, isOn: Binding(get: { provider.enabled }, set: { on in
                guard var updated = config.provider(provider.id) else { return }
                updated.enabled = on
                saveProvider(updated)
            }))
            .toggleStyle(.switch).labelsHidden()
            Menu {
                Button("Choose Default Model…") { choosingModel = provider }
                    .disabled(provider.models.count < 2)
                Button("Edit…") { editingProvider = config.provider(provider.id) }
                Button(provider.keySet ? "Change API Key…" : "Add API Key…") { keyProvider = provider }
                Button("Refresh Models") { refreshModels(provider.id) }
                    .disabled(provider.needsKey && !provider.keySet)
                if let keys = provider.keysURL, let url = URL(string: keys) {
                    Button("Get an API Key") { NSWorkspace.shared.open(url) }
                }
                Divider()
                Button("Remove…", role: .destructive) { removingProvider = provider }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More for \(provider.name)")
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func routesGroup(_ status: GatewayStatusInfo) -> some View {
        SettingsGroup(title: "Routes",
                      footer: "Ask for skydock/<name> and SkyDock tries its models in order. skydock/auto (every provider's default model) and skydock/local (only this Mac) work without a route. Apps can also ask for provider/model directly.") {
            ForEach(status.config.routes, id: \.name) { route in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("skydock/\(route.name)").font(.system(.body, design: .monospaced))
                        Text(route.targets.map { "\($0.provider)/\($0.model)" }.joined(separator: "  →  "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    CopyButton(text: { "skydock/\(route.name)" }, label: "Copy model name")
                    Button("Edit…") { editingRoute = route }
                    Button(role: .destructive) { deleteRoute(route.name) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Delete")
                        .accessibilityLabel("Delete skydock/\(route.name)")
                }
            }
            HStack {
                Spacer()
                Button("Add Route…") {
                    let taken = Set(status.config.routes.map(\.name))
                    let name = ["fast", "smart", "cheap", "local"].first { !taken.contains($0) } ?? uniqueRouteName(taken)
                    editingRoute = GatewayRoute(name: name, targets: [])
                }
                .disabled(!status.config.providers.contains { $0.enabled && !$0.models.isEmpty })
            }
        }
    }

    @ViewBuilder
    private func activityGroup(_ status: GatewayStatusInfo) -> some View {
        SettingsGroup(title: "Recent requests", footer: recent.isEmpty ? nil : "~ marks counts SkyDock estimated because the provider didn't report them.") {
            if recent.isEmpty {
                Text(status.running ? "No requests yet. Chat with a model in SkyDock, or point an app at the base URL with the API key above."
                                    : "No requests yet. Chat with a model in SkyDock to see them here.")
                    .foregroundStyle(.secondary)
                if status.running, let url = status.url {
                    CopyRow(title: "Try it", value: "curl \(url)/chat/completions -H \"Authorization: Bearer $SKYDOCK_KEY\" "
                            + "-H \"Content-Type: application/json\" -d '{\"model\":\"skydock/auto\",\"messages\":[{\"role\":\"user\",\"content\":\"Hello\"}]}'")
                }
            }
            ForEach(recent.prefix(8), id: \.id) { record in
                HStack(spacing: 8) {
                    Circle().fill((200..<300).contains(record.status) ? Color.success : Color.failure).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(record.provider.map { "\($0)/\(record.model ?? "")" } ?? record.requestedModel).lineLimit(1)
                        Text(activityLine(record)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(record.startedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Text

    private func providerLine(_ provider: GatewayProviderInfo, limits: GatewayLimits?) -> String {
        if provider.needsKey && !provider.keySet { return "No API key" }
        if !provider.enabled { return "Off" }
        if let blocked = provider.blocked { return "Paused: " + Self.blockedText(blocked) }
        var parts: [String] = [provider.models.first ?? "No models yet"]
        if provider.models.count > 1 { parts.append("\(provider.models.count) models") }
        if let usage = provider.usage {
            if let rpd = limits?.requestsPerDay {
                parts.append("\(usage.requestsLastDay)/\(rpd) today")
            } else if usage.requestsLastDay > 0 {
                parts.append("\(usage.requestsLastDay) request\(usage.requestsLastDay == 1 ? "" : "s") today")
            }
            if usage.costThisMonth > 0 {
                parts.append(String(format: "$%.2f this month", usage.costThisMonth)
                             + (limits?.monthlyBudget.map { String(format: " of $%.0f", $0) } ?? ""))
            }
        }
        return parts.joined(separator: " · ")
    }

    static func blockedText(_ code: String) -> String {
        switch code {
        case "cooldown": return "the provider asked to wait"
        case "rpm": return "requests-per-minute limit"
        case "rpd": return "requests-per-day limit"
        case "tpm": return "tokens-per-minute limit"
        case "tpd": return "tokens-per-day limit"
        case "daily_budget": return "daily budget reached"
        case "monthly_budget": return "monthly budget reached"
        default: return code
        }
    }

    private func providerColor(_ provider: GatewayProviderInfo) -> Color {
        if !provider.enabled { return .secondary }
        if provider.needsKey && !provider.keySet { return .warning }
        if provider.blocked != nil { return .warning }
        return provider.models.isEmpty ? .warning : .success
    }

    private func activityLine(_ record: GatewayRequestRecord) -> String {
        var parts: [String] = []
        if record.provider != nil, record.requestedModel != "\(record.provider ?? "")/\(record.model ?? "")" {
            parts.append("for \(record.requestedModel)")
        }
        if (200..<300).contains(record.status) {
            parts.append("\(record.inputTokens + record.outputTokens)\(record.estimated ? "~" : "") tokens")
            parts.append(record.durationMs >= 1000 ? String(format: "%.1f s", Double(record.durationMs) / 1000) : "\(record.durationMs) ms")
            if let cost = record.cost, cost > 0 { parts.append(String(format: "$%.4f", cost)) }
        } else {
            parts.append("\(record.status)" + (record.error.map { " · \($0)" } ?? ""))
        }
        let fallbacks = record.attempts.filter { $0.outcome != "ok" }
        if !fallbacks.isEmpty { parts.append("skipped " + fallbacks.map(\.provider).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Calls

    private func load() {
        guard settings.prefs.agentHubEnabled, hub.isConnected else { return }
        hub.call(DaemonMethod.gatewayStatus) { result in
            if case let .success(value) = result { apply(value) }
        }
        loadToken(rotate: false)
        loadActivity()
    }

    private func apply(_ value: JSONValue) {
        guard let info = GatewayStatusInfo(value) else { return }
        status = info
        portText = String(info.port)
    }

    private func loadToken(rotate: Bool) {
        hub.call(DaemonMethod.gatewayToken, rotate ? ["rotate": true] : [:]) { result in
            if case let .success(value) = result { token = value["token"]?.stringValue }
        }
    }

    private func loadActivity() {
        guard hub.isConnected else { return }
        hub.call(DaemonMethod.gatewayRequests, ["limit": 20]) { result in
            if case let .success(value) = result {
                recent = (try? value["requests"]?.decode([GatewayRequestRecord].self)) ?? []
            }
        }
        // Usage and pauses change with each request.
        hub.call(DaemonMethod.gatewayStatus) { result in
            if case let .success(value) = result, let info = GatewayStatusInfo(value) { status = info }
        }
    }

    private func save(_ config: GatewayConfig, then: (() -> Void)? = nil) {
        guard let json = try? JSONValue(encoding: config) else { return }
        hub.call(DaemonMethod.gatewaySetConfig, ["config": json]) { result in
            switch result {
            case let .success(value):
                apply(value)
                then?()
            case let .failure(error):
                hub.reportError("Couldn't save the model settings", error)
                load()
            }
        }
    }

    private func savePort(_ status: GatewayStatusInfo) {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)), port != status.port else {
            portText = String(status.port)
            return
        }
        var config = status.config
        config.port = port
        save(config)
    }

    private func uniqueID(_ base: String, in config: GatewayConfig) -> String {
        if config.provider(base) == nil { return base }
        var n = 2
        while config.provider("\(base)-\(n)") != nil { n += 1 }
        return "\(base)-\(n)"
    }

    private func uniqueRouteName(_ taken: Set<String>) -> String {
        var n = 1
        while taken.contains("route-\(n)") { n += 1 }
        return "route-\(n)"
    }

    private func addPreset(_ preset: GatewayPreset) {
        guard let status else { return }
        var config = status.config
        config.providers.append(GatewayProvider(preset: preset))
        save(config) {
            // Local servers need no key, and agents' keys are shared: list models now when it can work.
            if let info = self.status?.providers.first(where: { $0.id == preset.id }) {
                if !info.needsKey || info.keySet {
                    refreshModels(preset.id)
                } else {
                    keyProvider = info
                }
            }
        }
    }

    private func saveProvider(_ provider: GatewayProvider) {
        guard let status else { return }
        var config = status.config
        if let index = config.providers.firstIndex(where: { $0.id == provider.id }) {
            config.providers[index] = provider
        } else {
            config.providers.append(provider)
        }
        save(config)
    }

    private func removeProvider(_ id: String) {
        guard let status else { return }
        var config = status.config
        config.providers.removeAll { $0.id == id }
        config.routes = config.routes.compactMap { route in
            var route = route
            route.targets.removeAll { $0.provider == id }
            return route.targets.isEmpty ? nil : route
        }
        save(config)
    }

    private func setKey(_ provider: GatewayProviderInfo, _ value: String) {
        hub.call(DaemonMethod.gatewaySetKey, .object(dropNils: [("provider", .string(provider.id)),
                                                               ("value", value.isEmpty ? nil : .string(value))])) { result in
            switch result {
            case .success:
                if !value.isEmpty { refreshModels(provider.id) } else { load() }
            case let .failure(error):
                hub.reportError("Couldn't save \(provider.name)'s key", error)
            }
        }
    }

    private func refreshModels(_ id: String) {
        refreshing.insert(id)
        hub.call(DaemonMethod.gatewayRefreshModels, ["provider": .string(id)], timeout: 60) { result in
            refreshing.remove(id)
            if case let .failure(error) = result {
                hub.reportError("Couldn't list the models", error)
            }
            load()
        }
    }

    /// Makes `model` the provider's default: the first of its models.
    private func setDefaultModel(_ id: String, _ model: String) {
        guard var provider = status?.config.provider(id) else { return }
        provider.models = [model] + provider.models.filter { $0 != model }
        saveProvider(provider)
    }

    private func saveRoute(_ route: GatewayRoute, replacing name: String) {
        guard let status else { return }
        var config = status.config
        config.routes.removeAll { $0.name == name || $0.name == route.name }
        config.routes.append(route)
        save(config)
    }

    private func deleteRoute(_ name: String) {
        guard let status else { return }
        var config = status.config
        config.routes.removeAll { $0.name == name }
        save(config)
    }
}

// MARK: - Sheets

/// A provider's address, models, limits and prices.
private struct GatewayProviderEditor: View {
    @State var provider: GatewayProvider
    let isNew: Bool
    let done: (GatewayProvider?) -> Void
    @State private var modelsText = ""
    @State private var rpm = ""
    @State private var rpd = ""
    @State private var tpm = ""
    @State private var tpd = ""
    @State private var daily = ""
    @State private var monthly = ""
    @State private var inputPrice = ""
    @State private var outputPrice = ""

    private var isPreset: Bool { provider.presetInfo != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                GatewayProviderMark(preset: provider.preset, isLocal: provider.isLocal, size: 26)
                Text(isNew && provider.name.isEmpty ? "New Provider" : provider.name).font(.title2.weight(.semibold))
            }
            .padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Name", text: $provider.name, prompt: Text("My server"))
                    if isNew && !isPreset {
                        TextField("ID", text: $provider.id, prompt: Text("my-server"))
                            .help("Apps name its models as <id>/<model>")
                    }
                    TextField("Address", text: $provider.baseURL, prompt: Text("https://api.example.com/v1"))
                    if !isPreset {
                        Picker("Speaks", selection: $provider.format) {
                            Text("OpenAI API").tag(GatewayWireFormat.openAI)
                            Text("Anthropic API").tag(GatewayWireFormat.anthropic)
                        }
                    }
                    if let note = provider.presetInfo?.note {
                        StatusNote(text: note, kind: .info).font(.caption)
                    }
                }
                Section {
                    TextField("Models", text: $modelsText, prompt: Text("model-a, model-b"), axis: .vertical)
                        .lineLimit(1...4)
                    Text("The first is the default; Choose Default Model… in the provider's menu picks one from a list. Refresh Models fills this in from the provider.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("Models")
                }
                Section {
                    HStack {
                        TextField("Requests a minute", text: $rpm, prompt: Text("none"))
                        TextField("a day", text: $rpd, prompt: Text("none"))
                    }
                    HStack {
                        TextField("Tokens a minute", text: $tpm, prompt: Text("none"))
                        TextField("a day", text: $tpd, prompt: Text("none"))
                    }
                    HStack {
                        TextField("Budget a day (USD)", text: $daily, prompt: Text("none"))
                        TextField("a month", text: $monthly, prompt: Text("none"))
                    }
                } header: {
                    Text("Limits")
                } footer: {
                    Text("Set them a little under your plan's own limits. At a limit, requests go to the next provider in their route. Budgets count only models with a price.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let model = models.first {
                    Section {
                        HStack {
                            TextField("Input", text: $inputPrice, prompt: Text("0.00"))
                            TextField("Output", text: $outputPrice, prompt: Text("0.00"))
                        }
                    } header: {
                        Text("Price of \(model), USD per million tokens")
                    }
                }
            }
            .formStyle(.grouped)
            SheetButtons {
                if let message = validationError { Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            } content: {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { done(built) }.keyboardShortcut(.defaultAction).disabled(validationError != nil)
            }
        }
        .frame(width: 560, height: 620)
        .onAppear {
            modelsText = provider.models.joined(separator: ", ")
            let limits = provider.limits
            rpm = limits.requestsPerMinute.map { String($0) } ?? ""
            rpd = limits.requestsPerDay.map { String($0) } ?? ""
            tpm = limits.tokensPerMinute.map { String($0) } ?? ""
            tpd = limits.tokensPerDay.map { String($0) } ?? ""
            daily = limits.dailyBudget.map { String($0) } ?? ""
            monthly = limits.monthlyBudget.map { String($0) } ?? ""
            if let model = provider.models.first, let price = provider.prices[model] {
                inputPrice = String(price.input)
                outputPrice = String(price.output)
            }
        }
    }

    private var models: [String] {
        var seen = Set<String>()
        return modelsText.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func whole(_ text: String) -> Int?? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .some(nil) }
        guard let value = Int(trimmed), value > 0 else { return nil }
        return .some(value)
    }

    private static func amount(_ text: String) -> Double?? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")
        if trimmed.isEmpty { return .some(nil) }
        guard let value = Double(trimmed), value >= 0 else { return nil }
        return .some(value)
    }

    private var validationError: String? {
        if provider.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name." }
        if provider.id.range(of: "^[a-z0-9][a-z0-9-]{0,31}$", options: .regularExpression) == nil {
            return "The ID uses lower-case letters, digits and dashes."
        }
        guard let url = URL(string: provider.baseURL.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else { return "Enter the provider's address." }
        let local = ["127.0.0.1", "localhost", "::1"].contains(host)
        if scheme != "https" && !(scheme == "http" && local) { return "Use https (plain http only for this Mac)." }
        for text in [rpm, rpd, tpm, tpd] where Self.whole(text) == nil { return "Limits are whole numbers above 0, or empty." }
        for text in [daily, monthly, inputPrice, outputPrice] where Self.amount(text) == nil { return "Amounts are numbers, or empty." }
        return nil
    }

    private var built: GatewayProvider {
        var result = provider
        result.name = provider.name.trimmingCharacters(in: .whitespaces)
        result.baseURL = provider.baseURL.trimmingCharacters(in: .whitespaces)
        result.models = models
        var limits = GatewayLimits()
        limits.requestsPerMinute = Self.whole(rpm) ?? nil
        limits.requestsPerDay = Self.whole(rpd) ?? nil
        limits.tokensPerMinute = Self.whole(tpm) ?? nil
        limits.tokensPerDay = Self.whole(tpd) ?? nil
        limits.dailyBudget = (Self.amount(daily) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        limits.monthlyBudget = (Self.amount(monthly) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        result.limits = limits
        if let model = models.first {
            let input = Self.amount(inputPrice) ?? nil
            let output = Self.amount(outputPrice) ?? nil
            if input == nil && output == nil {
                result.prices[model] = nil
            } else {
                result.prices[model] = GatewayModelPrice(input: input ?? 0, output: output ?? 0)
            }
        }
        return result
    }
}

/// Saves (or removes) a provider's API key. The key is never shown again.
private struct GatewayKeySheet: View {
    let provider: GatewayProviderInfo
    let done: (String?) -> Void
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                GatewayProviderMark(preset: provider.preset, isLocal: provider.isLocal, size: 26)
                Text("\(provider.name) API Key").font(.title2.weight(.semibold))
            }
            SecureField("API key", text: $key, prompt: Text("Paste your key"))
                .textFieldStyle(.roundedBorder)
            Text("Saved in your Keychain. SkyDock sends it only to \(provider.name)\(provider.preset == "anthropic" || provider.preset == "openai" || provider.preset == "google" ? ", and your \(provider.name) agents use it too" : "").")
                .font(.caption).foregroundStyle(.secondary)
            if let note = provider.note { StatusNote(text: note, kind: .info).font(.caption) }
            SheetButtons {
                if let keys = provider.keysURL, let url = URL(string: keys) {
                    Button("Get a Key") { NSWorkspace.shared.open(url) }
                }
                if provider.keySet {
                    Button("Remove Key", role: .destructive) { done("") }
                }
            } content: {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { done(key.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, -DS.Space.xl)
            .padding(.bottom, -DS.Space.l)
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// A route: a name and the models it tries, in order.
private struct GatewayRouteEditor: View {
    @State var route: GatewayRoute
    let providers: [GatewayProvider]
    let isNew: Bool
    let done: (GatewayRoute?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New Route" : "skydock/\(route.name)").font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Name", text: $route.name, prompt: Text("fast"))
                    Text("Apps ask for skydock/\(route.name.isEmpty ? "<name>" : route.name.lowercased()).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(route.targets.indices, id: \.self) { index in
                        targetRow(index)
                    }
                    Button("Add Model") {
                        if let first = providers.first(where: { !$0.models.isEmpty }) {
                            route.targets.append(GatewayTarget(provider: first.id, model: first.models[0]))
                        }
                    }
                } header: {
                    Text("Tried in this order")
                } footer: {
                    Text("The next one answers when one is busy, at a limit, down, or missing its key.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            SheetButtons {
                if let message = validationError { Text(message).font(.caption).foregroundStyle(.secondary) }
            } content: {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { done(built) }.keyboardShortcut(.defaultAction).disabled(validationError != nil)
            }
        }
        .frame(width: 560, height: 480)
        .onAppear {
            if route.targets.isEmpty, let first = providers.first(where: { !$0.models.isEmpty }) {
                route.targets = [GatewayTarget(provider: first.id, model: first.models[0])]
            }
        }
    }

    private func targetRow(_ index: Int) -> some View {
        let target = route.targets[index]
        let provider = providers.first { $0.id == target.provider }
        var models = provider?.models ?? []
        if !models.contains(target.model) { models.insert(target.model, at: 0) }
        return HStack(spacing: 8) {
            Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
            Picker("Provider", selection: Binding(get: { target.provider }, set: { id in
                let models = providers.first { $0.id == id }?.models ?? []
                guard route.targets.indices.contains(index) else { return }
                route.targets[index] = GatewayTarget(provider: id, model: models.first ?? "")
            })) {
                ForEach(providers, id: \.id) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .frame(width: 150)
            Picker("Model", selection: Binding(get: { target.model }, set: { model in
                if route.targets.indices.contains(index) { route.targets[index].model = model }
            })) {
                ForEach(models, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            Spacer(minLength: 0)
            Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless).disabled(index == 0).help("Try earlier")
                .accessibilityLabel("Try \(target.model) earlier")
            Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless).disabled(index == route.targets.count - 1).help("Try later")
                .accessibilityLabel("Try \(target.model) later")
            Button(role: .destructive) { route.targets.remove(at: index) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless).help("Remove")
                .accessibilityLabel("Remove \(target.model)")
        }
    }

    private func move(_ index: Int, by offset: Int) {
        let other = index + offset
        guard route.targets.indices.contains(other) else { return }
        route.targets.swapAt(index, other)
    }

    private var validationError: String? {
        let name = route.name.trimmingCharacters(in: .whitespaces).lowercased()
        if name.range(of: "^[a-z0-9][a-z0-9._-]{0,47}$", options: .regularExpression) == nil {
            return "Names use lower-case letters, digits, dots and dashes."
        }
        if route.targets.isEmpty { return "Add at least one model." }
        if route.targets.contains(where: { $0.model.isEmpty }) { return "Pick a model for each provider." }
        return nil
    }

    private var built: GatewayRoute {
        GatewayRoute(name: route.name.trimmingCharacters(in: .whitespaces).lowercased(), targets: route.targets)
    }
}

/// Picks a provider's default model from its list, which can run to hundreds (OpenRouter).
private struct DefaultModelPicker: View {
    let provider: GatewayProviderInfo
    let done: (String?) -> Void
    @State private var query = ""
    @State private var selection: String?

    private var matches: [String] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return provider.models }
        return provider.models.filter { model in
            let name = model.lowercased()
            return words.allSatisfy { name.contains($0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                GatewayProviderMark(preset: provider.preset, isLocal: provider.isLocal, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Default Model").font(.title2.weight(.semibold))
                    Text("\(provider.name) · \(provider.models.count) models").font(.caption).foregroundStyle(.secondary)
                }
            }
            TextField("Search models", text: $query, prompt: Text(provider.preset == "openrouter" ? "Search, e.g. free or claude" : "Search"))
                .textFieldStyle(.roundedBorder)
            List(matches, id: \.self, selection: $selection) { model in
                HStack {
                    Text(model).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if model == provider.models.first {
                        Text("Default").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .tag(model)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 260)
            .overlay {
                if matches.isEmpty { Text("No models match.").foregroundStyle(.secondary) }
            }
            if provider.preset == "openrouter" {
                Text("Models ending in “:free” need no credits. openrouter/auto picks a model for each request.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { done(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Make Default") { done(selection) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || selection == provider.models.first)
            }
        }
        .padding(20)
        .frame(width: 460, height: 480)
        .onAppear { selection = provider.models.first }
    }
}
