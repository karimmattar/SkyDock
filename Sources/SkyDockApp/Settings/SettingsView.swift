import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, behavior, tabs, activities, clipboard, developer, agents, agentHub, gateway, timers, actions, shortcuts, permissions, storage, about
    /// AI → Tools (MCP). Added after the others so the pages before keep their snapshot numbers.
    case aiTools

    /// The pages under one AI entry in the sidebar, in the order of its picker. `agentHub` is the
    /// first, so it stands for the entry.
    static let aiPages: [SettingsSection] = [.agentHub, .gateway, .aiTools, .agents]

    var isAIPage: Bool { Self.aiPages.contains(self) }

    /// The sidebar: every page, with the AI pages as one entry where the first of them was.
    static var sidebar: [SettingsSection] {
        var seenAI = false
        return allCases.filter { section in
            guard section.isAIPage else { return true }
            defer { seenAI = true }
            return !seenAI
        }.map { $0.isAIPage ? .agentHub : $0 }
    }

    /// The entry a page is under in the sidebar.
    var sidebarEntry: SettingsSection { isAIPage ? .agentHub : self }

    /// The page's name in the AI picker.
    var aiTitle: String {
        switch self {
        case .agentHub: return "Agents"
        case .gateway: return "Gateway"
        case .aiTools: return "Tools"
        case .agents: return "Terminal"
        default: return title
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .behavior: return "Island Behavior"
        case .tabs: return "Tabs"
        case .activities: return "Live Activities"
        case .clipboard: return "Clipboard"
        case .developer: return "Developer"
        case .agents, .agentHub, .gateway, .aiTools: return "AI"
        case .timers: return "Timers"
        case .actions: return "Quick Actions"
        case .shortcuts: return "Shortcuts"
        case .permissions: return "Permissions"
        case .storage: return "Storage"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .behavior: return "cursorarrow.motionlines"
        case .tabs: return "square.grid.2x2"
        case .activities: return "capsule.inset.filled"
        case .clipboard: return "doc.on.clipboard"
        case .developer: return "terminal"
        case .agents, .agentHub, .gateway, .aiTools: return "sparkles"
        case .timers: return "timer"
        case .actions: return "bolt"
        case .shortcuts: return "keyboard"
        case .permissions: return "lock.shield"
        case .storage: return "internaldrive"
        case .about: return "info.circle"
        }
    }

    /// Filled symbol for the sidebar tile.
    var tileSymbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintbrush.fill"
        case .behavior: return "cursorarrow.motionlines"
        case .tabs: return "square.grid.2x2.fill"
        case .activities: return "capsule.inset.filled"
        case .clipboard: return "doc.on.clipboard.fill"
        case .developer: return "terminal.fill"
        case .agents, .agentHub, .gateway, .aiTools: return "sparkles"
        case .timers: return "timer"
        case .actions: return "bolt.fill"
        case .shortcuts: return "keyboard.fill"
        case .permissions: return "lock.shield.fill"
        case .storage: return "internaldrive.fill"
        case .about: return "info.circle.fill"
        }
    }

    /// Tile color, in the spirit of System Settings.
    var tileColor: Color {
        switch self {
        case .general: return Color(nsColor: .systemGray)
        case .appearance: return Color(nsColor: .systemBlue)
        case .behavior: return Color(nsColor: .systemPurple)
        case .tabs: return Color(nsColor: .systemIndigo)
        case .activities: return .brandSky
        // A part's page wears the part's color.
        case .clipboard: return FeatureArea.clipboard.tint
        case .developer: return FeatureArea.dev.tint
        case .agents, .agentHub, .gateway, .aiTools: return FeatureArea.agents.tint
        case .timers: return FeatureArea.timers.tint
        case .actions: return FeatureArea.actions.tint
        case .shortcuts: return Color(nsColor: .systemGray)
        case .permissions: return Color(nsColor: .systemBlue)
        case .storage: return Color(nsColor: .systemGray)
        case .about: return .brandDeepSky
        }
    }
}

