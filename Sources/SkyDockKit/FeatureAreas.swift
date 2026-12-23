import Foundation

/// The parts of SkyDock people choose between in the welcome tour. Each one stands for the
/// tab, the live activities and the settings behind it, so switching an area off also stops
/// the work it does in the background: no clipboard polling, no port scans, no usage reads.
public enum FeatureArea: String, CaseIterable, Identifiable, Codable {
    case home, shelf, clipboard, timers, actions, notes, dev, agents, system, mirror, levels, battery

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Now Playing & Calendar"
        case .shelf: return "File Shelf"
        case .clipboard: return "Clipboard History"
        case .timers: return "Timers & Focus"
        case .actions: return "Quick Actions"
        case .notes: return "Notes"
        case .dev: return "Developer Tools"
        case .agents: return "AI Agents"
        case .system: return "System Monitor"
        case .mirror: return "Mirror"
        case .levels: return "Volume & Brightness"
        case .battery: return "Battery & Charging"
        }
    }

    /// One short line: it has to fit beside a switch in a two-column list.
    public var subtitle: String {
        switch self {
        case .home: return "Music, meetings and reminders"
        case .shelf: return "Hold files and AirDrop them"
        case .clipboard: return "Search everything you copy"
        case .timers: return "Timers and Pomodoro sessions"
        case .actions: return "One-click Mac tools"
        case .notes: return "A quick scratchpad"
        case .dev: return "Servers, ports, SSH, keep-awake"
        case .agents: return "Claude, GPT and Gemini agents"
        case .system: return "CPU, memory, disk and alerts"
        case .mirror: return "Check your camera before a call"
        case .levels: return "See the level as you change it"
        case .battery: return "Charging and low-battery alerts"
        }
    }

    /// SF Symbol for the area's tile.
    public var symbolName: String {
        switch self {
        case .home: return "music.note"
        case .shelf: return "tray.full.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .timers: return "timer"
        case .actions: return "bolt.fill"
        case .notes: return "note.text"
        case .dev: return "terminal.fill"
        case .agents: return "sparkles"
        case .system: return "gauge.with.dots.needle.67percent"
        case .mirror: return "camera.fill"
        case .levels: return "speaker.wave.2.fill"
        case .battery: return "battery.75percent"
        }
    }

    /// The island tab this area adds, if it adds one.
    public var tab: DockTab? {
        switch self {
        case .home: return .home
        case .shelf: return .shelf
        case .clipboard: return .clipboard
        case .timers: return .timer
        case .actions: return .actions
        case .notes: return .notes
        case .dev: return .dev
        case .agents: return .agents
        case .system: return .system
        case .mirror: return .mirror
        case .levels, .battery: return nil
        }
    }

    /// Live activities that belong to this area and go quiet with it.
    public var activities: [ActivityKind] {
        switch self {
        case .home: return [.media, .meeting]
        case .shelf: return [.download]
        case .timers: return [.timer]
        case .dev: return [.devServer]
        case .agents: return [.agent]
        case .levels: return [.hud]
        case .battery: return [.charging]
        case .clipboard, .actions, .notes, .system, .mirror: return []
        }
    }

    /// On while any part of it is: its tab, one of its live activities, or the work behind it.
    /// A tab hidden on its own (in its feature's options) keeps working, so hiding it alone doesn't switch an
    /// area off, and the tour must not count that area as off.
    public func isOn(in prefs: Preferences) -> Bool {
        let tabShown = tab.map { !prefs.hiddenTabs.contains($0) } ?? false
        let activityOn = activities.contains { prefs.isActivityEnabled($0) }
        switch self {
        case .levels:
            return activityOn && (prefs.showVolumeHUD || prefs.showBrightnessHUD)
        case .battery:
            return activityOn
        case .clipboard:
            return tabShown || prefs.clipboardEnabled
        case .shelf:
            return tabShown || activityOn || prefs.watchDownloads
        case .agents:
            return tabShown || activityOn || prefs.agentUsageEnabled || prefs.agentHubEnabled
        case .system:
            return tabShown || prefs.systemAlerts
        case .home, .timers, .dev:
            return tabShown || activityOn
        case .actions, .notes, .mirror:
            return tabShown
        }
    }

    /// Switches the area on or off. Turning it on restores the defaults of what it switched off.
    /// The island always keeps one tab, so turning off the last one is ignored (see `canTurnOff`).
    public func set(_ on: Bool, in prefs: inout Preferences) {
        if !on, !canTurnOff(in: prefs) { return }
        if let tab {
            prefs.hiddenTabs.removeAll { $0 == tab }
            if !on { prefs.hiddenTabs.append(tab) }
        }
        for kind in activities {
            prefs.disabledActivities.removeAll { $0 == kind }
            if !on { prefs.disabledActivities.append(kind) }
        }
        switch self {
        case .shelf:
            prefs.watchDownloads = on
        case .clipboard:
            prefs.clipboardEnabled = on
            prefs.clipboardHotkeyEnabled = on
        case .agents:
            prefs.agentUsageEnabled = on
            // Off by default: turning the area back on leaves the hub as the person set it.
            if !on { prefs.agentHubEnabled = false }
        case .system:
            prefs.systemAlerts = on
        case .levels:
            prefs.showVolumeHUD = on
            prefs.showBrightnessHUD = on
            // Its default is off, so turning the area back on leaves it off.
            if !on { prefs.replaceSystemHUD = false }
        case .home, .timers, .actions, .notes, .dev, .mirror, .battery:
            break
        }
    }

    /// False when its tab is the last one showing: the island needs something to show.
    public func canTurnOff(in prefs: Preferences) -> Bool {
        guard let tab, !prefs.hiddenTabs.contains(tab) else { return true }
        return prefs.visibleTabs.contains { $0 != tab }
    }

    public static func enabled(in prefs: Preferences) -> Set<FeatureArea> {
        Set(allCases.filter { $0.isOn(in: prefs) })
    }
}

