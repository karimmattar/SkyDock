import SwiftUI
import SkyDockKit

/// Settings → Island: how the island looks, opens and behaves, the order of its tabs, the
/// displays it shows on, and its banners. Which tabs it has is up to Features: a tab comes and
/// goes with its feature.
struct IslandSettings: View {
    @EnvironmentObject var settings: SettingsStore
    /// Every row gets this height, so the list can be sized to show them all without scrolling.
    /// Measuring doesn't work here (a list's rows don't report their size to it), and the
    /// natural height differs between macOS versions: macOS 26's taller rows made it 36 pt.
    private static let tabRowHeight: CGFloat = 36

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Look") {
                SettingRow(title: "Size when open") {
                    UISegmented("Size when open", selection: $settings.prefs.islandSize, segments: IslandSize.allCases.map { .init(value: $0, title: $0.title) })
                }
                SettingRow(title: "Animation") {
                    UISegmented("Animation", selection: $settings.prefs.animationStyle, segments: AnimationStyle.allCases.map { .init(value: $0, title: $0.title) })
                }
                ToggleRow(title: "Drop shadow", isOn: $settings.prefs.showShadow)
            }
            SettingsGroup(title: "Opening") {
                ToggleRow(title: "Open on hover", subtitle: "Otherwise click the notch (or use the shortcut).", isOn: $settings.prefs.openOnHover)
                SettingRow(title: "Hover delay", subtitle: "\(Int(settings.prefs.hoverDelay * 1000)) ms") {
                    Slider(value: $settings.prefs.hoverDelay.stepped(by: 0.05), in: 0.05...1.0).frame(width: 190).tint(.uiPrimary)
                        .accessibilityLabel("Hover delay")
                        .accessibilityValue("\(Int(settings.prefs.hoverDelay * 1000)) milliseconds")
                }
                .disabled(!settings.prefs.openOnHover)
                SettingRow(title: "Close delay", subtitle: "\(Int(settings.prefs.collapseDelay * 1000)) ms after the pointer leaves") {
                    Slider(value: $settings.prefs.collapseDelay.stepped(by: 0.05), in: 0.1...2.0).frame(width: 190).tint(.uiPrimary)
                        .accessibilityLabel("Close delay")
                        .accessibilityValue("\(Int(settings.prefs.collapseDelay * 1000)) milliseconds")
                }
                SettingRow(title: "Open to") {
                    MenuPicker(selection: $settings.prefs.defaultTab,
                               options: settings.prefs.visibleTabs.map { ($0, $0.title) })
                }
                ToggleRow(title: "Remember the last tab", isOn: $settings.prefs.rememberLastTab)
            }
            SettingsGroup(title: "Tabs", footer: "Drag to reorder. A tab comes and goes with its feature: switch features on and off in Features.") {
                List {
                    ForEach(settings.prefs.visibleTabs, id: \.self) { tab in
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal").font(.system(size: 11)).foregroundStyle(Color.uiFaint).accessibilityHidden(true)
                            Image(systemName: tab.symbolName).frame(width: 20).foregroundStyle(tab.tint).accessibilityHidden(true)
                            Text(tab.title)
                            Spacer()
                        }
                    }
                    .onMove(perform: moveTabs)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Self.tabRowHeight)
                .frame(height: CGFloat(settings.prefs.visibleTabs.count) * Self.tabRowHeight)
                // Everything fits, so scrolling over the list moves the page instead.
                .scrollDisabled(true)
                Button("Restore Default Order") { settings.prefs.tabOrder = DockTab.defaultOrder }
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
            SettingsGroup(title: "Banners and feedback",
                          footer: "Each feature's own activities around the notch (music, timers, agents…) are in its options, under Features.") {
                ActivityToggle(kind: .notification, title: "Notifications",
                               subtitle: "From the skydock command and from long commands in your shell.")
                ActivityToggle(kind: .task, title: "Tasks and progress",
                               subtitle: "While skydock run or a script's progress is going.")
                SettingRow(title: "Banner duration", subtitle: String(format: "%.1f s", settings.prefs.bannerDuration)) {
                    Slider(value: $settings.prefs.bannerDuration.stepped(by: 0.5), in: 2...12).frame(width: 190).tint(.uiPrimary)
                        .accessibilityLabel("Banner duration")
                        .accessibilityValue(String(format: "%.1f seconds", settings.prefs.bannerDuration))
                }
                ToggleRow(title: "Haptic feedback", subtitle: "A light tap on Force Touch trackpads when the island opens.",
                          isOn: $settings.prefs.hapticFeedback)
                ToggleRow(title: "Sound effects", subtitle: "Command finished, timer done, agent needs you.",
                          isOn: $settings.prefs.soundEffects)
            }
        }
    }

    /// The list shows only the tabs in use, so its positions are mapped back onto the whole
    /// order; tabs of features that are off keep their place after the others.
    private func moveTabs(from source: IndexSet, to destination: Int) {
        var visible = settings.prefs.visibleTabs
        visible.move(fromOffsets: source, toOffset: destination)
        let hidden = settings.prefs.tabOrder.filter { !visible.contains($0) }
        settings.prefs.tabOrder = visible + hidden
    }
}

/// A switch for one kind of live activity around the notch.
struct ActivityToggle: View {
    @EnvironmentObject var settings: SettingsStore
    let kind: ActivityKind
    var title: String? = nil
    var subtitle: String? = nil

    var body: some View {
        ToggleRow(title: title ?? kind.title, subtitle: subtitle, isOn: Binding(
            get: { settings.prefs.isActivityEnabled(kind) },
            set: { on in
                settings.prefs.disabledActivities.removeAll { $0 == kind }
                if !on { settings.prefs.disabledActivities.append(kind) }
            }))
    }
}