/// A white symbol on a rounded color tile, as in the System Settings sidebar.
struct SettingsTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = DS.Size.sidebarTile

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle.continuous(size * 0.27).fill(color.gradient))
            .accessibilityHidden(true)
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var section: SettingsSection? = .general {
        didSet { if let section, section.isAIPage { lastAIPage = section } }
    }
    /// The AI page last shown, so the sidebar's AI entry opens it again.
    private(set) var lastAIPage: SettingsSection = .agentHub

    /// The sidebar's selection: the AI pages are one entry.
    var sidebarSelection: SettingsSection? {
        get { section?.sidebarEntry }
        set {
            guard newValue != section?.sidebarEntry else { return }
            section = newValue == .agentHub ? lastAIPage : newValue
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        Group {
            if LiquidGlass.isSuppressed {
                // The User Guide's offscreen renders can't capture macOS 26's floating glass
                // sidebar, so they draw the same list as a plain column.
                HStack(spacing: 0) {
                    sidebar.listStyle(.sidebar).frame(width: 205)
                    Divider()
                    detailForm
                }
            } else {
                NavigationSplitView {
                    sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 205, max: 240)
                } detail: {
                    detailForm
                }
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .capsuleButtons()
    }

    private var sidebar: some View {
        List(SettingsSection.sidebar, selection: $navigation.sidebarSelection) { section in
            Label {
                Text(section.title)
            } icon: {
                SettingsTile(symbol: section.tileSymbol, color: section.tileColor)
            }
            .tag(section)
        }
        .safeAreaInset(edge: .top, spacing: 0) { sidebarHeader }
    }

    /// The selected page. Each page is its own `SettingsPage` form.
    private var detailForm: some View {
        detail
            .navigationTitle(navigation.section?.title ?? "SkyDock")
    }

    /// App icon, name and version above the sidebar, like the account row in System Settings.
    private var sidebarHeader: some View {
        HStack(spacing: DS.Space.s + 2) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("SkyDock").font(.headline)
                Text("Version \(SkyDockInfo.version)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.m + 2)
        .padding(.top, DS.Space.s)
        .padding(.bottom, DS.Space.s + 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var detail: some View {
        switch navigation.section ?? .general {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .behavior: BehaviorSettings()
        case .tabs: TabsSettings()
        case .activities: ActivitiesSettings()
        case .clipboard: ClipboardSettings()
        case .developer: DeveloperSettings()
        case .agents, .agentHub, .gateway, .aiTools: AISettings(navigation: navigation)
        case .timers: TimerSettings()
        case .actions: QuickActionsSettings()
        case .shortcuts: ShortcutSettings()
        case .permissions: PermissionsSettings(permissions: services.permissions)
        case .storage: StorageSettings(uninstaller: services.uninstaller)
        case .about: AboutSettings(updates: services.updates)
        }
    }
}

// MARK: - Building blocks

/// A titled section of a Settings page. Pages are grouped forms, so the system draws the
/// rows, separators and backgrounds, and they follow each macOS version's design.
/// One Settings page: the system's grouped form (System Settings' layout on every macOS
/// version, with macOS 26's sections and spacing there) around the page's sections.
///
/// Each page owns its form so that modifiers on the page (sheets, `onAppear`) attach once.
/// On a `Group` or a `Section` they would be copied onto every section or row.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        Form { content() }
            .formStyle(.grouped)
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        Section {
            content()
        } header: {
            Text(title).accessibilityAddTraits(.isHeader)
        } footer: {
            if let footer {
                // Grouped forms put footers on the trailing side; explanations read better leading.
                Text(footer).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Space.s + 2)   // in line with the rows and the header
            }
        }
    }
}

struct SettingRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing().environment(\.settingRowTitle, title)
        }
    }
}

private struct SettingRowTitleKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    /// The title of the settings row a control sits in, so a control whose label is hidden
    /// (the row shows it) still has a name for VoiceOver.
    var settingRowTitle: String {
        get { self[SettingRowTitleKey.self] }
        set { self[SettingRowTitleKey.self] = newValue }
    }
}

/// A pop-up menu for a settings row. The User Guide's offscreen renders can't capture AppKit's
/// pop-up button (it comes out as an empty box), so while rendering it draws a lookalike that
/// shows the selected value.
struct MenuPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var width: CGFloat = 180
    @Environment(\.settingRowTitle) private var rowTitle

    var body: some View {
        if MenuPickerRendering.standIn {
            HStack(spacing: 6) {
                Text(options.first { $0.value == selection }?.title ?? "").lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .frame(width: width, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .controlColor))
                    .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
            )
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else {
            Picker(rowTitle, selection: $selection) {
                ForEach(options.indices, id: \.self) { Text(options[$0].title).tag(options[$0].value) }
            }
            .labelsHidden()
            .frame(width: width)
        }
    }
}

enum MenuPickerRendering {
    /// Set by SnapshotRenderer before it renders; never in normal use.
    static var standIn = false
}

struct ToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, subtitle: subtitle) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}

// MARK: - General

struct GeneralSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginError: String?
    @State private var cliMessage: String?
    @State private var cliPath = CLIInstaller.installedPath

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Startup", footer: loginError) {
                ToggleRow(title: "Launch SkyDock at login", isOn: Binding(get: { launchAtLogin }, set: { value in
                    loginError = LaunchAtLogin.set(value)
                    launchAtLogin = LaunchAtLogin.isEnabled
                }))
                ToggleRow(title: "Show menu bar icon", subtitle: "If hidden, reopen SkyDock from Finder or Spotlight to get back to Settings.",
                          isOn: $settings.prefs.showMenuBarIcon)
                ToggleRow(title: "Check for updates automatically", isOn: $settings.prefs.checkForUpdates)
            }
            SettingsGroup(title: "Displays") {
                SettingRow(title: "Show the island on") {
                    MenuPicker(selection: $settings.prefs.displayPlacement,
                               options: DisplayPlacement.allCases.map { ($0, $0.title) })
                }
                SettingRow(title: "On displays without a notch", subtitle: "External monitors and older MacBooks get a virtual notch.") {
                    MenuPicker(selection: $settings.prefs.virtualNotchStyle,
                               options: VirtualNotchStyle.allCases.map { ($0, $0.title) })
                }
                ToggleRow(title: "Hide while an app is full screen", subtitle: "Videos, games and presentations stay distraction-free. The shortcut still opens the island.",
                          isOn: $settings.prefs.hideInFullscreen)
            }
            SettingsGroup(title: "Command-line tool",
                          footer: "The skydock command lets scripts, shells and AI agents talk to the island: skydock notify, skydock run, skydock timer, skydock chat…") {
                SettingRow(title: cliPath == nil ? "Not installed" : "Installed at \(cliPath!)",
                           subtitle: cliMessage) {
                    if cliPath == nil {
                        Button("Install…") {
                            let result = CLIInstaller.install()
                            cliMessage = result.message
                            cliPath = CLIInstaller.installedPath
                        }
                    } else {
                        Button("Uninstall") {
                            CLIInstaller.uninstall()
                            cliPath = CLIInstaller.installedPath
                            cliMessage = nil
                        }
                    }
                }
            }
            SettingsGroup(title: "Welcome") {
                SettingRow(title: "Show the welcome tour again") {
                    Button("Open Tour") { services.showOnboarding() }
                }
            }
        }
    }
}

