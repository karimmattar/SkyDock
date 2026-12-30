import AppKit
import SwiftUI
import SkyDockKit

// Settings → Features: one switch per feature, the same switches as the welcome tour. A switch
// turns the whole feature on or off together: its tab, its activities around the notch and the
// work behind it (the clipboard recording, the downloads watcher…). The feature's options,
// including showing or hiding its tab on its own, are one click further.

extension FeatureArea {
    /// Whether the feature has options beyond its switch. Notes and Mirror are only their tab.
    var hasOptions: Bool {
        switch self {
        case .notes, .mirror: return false
        default: return true
        }
    }
}

struct FeaturesSettings: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var hub: AgentHub

    var body: some View {
        if let feature = navigation.feature {
            FeatureDetail(area: feature, navigation: navigation)
        } else {
            FeatureList(navigation: navigation, hub: hub)
        }
    }
}

/// The list of features, each with its switch and a way to its options.
private struct FeatureList: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore
    @State private var confirmAgentsOff = false

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Features",
                          footer: "A feature that's off has no tab, shows nothing around the notch and does no work in the background. Its settings are kept for when you turn it back on.") {
                ForEach(FeatureArea.allCases) { area in
                    row(area)
                }
            }
        }
        .confirmationDialog("Turn off AI Agents?", isPresented: $confirmAgentsOff) {
            Button("Stop Agents and Turn Off", role: .destructive) { FeatureArea.agents.set(false, in: &settings.prefs) }
        } message: {
            Text("Agents are working right now. Turning AI Agents off stops them.")
        }
    }

    private var agentsAreWorking: Bool {
        settings.prefs.agentHubEnabled
            && (hub.runningCount > 0 || hub.waitingCount > 0 || hub.automations.contains(where: \.isRunning))
    }

    private func row(_ area: FeatureArea) -> some View {
        let canTurnOff = area.canTurnOff(in: settings.prefs)
        return HStack(spacing: DS.Space.s + 2) {
            if area.hasOptions {
                Button {
                    navigation.show(area)
                } label: {
                    label(area, chevron: true).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(area.title)
                .accessibilityHint("Shows its options")
            } else {
                label(area, chevron: false)
            }
            Toggle(area.title, isOn: Binding(
                get: { area.isOn(in: settings.prefs) },
                set: { on in
                    if !on, area == .agents, agentsAreWorking {
                        confirmAgentsOff = true
                    } else {
                        area.set(on, in: &settings.prefs)
                    }
                }))
                .toggleStyle(.uiSwitch)
                .disabled(!canTurnOff)
                .help(canTurnOff ? "" : "The island always keeps at least one tab.")
        }
    }

    private func label(_ area: FeatureArea, chevron: Bool) -> some View {
        HStack(spacing: DS.Space.s + 2) {
            UITile(symbol: area.symbolName, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(area.title)
                Text(area.subtitle).font(.system(size: 11)).foregroundStyle(Color.uiFaint).lineLimit(1)
            }
            Spacer(minLength: DS.Space.xs)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.uiFaint)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// One feature's options, under a way back to the list.
struct FeatureDetail: View {
    let area: FeatureArea
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: DS.Space.s) {
                    UITile(symbol: area.symbolName, size: 20)
                    Text(area.title).font(.headline)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                HStack {
                    Button {
                        navigation.feature = nil
                    } label: {
                        Label("Features", systemImage: "chevron.left")
                    }
                    .buttonStyle(.uiGhost)
                    .padding(.leading, -DS.Space.m)
                    .keyboardShortcut("[", modifiers: .command)
                    .accessibilityLabel("Back to Features")
                    Spacer()
                }
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.top, DS.Space.m)
            .padding(.bottom, DS.Space.xs)
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var page: some View {
        switch area {
        case .home: NowPlayingSettings()
        case .shelf: ShelfSettings()
        case .clipboard: ClipboardSettings()
        case .timers: TimerSettings()
        case .actions: QuickActionsSettings()
        case .dev: DeveloperSettings()
        case .agents: AgentsFeatureSettings()
        case .system: SystemMonitorSettings()
        case .levels: LevelsSettings()
        case .battery: BatterySettings()
        case .notes, .mirror: SettingsPage { FeatureIslandGroup(area: area) }
        }
    }
}

/// "In the island": the feature's tab and its activities around the notch, each on its own.
/// The feature's main switch turns them all on or off together.
struct FeatureIslandGroup: View {
    @EnvironmentObject var settings: SettingsStore
    let area: FeatureArea
    var footer: String? = nil

    var body: some View {
        SettingsGroup(title: "In the island", footer: footer) {
            if let tab = area.tab {
                let shown = !settings.prefs.hiddenTabs.contains(tab)
                // The island always keeps one tab.
                let last = shown && settings.prefs.visibleTabs.count <= 1
                ToggleRow(title: "Show the \(tab.title) tab", isOn: Binding(
                    get: { shown },
                    set: { on in
                        settings.prefs.hiddenTabs.removeAll { $0 == tab }
                        if !on { settings.prefs.hiddenTabs.append(tab) }
                    }))
                    .disabled(last)
                    .help(last ? "The island always keeps at least one tab." : "")
            }
            ForEach(area.activities) { kind in
                ActivityToggle(kind: kind, title: kind.featureTitle)
            }
        }
    }
}

extension ActivityKind {
    /// The switch's title in a feature's options, where the feature is already named.
    var featureTitle: String {
        switch self {
        case .media: return "Show what's playing around the notch"
        case .meeting: return "Announce meetings around the notch"
        case .download: return "Show downloads around the notch"
        case .timer: return "Show the running timer around the notch"
        case .devServer: return "Announce dev servers around the notch"
        case .agent: return "Show working agents around the notch"
        case .hud: return "Show volume and brightness changes"
        case .charging: return "Show charging around the notch"
        case .awake: return "Show Keep Awake around the notch"
        case .notification, .task: return title
        }
    }
}

// MARK: - Options of features without a page of their own

private struct NowPlayingSettings: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Now Playing") {
                ToggleRow(title: "Keep showing media while paused", isOn: $settings.prefs.showMediaWhenPaused)
            }
            SettingsGroup(title: "Calendar") {
                SettingRow(title: "Announce meetings", subtitle: "This long before they start.") {
                    UIStepper("Announce meetings", text: "\(settings.prefs.meetingLeadMinutes) min",
                              value: $settings.prefs.meetingLeadMinutes, in: 1...30)
                }
            }
            FeatureIslandGroup(area: .home)
        }
    }
}

