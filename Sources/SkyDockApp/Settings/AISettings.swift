import SwiftUI

/// Settings → AI: one sidebar entry for everything AI, with its pages in a picker on top.
/// Agents (the Agent Hub), Gateway (the LLM gateway), Tools (MCP) and Terminal (agents run in
/// a terminal, and AI usage). Each page is still its own `SettingsSection`, so a link to one
/// (`openSettings(.gateway)`) opens it.
struct AISettings: View {
    @EnvironmentObject var services: AppServices
    @ObservedObject var navigation: SettingsNavigation

    private var page: SettingsSection {
        guard let section = navigation.section, section.isAIPage else { return .agentHub }
        return section
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("AI settings", selection: Binding(get: { page }, set: { navigation.section = $0 })) {
                ForEach(SettingsSection.aiPages) { Text($0.aiTitle).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 440)
            .padding(.horizontal, DS.Space.xl)
            .padding(.top, DS.Space.m)
            .padding(.bottom, DS.Space.xs)
            pageView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var pageView: some View {
        switch page {
        case .gateway: GatewaySettings(hub: services.hub)
        case .aiTools: AIToolsSettings(hub: services.hub)
        case .agents: AgentSettings(agents: services.agents)
        default: AgentHubSettings(hub: services.hub)
        }
    }
}