// MARK: - Appearance

struct AppearanceSettings: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Island") {
                SettingRow(title: "Expanded size") {
                    Picker("Expanded size", selection: $settings.prefs.islandSize) {
                        ForEach(IslandSize.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                SettingRow(title: "Animation") {
                    Picker("Animation", selection: $settings.prefs.animationStyle) {
                        ForEach(AnimationStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                ToggleRow(title: "Drop shadow", isOn: $settings.prefs.showShadow)
            }
            SettingsGroup(title: "Feedback") {
                ToggleRow(title: "Haptic feedback", subtitle: "A light tap on Force Touch trackpads when the island opens.",
                          isOn: $settings.prefs.hapticFeedback)
                ToggleRow(title: "Sound effects", subtitle: "Command finished, timer done, agent needs you.",
                          isOn: $settings.prefs.soundEffects)
            }
        }
    }
}

// MARK: - Behavior

struct BehaviorSettings: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Opening") {
                ToggleRow(title: "Open on hover", subtitle: "Otherwise click the notch (or use the shortcut).", isOn: $settings.prefs.openOnHover)
                SettingRow(title: "Hover delay", subtitle: "\(Int(settings.prefs.hoverDelay * 1000)) ms") {
                    Slider(value: $settings.prefs.hoverDelay, in: 0.05...1.0, step: 0.05).frame(width: 200)
                        .accessibilityLabel("Hover delay")
                        .accessibilityValue("\(Int(settings.prefs.hoverDelay * 1000)) milliseconds")
                }
                .disabled(!settings.prefs.openOnHover)
                SettingRow(title: "Close delay", subtitle: "\(Int(settings.prefs.collapseDelay * 1000)) ms after the pointer leaves") {
                    Slider(value: $settings.prefs.collapseDelay, in: 0.1...2.0, step: 0.05).frame(width: 200)
                        .accessibilityLabel("Close delay")
                        .accessibilityValue("\(Int(settings.prefs.collapseDelay * 1000)) milliseconds")
                }
            }
            SettingsGroup(title: "Tabs") {
                SettingRow(title: "Open to") {
                    MenuPicker(selection: $settings.prefs.defaultTab,
                               options: settings.prefs.visibleTabs.map { ($0, $0.title) })
                }
                ToggleRow(title: "Remember the last tab", isOn: $settings.prefs.rememberLastTab)
            }
        }
    }
}

// MARK: - Tabs

struct TabsSettings: View {
    @EnvironmentObject var settings: SettingsStore
    /// Every row gets this height, so the list can be sized to show them all without scrolling.
    /// Measuring doesn't work here (a list's rows don't report their size to it), and the
    /// natural height differs between macOS versions: macOS 26's taller switches made it 36 pt.
    private static let rowHeight: CGFloat = 36

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Tabs", footer: "Drag to reorder. Hidden tabs keep working in the background (e.g. the clipboard keeps recording).") {
                List {
                    ForEach(settings.prefs.tabOrder, id: \.self) { tab in
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                            Image(systemName: tab.symbolName).frame(width: 20).foregroundStyle(tab.tint)
                            Text(tab.title)
                            Spacer()
                            Toggle("Show \(tab.title)", isOn: Binding(
                                get: { !settings.prefs.hiddenTabs.contains(tab) },
                                set: { visible in
                                    if visible {
                                        settings.prefs.hiddenTabs.removeAll { $0 == tab }
                                    } else if settings.prefs.visibleTabs.count > 1 {
                                        settings.prefs.hiddenTabs.append(tab)
                                    }
                                })
                            )
                            .toggleStyle(.switch)
                            .labelsHidden()
                        }
                    }
                    .onMove { from, to in settings.prefs.tabOrder.move(fromOffsets: from, toOffset: to) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Self.rowHeight)
                .frame(height: CGFloat(settings.prefs.tabOrder.count) * Self.rowHeight)
                // Everything fits, so scrolling over the list moves the page instead.
                .scrollDisabled(true)
                Button("Restore Default Order") {
                    settings.prefs.tabOrder = DockTab.defaultOrder
                    settings.prefs.hiddenTabs = []
                }
            }
        }
    }
}

// MARK: - Live activities