private struct ShelfSettings: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Downloads") {
                ToggleRow(title: "Watch the Downloads folder", subtitle: "Progress for files arriving in ~/Downloads, with Add to Shelf.",
                          isOn: $settings.prefs.watchDownloads)
            }
            FeatureIslandGroup(area: .shelf)
        }
    }
}

private struct AgentsFeatureSettings: View {
    @EnvironmentObject var services: AppServices

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "AI",
                          footer: "Agents SkyDock runs, agents in a terminal, notifications, usage, models and tools.") {
                SettingRow(title: "Agent settings") {
                    Button("Open AI Settings") { services.openSettings(.agentHub) }
                }
            }
            FeatureIslandGroup(area: .agents)
        }
    }
}

private struct SystemMonitorSettings: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Alerts") {
                ToggleRow(title: "System alerts", subtitle: "Warn when memory runs low, the Mac runs hot or the disk is nearly full.",
                          isOn: $settings.prefs.systemAlerts)
            }
            FeatureIslandGroup(area: .system)
        }
    }
}

private struct LevelsSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Volume and brightness",
                          footer: "SkyDock shows volume and brightness changes next to the macOS HUD. To show only SkyDock's, replace the system HUD: it handles the volume and brightness keys itself and needs Accessibility. Brightness is for the built-in display.") {
                ToggleRow(title: "Show volume changes", isOn: $settings.prefs.showVolumeHUD)
                ToggleRow(title: "Show brightness changes", isOn: $settings.prefs.showBrightnessHUD)
                ToggleRow(title: "Replace the system HUD", isOn: Binding(get: { settings.prefs.replaceSystemHUD }, set: { on in
                    settings.prefs.replaceSystemHUD = on
                    if on && !AXIsProcessTrusted() { services.permissions.requestAccessibility() }
                }))
            }
        }
    }
}

private struct BatterySettings: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Battery",
                          footer: "On battery power, a banner when the battery runs low and another at 10%. Plugging in and unplugging show around the notch.") {
                SettingRow(title: "Low battery warning") {
                    UIStepper("Low battery warning", text: "\(settings.prefs.lowBatteryThreshold)%",
                              value: $settings.prefs.lowBatteryThreshold, in: 5...50, step: 5)
                }
            }
        }
    }
}