/// Ready-made sets of areas, offered as starting points in the welcome tour. A new install
/// starts with Essentials (`Preferences.newInstall`).
public enum FeaturePreset: String, CaseIterable, Identifiable {
    case essentials, developer, everything

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .essentials: return "Essentials"
        case .developer: return "Developer"
        case .everything: return "Everything"
        }
    }

    public var subtitle: String {
        switch self {
        case .essentials: return "Music, files, clipboard, timers and AI agents"
        case .developer: return "Adds dev servers, quick actions and system stats"
        case .everything: return "Every feature, ready to go"
        }
    }

    public var symbolName: String {
        switch self {
        case .essentials: return "star.fill"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .everything: return "square.grid.2x2.fill"
        }
    }

    public var areas: Set<FeatureArea> {
        switch self {
        case .essentials:
            // Five tabs: Home, Shelf, Clipboard, Timer and Agents, plus the volume, brightness
            // and battery activities that have no tab.
            return [.home, .shelf, .clipboard, .timers, .agents, .levels, .battery]
        case .developer:
            return Set(FeatureArea.allCases).subtracting([.notes, .mirror])
        case .everything:
            return Set(FeatureArea.allCases)
        }
    }

    public func apply(to prefs: inout Preferences) {
        // Switch areas on first, so turning the others off never meets the last-tab rule.
        for area in FeatureArea.allCases where areas.contains(area) { area.set(true, in: &prefs) }
        for area in FeatureArea.allCases where !areas.contains(area) { area.set(false, in: &prefs) }
    }

    /// The preset these preferences match exactly, or nil for a custom choice.
    public static func matching(_ prefs: Preferences) -> FeaturePreset? {
        let enabled = FeatureArea.enabled(in: prefs)
        return allCases.first { $0.areas == enabled }
    }
}