struct ActivitiesSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Show around the notch", footer: "When several are active, the most important one is shown; the rest are a click away.") {
                ForEach(ActivityKind.allCases) { kind in
                    ToggleRow(title: kind.title, isOn: Binding(
                        get: { !settings.prefs.disabledActivities.contains(kind) },
                        set: { on in
                            if on { settings.prefs.disabledActivities.removeAll { $0 == kind } }
                            else if !settings.prefs.disabledActivities.contains(kind) { settings.prefs.disabledActivities.append(kind) }
                        }))
                }
            }
            SettingsGroup(title: "Details") {
                SettingRow(title: "Banner duration", subtitle: String(format: "%.1f s", settings.prefs.bannerDuration)) {
                    Slider(value: $settings.prefs.bannerDuration, in: 2...12, step: 0.5).frame(width: 200)
                        .accessibilityLabel("Banner duration")
                        .accessibilityValue(String(format: "%.1f seconds", settings.prefs.bannerDuration))
                }
                ToggleRow(title: "Keep showing media while paused", isOn: $settings.prefs.showMediaWhenPaused)
                SettingRow(title: "Announce meetings", subtitle: "\(settings.prefs.meetingLeadMinutes) minutes before they start") {
                    Stepper("Announce meetings", value: $settings.prefs.meetingLeadMinutes, in: 1...30).labelsHidden()
                }
                SettingRow(title: "Low battery warning", subtitle: "At \(settings.prefs.lowBatteryThreshold)%") {
                    Stepper("Low battery warning", value: $settings.prefs.lowBatteryThreshold, in: 5...50, step: 5).labelsHidden()
                }
                ToggleRow(title: "Show downloads", subtitle: "Progress for files arriving in ~/Downloads, with Add to Shelf.",
                          isOn: $settings.prefs.watchDownloads)
                ToggleRow(title: "System alerts", subtitle: "Warn when memory runs low, the Mac runs hot or the disk is nearly full.",
                          isOn: $settings.prefs.systemAlerts)
            }
            SettingsGroup(title: "Volume & brightness",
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

// MARK: - Clipboard

struct ClipboardSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @State private var newApp = ""

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "History", footer: "History is stored only on this Mac (~/Library/Application Support/SkyDock), where other accounts can't read it.") {
                ToggleRow(title: "Record clipboard history", isOn: $settings.prefs.clipboardEnabled)
                SettingRow(title: "Keep up to", subtitle: "\(settings.prefs.clipboardLimit) items (pinned items are kept)") {
                    Stepper("Keep up to", value: $settings.prefs.clipboardLimit, in: 20...1000, step: 20).labelsHidden()
                }
                ToggleRow(title: "Skip passwords marked as secret",
                          subtitle: "Ignores what password managers mark as concealed or temporary. Not every app marks passwords, so pause recording or add the app below when it matters.",
                          isOn: $settings.prefs.clipboardIgnoreConcealed)
                ToggleRow(title: "Paste when selecting an item", subtitle: "Requires Accessibility permission.", isOn: Binding(
                    get: { settings.prefs.clipboardPasteOnSelect },
                    set: { on in
                        settings.prefs.clipboardPasteOnSelect = on
                        if on && !AXIsProcessTrusted() { services.permissions.requestAccessibility() }
                    }))
            }
            SettingsGroup(title: "Storage", footer: "Pinned items are never deleted automatically. They count toward the storage limit.") {
                SettingRow(title: "Storage limit",
                           subtitle: "\(settings.prefs.clipboardStorageLimitMB) MB · \(storageUsed) used") {
                    Stepper("Storage limit", value: $settings.prefs.clipboardStorageLimitMB, in: Preferences.clipboardStorageLimitRange, step: 100)
                        .labelsHidden()
                }
                SettingRow(title: "Pinned items", subtitle: "Up to \(settings.prefs.clipboardPinnedLimit)") {
                    Stepper("Pinned items", value: $settings.prefs.clipboardPinnedLimit, in: Preferences.clipboardPinnedLimitRange, step: 10)
                        .labelsHidden()
                }
                SettingRow(title: "When history is full",
                           subtitle: "Also applies to pinning past the limit: the oldest pin is unpinned, or the new one is turned away.") {
                    MenuPicker(selection: $settings.prefs.clipboardWhenFull,
                               options: [(.removeOldest, "Delete the oldest"), (.refuseNew, "Don't save, and tell me")],
                               width: 190)
                }
                ToggleRow(title: "Delete items after 30 days", subtitle: "Pinned items are kept.",
                          isOn: $settings.prefs.clipboardDeleteOldItems)
            }
            SettingsGroup(title: "Privacy", footer: "Clearing empties the system clipboard only; your saved history stays until you clear it in the Clipboard tab.") {
                ToggleRow(title: "Remove tracking from copied links",
                          subtitle: "Strips utm_, fbclid, gclid and similar parameters as you copy a link.",
                          isOn: $settings.prefs.clipboardCleanLinks)
                SettingRow(title: "Clear the clipboard after",
                           subtitle: "Useful after copying a password or a one-time code.") {
                    MenuPicker(selection: $settings.prefs.clipboardAutoClearMinutes,
                               options: [(0, "Never"), (1, "1 minute"), (5, "5 minutes"), (15, "15 minutes"), (60, "1 hour")],
                               width: 130)
                }
                ToggleRow(title: "Clear the clipboard when the screen locks", isOn: $settings.prefs.clipboardClearOnLock)
            }
            SettingsGroup(title: "Never record from these apps", footer: "Bundle identifiers, e.g. com.1password.1password") {
                ForEach(settings.prefs.clipboardExcludedApps, id: \.self) { bundle in
                    HStack {
                        if let icon = NSWorkspace.shared.appIcon(bundleID: bundle) {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                        }
                        Text(NSWorkspace.shared.appName(bundleID: bundle) ?? bundle)
                        Text(bundle).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            settings.prefs.clipboardExcludedApps.removeAll { $0 == bundle }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Record from this app again")
                        .accessibilityLabel("Stop excluding \(NSWorkspace.shared.appName(bundleID: bundle) ?? bundle)")
                    }
                }
                HStack {
                    TextField("com.example.app", text: $newApp).textFieldStyle(.roundedBorder).onSubmit(addApp)
                    Button("Add", action: addApp).disabled(newApp.trimmed.isEmpty)
                    Button("Choose App…", action: chooseApp)
                }
            }
        }
    }

    private var storageUsed: String {
        ByteCountFormatter.string(fromByteCount: ClipboardHistory(items: services.clipboard.items).totalBytes, countStyle: .file)
    }

    private func addApp() {
        let value = newApp.trimmed
        guard !value.isEmpty, !settings.prefs.clipboardExcludedApps.contains(value) else { return }
        settings.prefs.clipboardExcludedApps.append(value)
        newApp = ""
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url)?.bundleIdentifier else { return }
        if !settings.prefs.clipboardExcludedApps.contains(bundle) { settings.prefs.clipboardExcludedApps.append(bundle) }
    }
}

// MARK: - Developer

struct DeveloperSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @State private var shell: ShellIntegration.Shell = .zsh
    @State private var copied = false

    private var cliPath: String { CLIInstaller.installedPath ?? AppPaths.preferredCLIPath ?? "skydock" }

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Long-running commands",
                          footer: "Add one line to your shell config and SkyDock tells you when commands that take longer than 10 seconds finish — with exit status and duration.") {
                Picker("Shell", selection: $shell) {
                    Text("zsh").tag(ShellIntegration.Shell.zsh)
                    Text("bash").tag(ShellIntegration.Shell.bash)
                    Text("fish").tag(ShellIntegration.Shell.fish)
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
                let line = setupLine
                HStack {
                    Text(line)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(line, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }
                }
                ToggleRow(title: "Only notify when the terminal isn't focused", isOn: $settings.prefs.commandNotifyOnlyWhenUnfocused)
            }
            SettingsGroup(title: "Ports & dev servers") {
                ToggleRow(title: "Announce new dev servers", subtitle: "A banner with an Open button when something starts listening on a dev port.",
                          isOn: $settings.prefs.notifyNewDevServers)
                ToggleRow(title: "Include system services in the port list", isOn: $settings.prefs.showSystemPorts)
            }
            SettingsGroup(title: "Keep awake") {
                ToggleRow(title: "Keep the display on too", subtitle: "Off: only prevents system sleep (builds and downloads keep running).",
                          isOn: $settings.prefs.awakeKeepsDisplayOn)
            }
            SettingsGroup(title: "Scripting", footer: "Most commands also work as links, e.g. skydock://notify?title=Deployed&style=success") {
                Group {
                    ForEach(examples, id: \.self) { example in
                        Text(example).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var setupLine: String {
        let quoted = Format.shellQuoted(cliPath)
        switch shell {
        case .zsh: return "eval \"$(\(quoted) shell-init zsh)\"   # ~/.zshrc"
        case .bash: return "eval \"$(\(quoted) shell-init bash)\"   # ~/.bashrc"
        case .fish: return "\(quoted) shell-init fish | source   # ~/.config/fish/config.fish"
        }
    }

    private var examples: [String] {
        [
            "skydock notify \"Build passed\" --style success",
            "skydock run -- npm test",
            "skydock timer 25m Focus",
            "skydock awake 2h",
            "skydock shelf ./dist/app.dmg",
            "skydock open clipboard",
        ]
    }
}

// MARK: - Agents

struct AgentSettings: View {
    @ObservedObject var agents: AgentService
    @EnvironmentObject var settings: SettingsStore
    /// What the last switch did, in the CLI's words (or why it couldn't).
    @State private var result: String?
    @State private var busy: AgentKind?
    @State private var makingPlugin = false

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Terminal Sessions", footer: footer) {
                ForEach(shownAgents, id: \.self) { agent in
                    SettingRow(title: agent.displayName, subtitle: location(agent)) {
                        if busy == agent {
                            ProgressView().controlSize(.small)
                        } else {
                            Toggle(agent.displayName, isOn: hooks(for: agent))
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                    }
                }
                if hasClaudeApp {
                    SettingRow(title: "Claude Cowork",
                               subtitle: "Cowork runs hooks only from a plugin. Make it here, then upload it once in Claude → Customize → Plugins. Claude's chats have no hooks.") {
                        if makingPlugin {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Make Plugin…") { makeCoworkPlugin() }
                        }
                    }
                }
                SettingRow(title: "Other agents (Aider, opencode, Kiro, Cline…)",
                           subtitle: "In the agent's hook or notification settings, run skydock agent-hook <name> with the event JSON on stdin.") {
                    EmptyView()
                }
            }
            SettingsGroup(title: "Notifications",
                          footer: "For terminal sessions and for chats in the Agent Hub. To run Claude, GPT, Gemini and Antigravity from SkyDock, turn on Settings → AI → Agents.") {
                // One switch per behavior: "needs your input" alerts (sound and haptic), the
                // "finished" banner, and whether either of them makes a sound.
                ToggleRow(title: "Alert when an agent needs your input",
                          subtitle: "When a session or a chat waits for you. The Agent Hub's approval card shows either way.",
                          isOn: $settings.prefs.agentNotifyOnWaiting)
                ToggleRow(title: "Banner when an agent finishes", isOn: $settings.prefs.agentNotifyOnDone)
                ToggleRow(title: "Play a sound", subtitle: "With either of the two above.", isOn: $settings.prefs.agentSound)
                    .disabled(!settings.prefs.agentNotifyOnWaiting && !settings.prefs.agentNotifyOnDone)
            }
            SettingsGroup(title: "Usage & Limits",
                          footer: "Read only on this Mac, from ~/.claude/projects and ~/.codex/sessions; nothing is sent anywhere. The dollar figure is what the same tokens would cost at public API prices, not what your plan charges. Also in Terminal: skydock usage") {
                ToggleRow(title: "Show token usage and plan limits",
                          subtitle: "Today's tokens and API value, the last 7 days, Claude's 5-hour window and Codex's limits, in the Agents tab.",
                          isOn: $settings.prefs.agentUsageEnabled)
                ToggleRow(title: "Warn when a Codex limit is almost used up",
                          subtitle: "A banner at \(Int(UsageService.warningPercent))%, with the time it resets.",
                          isOn: $settings.prefs.agentLimitWarnings)
                    .disabled(!settings.prefs.agentUsageEnabled)
            }
        }
        .onAppear { agents.refreshInstallState() }
    }

    private var footer: String {
        if let result { return result }
        return "See in the notch when an agent in a terminal, an editor or the Antigravity app is working, needs you, or finishes. "
            + "Only agents that have run on this Mac are listed. "
            + "Turning one on adds SkyDock's hook to that agent's settings file and keeps everything else in it; "
            + "the file is backed up first. Hooks finish within 2 seconds and never hold up the agent, even when SkyDock isn't running. "
            + "Restart a running agent for the change to reach it."
    }

    private func hooks(for agent: AgentKind) -> Binding<Bool> {
        Binding(get: { agents.installed[agent] ?? false }, set: { install in
            busy = agent
            result = nil
            agents.setHooks(agent, installed: install) { _, text in
                busy = nil
                let fallback = install ? "\(agent.displayName) sessions now show in the notch." : "\(agent.displayName)'s hooks are removed."
                result = text.isEmpty ? fallback : text
            }
        })
    }

    /// Claude's Mac app is installed, so its Cowork tasks can be followed through the plugin.
    private var hasClaudeApp: Bool {
        AgentKind.claude.appBundleIdentifiers.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    /// Writes the Cowork plugin, shows it in Finder and opens Claude's page for uploading it.
    private func makeCoworkPlugin() {
        makingPlugin = true
        result = nil
        agents.makeCoworkPlugin { path, text in
            makingPlugin = false
            result = text
            guard let path else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            if let page = URL(string: CoworkPlugin.uploadPage) { NSWorkspace.shared.open(page) }
        }
    }

    /// The agents with a switch: those that have run on this Mac, and any whose hook is on.
    private var shownAgents: [AgentKind] {
        let shown = AgentKind.hookable.filter { agents.present.contains($0) || agents.installed[$0] == true }
        return shown.isEmpty ? [.claude, .codex, .gemini] : shown
    }

    /// The file the switch edits, and which states that agent can report.
    private func location(_ agent: AgentKind) -> String {
        guard let target = HookTarget.target(for: agent) else { return "" }
        let path = target.path(home: NSHomeDirectory(), environment: ProcessInfo.processInfo.environment)
        let home = NSHomeDirectory()
        let shortPath = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        switch agent {
        case .antigravity: return shortPath + " · app, IDE and agy · no \"needs you\""
        case .cursor: return shortPath + " · editor and cursor-agent · no \"needs you\""
        case .windsurf: return shortPath + " · no \"needs you\""
        default: return shortPath
        }
    }
}

// MARK: - Timers

struct TimerSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @State private var presetsText = ""

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Pomodoro") {
                SettingRow(title: "Focus", subtitle: "\(Int(settings.prefs.pomodoro.focusMinutes)) min") {
                    Stepper("Focus minutes", value: $settings.prefs.pomodoro.focusMinutes, in: 5...120, step: 5).labelsHidden()
                }
                SettingRow(title: "Short break", subtitle: "\(Int(settings.prefs.pomodoro.shortBreakMinutes)) min") {
                    Stepper("Short break minutes", value: $settings.prefs.pomodoro.shortBreakMinutes, in: 1...30).labelsHidden()
                }
                SettingRow(title: "Long break", subtitle: "\(Int(settings.prefs.pomodoro.longBreakMinutes)) min") {
                    Stepper("Long break minutes", value: $settings.prefs.pomodoro.longBreakMinutes, in: 5...60, step: 5).labelsHidden()
                }
                SettingRow(title: "Long break after", subtitle: "\(settings.prefs.pomodoro.sessionsBeforeLongBreak) focus sessions") {
                    Stepper("Focus sessions before a long break", value: $settings.prefs.pomodoro.sessionsBeforeLongBreak, in: 2...8).labelsHidden()
                }
            }
            SettingsGroup(title: "Presets", footer: "Minutes, separated by commas (up to 8).") {
                HStack {
                    TextField("Timer presets", text: $presetsText, prompt: Text("1, 5, 10, 25"))
                        .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(savePresets)
                    Button("Save", action: savePresets)
                }
            }
        }
        .onAppear { presetsText = settings.prefs.timerPresets.map(String.init).joined(separator: ", ") }
    }

    private func savePresets() {
        let values = presetsText.split(whereSeparator: { $0 == "," || $0 == " " })
            .compactMap { Int($0) }
            .filter { $0 > 0 && $0 <= 24 * 60 }
        var unique: [Int] = []
        for value in values where !unique.contains(value) { unique.append(value) }
        if !unique.isEmpty { settings.prefs.timerPresets = Array(unique.prefix(8)) }
        presetsText = settings.prefs.timerPresets.map(String.init).joined(separator: ", ")
    }
}

// MARK: - Quick actions

struct QuickActionsSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @State private var editing: QuickAction?
    @State private var deleting: QuickAction?
    @State private var confirmingRestore = false

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Quick Actions", footer: "Shell commands run with your login shell (PATH from ~/.zshrc etc.), time out after 10 minutes, and show their output in a banner.") {
                ForEach(settings.prefs.quickActions) { action in
                    HStack(spacing: 10) {
                        Image(systemName: action.symbol).frame(width: 22).foregroundStyle(DockTab.actions.tint)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(action.title)
                            Text("\(action.kind.title): \(action.value)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Edit") { editing = action }
                        Button {
                            deleting = action
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Delete")
                        .accessibilityLabel("Delete \(action.title)")
                        moveButtons(action)
                    }
                }
                HStack {
                    Button("Add Action…") {
                        editing = QuickAction(title: "", symbol: "bolt.fill", kind: .shell, value: "")
                    }
                    Spacer()
                    Button("Restore Defaults…") { confirmingRestore = true }
                }
            }
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { action in
            Button("Delete", role: .destructive) { settings.prefs.quickActions.removeAll { $0.id == action.id } }
        } message: { _ in
            Text("The quick action is removed from SkyDock and the Command Bar.")
        }
        .confirmationDialog("Restore the default quick actions?", isPresented: $confirmingRestore) {
            Button("Restore Defaults", role: .destructive) { settings.prefs.quickActions = QuickAction.defaults }
        } message: {
            Text("Your quick actions are replaced with the ones SkyDock came with, and any you added are removed.")
        }
        .sheet(item: $editing) { action in
            QuickActionEditor(action: action) { saved in
                if let index = settings.prefs.quickActions.firstIndex(where: { $0.id == saved.id }) {
                    settings.prefs.quickActions[index] = saved
                } else {
                    settings.prefs.quickActions.append(saved)
                }
                editing = nil
            } cancel: {
                editing = nil
            }
            .capsuleButtons()
        }
    }

    private func moveButtons(_ action: QuickAction) -> some View {
        let actions = settings.prefs.quickActions
        let index = actions.firstIndex(where: { $0.id == action.id }) ?? 0
        return HStack(spacing: 2) {
            Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless).disabled(index == 0)
                .help("Move up").accessibilityLabel("Move \(action.title) up")
            Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless).disabled(index >= actions.count - 1)
                .help("Move down").accessibilityLabel("Move \(action.title) down")
        }
    }

    private func move(_ index: Int, by delta: Int) {
        let target = index + delta
        guard settings.prefs.quickActions.indices.contains(index), settings.prefs.quickActions.indices.contains(target) else { return }
        settings.prefs.quickActions.swapAt(index, target)
    }
}

struct QuickActionEditor: View {
    @State var action: QuickAction
    let save: (QuickAction) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(action.title.isEmpty ? "New Quick Action" : "Edit Quick Action").font(.title3.bold())
            Form {
                TextField("Title", text: $action.title)
                Picker("Type", selection: $action.kind) {
                    ForEach(QuickActionKind.allCases) { Text($0.title).tag($0) }
                }
                TextField(action.kind == .shell ? "Command" : "Value", text: $action.value, prompt: Text(action.kind.valuePlaceholder))
                    .font(action.kind == .shell ? Font.system(.body, design: .monospaced) : Font.body)
                HStack {
                    TextField("SF Symbol", text: $action.symbol)
                    Image(systemName: NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) == nil ? "questionmark.square.dashed" : action.symbol)
                        .frame(width: 24)
                }
                if action.kind == .shell {
                    Toggle("Show output in a banner", isOn: $action.showOutput)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") { save(action) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(action.title.trimmed.isEmpty || action.value.trimmed.isEmpty)
            }
            .sheetButtonSize()
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - Shortcuts

struct ShortcutSettings: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    private static let islandKeys = [["⌘1 … ⌘9", "Switch tabs (⌘0: the tenth)"], ["Esc", "Close the island"], ["⌘W", "Close the island"], ["⌘,", "Settings"]]

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Global shortcuts", footer: "Shortcuts work everywhere. Only plain-text paste needs a permission (Accessibility). Click a shortcut, then press the new key combination (it must include ⌘, ⌥ or ⌃; ⇧ is optional).") {
                SettingRow(title: "Open / close the island") {
                    HStack {
                        KeyRecorder(combo: $settings.prefs.toggleHotkey)
                        Toggle("Open / close the island", isOn: $settings.prefs.toggleHotkeyEnabled).toggleStyle(.switch).labelsHidden()
                    }
                }
                SettingRow(title: "Open clipboard history") {
                    HStack {
                        KeyRecorder(combo: $settings.prefs.clipboardHotkey)
                        Toggle("Open clipboard history", isOn: $settings.prefs.clipboardHotkeyEnabled).toggleStyle(.switch).labelsHidden()
                    }
                }
                SettingRow(title: "Open the Command Bar", subtitle: "Search apps, SkyDock, system actions, clipboard history, sums and unit conversions.") {
                    HStack {
                        KeyRecorder(combo: $settings.prefs.commandBarHotkey)
                        Toggle("Open the Command Bar", isOn: $settings.prefs.commandBarHotkeyEnabled).toggleStyle(.switch).labelsHidden()
                    }
                }
                SettingRow(title: "Quick Ask", subtitle: "Ask a model through your Gateway from any app, with the text you selected. Needs Agents turned on; reading the selection needs Accessibility.") {
                    HStack {
                        KeyRecorder(combo: $settings.prefs.quickAskHotkey)
                        Toggle("Quick Ask", isOn: $settings.prefs.quickAskHotkeyEnabled).toggleStyle(.switch).labelsHidden()
                    }
                }
                .disabled(!settings.prefs.agentHubEnabled)
                SettingRow(title: "Paste as plain text", subtitle: "Pastes without formatting and keeps the original on the clipboard. Needs Accessibility.") {
                    HStack {
                        KeyRecorder(combo: $settings.prefs.plainPasteHotkey)
                        Toggle("Paste as plain text", isOn: Binding(get: { settings.prefs.plainPasteHotkeyEnabled }, set: { on in
                            settings.prefs.plainPasteHotkeyEnabled = on
                            if on && !AXIsProcessTrusted() { services.permissions.requestAccessibility() }
                        })).toggleStyle(.switch).labelsHidden()
                    }
                }
            }
            SettingsGroup(title: "While the island is open",
                          footer: "After you open the island with the shortcut or click it. When it opens on hover, your other app keeps the keyboard until you click the island.") {
                ForEach(Self.islandKeys, id: \.self) { item in
                    HStack {
                        Text(item[0]).font(.system(.body, design: .monospaced)).frame(width: 90, alignment: .leading)
                        Text(item[1]).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Click-to-record keyboard shortcut field.
struct KeyRecorder: View {
    @Binding var combo: KeyCombo
    @State private var recording = false

    var body: some View {
        Button {
            recording.toggle()
        } label: {
            Text(recording ? "Press shortcut…" : combo.displayString)
                .font(.system(.body, design: .rounded))
                .frame(minWidth: 120)
        }
        .background(KeyCaptureView(isActive: $recording) { keyCode, modifiers in
            let candidate = KeyCombo(keyCode: keyCode, modifiers: modifiers)
            if candidate.isValid { combo = candidate }
            recording = false
        })
    }
}

struct KeyCaptureView: NSViewRepresentable {
    @Binding var isActive: Bool
    let onCapture: (UInt32, UInt32) -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onCapture = onCapture
        context.coordinator.setActive(isActive) { isActive = false }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var onCapture: ((UInt32, UInt32) -> Void)?
        private var monitor: Any?

        func setActive(_ active: Bool, cancel: @escaping () -> Void) {
            if active, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    if event.keyCode == UInt16(kVK_Escape) {
                        cancel()
                        return nil
                    }
                    var carbon: UInt32 = 0
                    let flags = event.modifierFlags
                    if flags.contains(.command) { carbon |= KeyCombo.command }
                    if flags.contains(.option) { carbon |= KeyCombo.option }
                    if flags.contains(.control) { carbon |= KeyCombo.control }
                    if flags.contains(.shift) { carbon |= KeyCombo.shift }
                    self?.onCapture?(UInt32(event.keyCode), carbon)
                    return nil
                }
            } else if !active, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

// MARK: - Permissions

struct PermissionsSettings: View {
    @ObservedObject var permissions: PermissionsCenter
    @EnvironmentObject var services: AppServices
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Permissions", footer: "Every permission is optional. SkyDock works without them; each one unlocks the feature described. To take one back, turn SkyDock off in System Settings → Privacy & Security.") {
                ForEach(PermissionKind.allCases) { kind in
                    let active = kind.uses(settings.prefs).filter(\.active).map(\.feature)
                    let unused = permissions.granted[kind] == true && active.isEmpty
                    PermissionRow(kind: kind,
                                  usedBy: kind == .automation ? [] : active,
                                  warning: unused ? "Nothing you have turned on uses this any more. You can switch it off in System Settings."
                                      : permissions.deniedNote(kind)) {
                        if unused {
                            Button("Open System Settings") { permissions.openSettings(kind) }
                        } else {
                            PermissionAccessControl(kind: kind, permissions: permissions)
                        }
                    }
                }
            }
        }
        // Status is read again whenever you come back from System Settings.
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
    }
}

// MARK: - About

struct AboutSettings: View {
    @ObservedObject var updates: UpdateChecker
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        SettingsPage {
            Section {
                aboutCard
            }
            SettingsGroup(title: "Updates") {
                SettingRow(title: updates.updateAvailable ? "An update is available" : "Software update",
                           subtitle: updates.status) {
                    HStack(spacing: DS.Space.s) {
                        if updates.updateAvailable, let url = updates.releaseURL {
                            Button("Download") { NSWorkspace.shared.open(url) }.buttonStyle(.borderedProminent)
                        }
                        Button("Check Now") { updates.check(userInitiated: true) }
                    }
                }
                ToggleRow(title: "Check for updates automatically", isOn: $settings.prefs.checkForUpdates)
            }
            SettingsGroup(title: "Links") {
                linkRow("Project on GitHub", symbol: "chevron.left.forwardslash.chevron.right", path: "")
                linkRow("Release notes", symbol: "doc.text", path: "/releases")
                linkRow("Report an issue", symbol: "exclamationmark.bubble", path: "/issues/new")
            }
        }
    }

    /// The brand's sky with the icon resting on clouds, then the name and version.
    private var aboutCard: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                BrandSky(ground: Color(nsColor: .controlBackgroundColor), cloudHeight: 54)
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 76, height: 76)
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 5)
                    .padding(.bottom, 18)
                    .accessibilityHidden(true)
            }
            .frame(height: 132)
            // A banner inside the section, so its clouds needn't match the section's color.
            .clipShape(RoundedRectangle.continuous(DS.Radius.control))
            VStack(spacing: DS.Space.xs) {
                Text("SkyDock").font(.title2.bold())
                Text("Version \(SkyDockInfo.version) (\(SkyDockInfo.build)) · \(architecture)")
                    .font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("A free, open-source live island for your Mac's notch.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.top, DS.Space.xs)
            .padding(.bottom, DS.Space.l)
            .frame(maxWidth: .infinity)
        }
    }

    private func linkRow(_ title: String, symbol: String, path: String) -> some View {
        Button {
            if let url = URL(string: SkyDockInfo.repositoryURL + path) { NSWorkspace.shared.open(url) }
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens in your browser")
    }

    private var architecture: String {
        #if arch(arm64)
        return "Apple silicon"
        #else
        return "Intel"
        #endif
    }
}

// MARK: - Window

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let navigation = SettingsNavigation()

    init(services: AppServices) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "SkyDock Settings"
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 520)
        super.init(window: window)
        let root = SettingsView(navigation: navigation)
            .environmentObject(services.settings)
            .environmentObject(services)
        window.contentViewController = NSHostingController(rootView: root)
        window.delegate = self
        // Restore the user's last frame if there is one (and it is still on a connected screen).
        window.setFrameAutosaveName("SkyDockSettings")
        let restored = window.setFrameUsingName("SkyDockSettings")
            && NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) }
        if !restored { window.place(contentSize: NSSize(width: 820, height: 600)) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(section: SettingsSection? = nil) {
        if let section { navigation.section = section }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
