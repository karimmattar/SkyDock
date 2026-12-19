import Foundation

// MARK: - Preference value types

public enum DisplayPlacement: String, Codable, CaseIterable, Identifiable {
    /// The built-in (notched) display; falls back to the main display on desktops.
    case builtIn
    /// The display that currently has the menu bar.
    case main
    /// Every connected display.
    case all

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .builtIn: return "Built-in display"
        case .main: return "Main display"
        case .all: return "All displays"
        }
    }
}

/// How the island behaves on displays without a hardware notch.
public enum VirtualNotchStyle: String, Codable, CaseIterable, Identifiable {
    /// Invisible until the pointer touches the top-center edge or an activity runs.
    case revealOnHover
    /// Always show a small black pill.
    case alwaysVisible

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .revealOnHover: return "Reveal on hover"
        case .alwaysVisible: return "Always visible"
        }
    }
}

public enum IslandSize: String, Codable, CaseIterable, Identifiable {
    case compact, regular, large

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    /// Expanded island size in points.
    public var expandedSize: (width: Double, height: Double) {
        switch self {
        case .compact: return (580, 236)
        case .regular: return (660, 262)
        case .large: return (780, 312)
        }
    }
}

public enum AnimationStyle: String, Codable, CaseIterable, Identifiable {
    case bouncy, smooth, snappy

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// A global keyboard shortcut. `modifiers` uses Carbon flags so it can be passed to
/// `RegisterEventHotKey` directly.
public struct KeyCombo: Codable, Equatable, Hashable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public static let command: UInt32 = 1 << 8
    public static let shift: UInt32 = 1 << 9
    public static let option: UInt32 = 1 << 11
    public static let control: UInt32 = 1 << 12

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// A shortcut without ⌘, ⌥ or ⌃ would steal ordinary typing.
    public var isValid: Bool {
        modifiers & (KeyCombo.command | KeyCombo.option | KeyCombo.control) != 0
    }

    public var displayString: String {
        var s = ""
        if modifiers & KeyCombo.control != 0 { s += "⌃" }
        if modifiers & KeyCombo.option != 0 { s += "⌥" }
        if modifiers & KeyCombo.shift != 0 { s += "⇧" }
        if modifiers & KeyCombo.command != 0 { s += "⌘" }
        return s + KeyCombo.keyName(keyCode)
    }

    /// Names for ANSI virtual key codes (kVK_*).
    public static func keyName(_ code: UInt32) -> String {
        let names: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q",
            13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
            24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I",
            35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M",
            47: ".", 50: "`", 36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦", 115: "↖", 119: "↘",
            116: "⇞", 121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
            109: "F10", 103: "F11", 111: "F12",
        ]
        return names[code] ?? "Key\(code)"
    }
}

public enum QuickActionKind: String, Codable, CaseIterable, Identifiable {
    case openApp, openURL, openFolder, shell, shortcut

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .openApp: return "Open App"
        case .openURL: return "Open URL"
        case .openFolder: return "Open Folder"
        case .shell: return "Run Shell Command"
        case .shortcut: return "Run Shortcut"
        }
    }

    public var valuePlaceholder: String {
        switch self {
        case .openApp: return "/Applications/Xcode.app or com.apple.Terminal"
        case .openURL: return "https://github.com"
        case .openFolder: return "~/Developer"
        case .shell: return "brew upgrade"
        case .shortcut: return "Shortcut name"
        }
    }
}

/// A user-defined button in the Actions tab.
public struct QuickAction: Codable, Equatable, Identifiable, Hashable {
    public var id: UUID
    public var title: String
    public var symbol: String
    public var kind: QuickActionKind
    public var value: String
    /// For shell commands: show the output in the island when finished.
    public var showOutput: Bool

    public init(id: UUID = UUID(), title: String, symbol: String, kind: QuickActionKind, value: String, showOutput: Bool = true) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.kind = kind
        self.value = value
        self.showOutput = showOutput
    }

    /// Starting set for new installs. System toggles (sleep displays, dark mode, color picker,
    /// lock screen…) are built in, in the Actions tab's tool row and the Command Bar.
    public static let defaults: [QuickAction] = [
        QuickAction(title: "Terminal", symbol: "terminal", kind: .openApp, value: "com.apple.Terminal"),
        QuickAction(title: "Downloads", symbol: "arrow.down.circle", kind: .openFolder, value: "~/Downloads"),
        QuickAction(title: "Screenshot", symbol: "camera.viewfinder", kind: .shell, value: "screencapture -i -c", showOutput: false),
        QuickAction(title: "Activity Monitor", symbol: "waveform.path.ecg", kind: .openApp, value: "com.apple.ActivityMonitor"),
        QuickAction(title: "Flush Brew", symbol: "mug", kind: .shell, value: "brew update && brew upgrade && brew cleanup"),
    ]
}

// MARK: - Preferences

/// Every user setting, persisted as one JSON document. Missing or unreadable keys fall
/// back to defaults individually, so upgrades never reset a user's configuration.
public struct Preferences: Codable, Equatable {
    // General
    public var displayPlacement: DisplayPlacement = .builtIn
    public var hideInFullscreen = true
    public var virtualNotchStyle: VirtualNotchStyle = .revealOnHover
    public var showMenuBarIcon = true
    public var checkForUpdates = true
    public var onboardingCompleted = false

    // Island
    public var openOnHover = true
    public var hoverDelay: Double = 0.18
    public var collapseDelay: Double = 0.35
    public var hapticFeedback = true
    public var islandSize: IslandSize = .regular
    public var animationStyle: AnimationStyle = .bouncy
    public var showShadow = true

    // Tabs
    public var tabOrder: [DockTab] = DockTab.defaultOrder
    public var hiddenTabs: [DockTab] = []
    public var defaultTab: DockTab = .home
    public var rememberLastTab = true

    // Live activities
    public var disabledActivities: [ActivityKind] = []
    public var bannerDuration: Double = 4
    public var showMediaWhenPaused = false
    public var meetingLeadMinutes: Int = 5
    public var lowBatteryThreshold: Int = 20
    public var soundEffects = true
    public var showVolumeHUD = true
    public var showBrightnessHUD = true
    public var replaceSystemHUD = false
    /// Warn about low memory, overheating and a nearly full disk.
    public var systemAlerts = true

    // Clipboard
    public var clipboardEnabled = true
    public var clipboardLimit: Int = 200
    public var clipboardIgnoreConcealed = true
    public var clipboardExcludedApps: [String] = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "org.keepassxc.keepassxc", "com.apple.keychainaccess", "com.apple.Passwords", "com.lastpass.LastPass",
        "com.dashlane.dashlanephonefinal",
    ]
    public var clipboardPasteOnSelect = false
    /// Remove tracking parameters (utm_*, fbclid, gclid…) from links as they are copied.
    public var clipboardCleanLinks = false
    /// Empty the system clipboard this many minutes after the last copy (0 = never). History is kept.
    public var clipboardAutoClearMinutes: Int = 0
    /// Empty the system clipboard when the screen locks. History is kept.
    public var clipboardClearOnLock = false
    /// Recording is paused from the Clipboard tab. Kept across restarts, so a pause taken before
    /// handling secrets doesn't end when the Mac restarts.
    public var clipboardPaused = false
    /// Total size of clipboard history on disk, pinned items included (megabytes).
    public var clipboardStorageLimitMB = 500
    public var clipboardPinnedLimit = 50
    /// What happens when a copy or a pin would pass a limit.
    public var clipboardWhenFull: ClipboardFullBehavior = .removeOldest
    /// Delete unpinned items after `ClipboardRetention.expiryAge` (30 days). On for new
    /// installs; settings saved before it existed read it as off (see `decode`), so updating
    /// never deletes history someone already has without asking.
    public var clipboardDeleteOldItems = true

    // Developer
    public var showSystemPorts = false
    public var notifyNewDevServers = true
    public var commandNotifyOnlyWhenUnfocused = true

    // Agents
    public var agentNotifyOnWaiting = true
    public var agentNotifyOnDone = true
    public var agentSound = true
    /// Read Claude Code's and Codex's local logs for token usage and plan limits.
    public var agentUsageEnabled = true
    /// Warn when a Codex plan limit is nearly used up.
    public var agentLimitWarnings = true
    /// Run Claude, GPT and Gemini from SkyDock through its agent service (`skydockd`).
    public var agentHubEnabled = false
    /// ⌘↵ / ⇧⌘↵ / ⌘⌫ answer the approval card while it shows.
    public var permissionHotkeysEnabled = true
    /// The LLM gateway's last 24 hours (cost, else requests) next to the menu bar icon.
    public var gatewayUsageInMenuBar = true

    // Timers
    public var pomodoro = PomodoroConfig()
    public var timerPresets: [Int] = [1, 5, 10, 15, 25, 45, 60]

    // Shelf & downloads
    public var shelfRemoveAfterDragOut = false
    public var watchDownloads = true

    // Actions
    public var quickActions: [QuickAction] = QuickAction.defaults

    // Shortcuts
    // (Stored as value + enabled flag rather than optionals: a nil would be omitted from
    // the JSON and silently revert to the default during a key-by-key migration.)
    public var toggleHotkey = KeyCombo(keyCode: 49, modifiers: KeyCombo.control | KeyCombo.option)
    public var toggleHotkeyEnabled = true
    public var clipboardHotkey = KeyCombo(keyCode: 9, modifiers: KeyCombo.control | KeyCombo.option)
    public var clipboardHotkeyEnabled = true
    public var commandBarHotkey = KeyCombo(keyCode: 40, modifiers: KeyCombo.control | KeyCombo.option)
    public var commandBarHotkeyEnabled = true
    /// Pastes the clipboard as plain text into the front app (needs Accessibility).
    public var plainPasteHotkey = KeyCombo(keyCode: 9, modifiers: KeyCombo.control | KeyCombo.option | KeyCombo.shift)
    public var plainPasteHotkeyEnabled = false
    /// Quick Ask: a question to a model through the gateway from any app (with the Agent Hub on).
    public var quickAskHotkey = KeyCombo(keyCode: 0, modifiers: KeyCombo.control | KeyCombo.option)
    public var quickAskHotkeyEnabled = true
    /// The gateway model Quick Ask uses: `skydock/auto`, a route, or `provider/model`.
    public var quickAskModel = "skydock/auto"

    // Keep awake
    public var awakeKeepsDisplayOn = true

    public init() {}

    /// What a new install starts with: the Essentials features, so the island opens with a
    /// few tabs rather than all of them. `Preferences()` has every feature on, which is also
    /// what settings saved before Essentials existed decode to, so existing setups don't change.
    public static var newInstall: Preferences {
        var prefs = Preferences()
        FeaturePreset.essentials.apply(to: &prefs)
        return prefs
    }

    // MARK: Derived

    /// Visible tabs in user order, guaranteeing at least one.
    public var visibleTabs: [DockTab] {
        var order = tabOrder.filter { DockTab.allCases.contains($0) }
        for tab in DockTab.defaultOrder where !order.contains(tab) { order.append(tab) }
        let visible = order.filter { !hiddenTabs.contains($0) }
        return visible.isEmpty ? [.home] : visible
    }

    public func isActivityEnabled(_ kind: ActivityKind) -> Bool {
        !disabledActivities.contains(kind)
    }

    /// Quick actions in `imported` that these preferences don't already have (same kind and
    /// value). A settings file can come from anyone, and every quick action runs something when
    /// clicked: a shell command, a Shortcut, an app, or a file or URL that macOS opens (a
    /// `.command` file runs in Terminal). The app lists these and asks before importing.
    public func quickActionsNeedingReview(in imported: Preferences) -> [QuickAction] {
        let known = Set(quickActions.map { QuickActionKey(kind: $0.kind, value: $0.value) })
        return imported.quickActions.filter { !known.contains(QuickActionKey(kind: $0.kind, value: $0.value)) }
    }

    private struct QuickActionKey: Hashable {
        let kind: QuickActionKind
        let value: String
    }

    // MARK: Persistence

    public func encoded(pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try encoder.encode(self)
    }

    public static let clipboardStorageLimitRange = 100...10_000
    public static let clipboardPinnedLimitRange = 10...500

    /// Settings files larger than this are refused on import (a real one is a few kilobytes).
    public static let maxImportBytes = 1_048_576

    /// Decodes stored preferences, falling back to defaults key by key.
    /// Decodes a settings file the user chose to import. Unlike `decode`, which falls back to
    /// defaults so a damaged store never stops the app, this returns nil for anything that isn't
    /// a SkyDock settings object (no recognised keys), so a stray JSON file can't silently reset
    /// every setting.
    public static func decodeForImport(_ data: Data) -> Preferences? {
        guard data.count <= maxImportBytes,
              let parsed = try? JSONParser.parse(String(decoding: data, as: UTF8.self)),
              let pairs = parsed.objectValue,
              let defaultsData = try? Preferences().encoded(),
              let defaultsJSON = try? JSONParser.parse(String(decoding: defaultsData, as: UTF8.self)),
              pairs.contains(where: { defaultsJSON[$0.key] != nil }) else { return nil }
        return decode(data)
    }

    /// Every number brought into the range Settings offers. A settings file can be imported from
    /// anyone, and a value the app would never write itself (a meeting lead of 10^18 minutes) must
    /// not be able to crash it on every launch. `decode` applies this to everything it returns.
    public func clamped() -> Preferences {
        func bound(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound
        }
        func bound(_ value: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(value, range.lowerBound), range.upperBound)
        }
        var p = self
        p.hoverDelay = bound(p.hoverDelay, 0.05...1.0)
        p.collapseDelay = bound(p.collapseDelay, 0.1...2.0)
        p.bannerDuration = bound(p.bannerDuration, 2...12)
        p.meetingLeadMinutes = bound(p.meetingLeadMinutes, 1...30)
        p.lowBatteryThreshold = bound(p.lowBatteryThreshold, 5...50)
        p.clipboardLimit = bound(p.clipboardLimit, 20...1000)
        p.clipboardAutoClearMinutes = bound(p.clipboardAutoClearMinutes, 0...1440)
        p.clipboardStorageLimitMB = bound(p.clipboardStorageLimitMB, Self.clipboardStorageLimitRange)
        p.clipboardPinnedLimit = bound(p.clipboardPinnedLimit, Self.clipboardPinnedLimitRange)
        p.pomodoro.focusMinutes = bound(p.pomodoro.focusMinutes, 5...120)
        p.pomodoro.shortBreakMinutes = bound(p.pomodoro.shortBreakMinutes, 1...30)
        p.pomodoro.longBreakMinutes = bound(p.pomodoro.longBreakMinutes, 5...60)
        p.pomodoro.sessionsBeforeLongBreak = bound(p.pomodoro.sessionsBeforeLongBreak, 2...8)
        var presets: [Int] = []
        for minutes in p.timerPresets where (1...1440).contains(minutes) && !presets.contains(minutes) {
            presets.append(minutes)
        }
        p.timerPresets = presets.isEmpty ? Preferences().timerPresets : Array(presets.prefix(8))
        return p
    }

    public static func decode(_ data: Data) -> Preferences {
        decodeUnclamped(data).clamped()
    }

    private static func decodeUnclamped(_ data: Data) -> Preferences {
        let decoder = JSONDecoder()
        if let direct = try? decoder.decode(Preferences.self, from: data) { return direct }
        guard let stored = try? JSONParser.parse(String(decoding: data, as: UTF8.self)),
              let storedPairs = stored.objectValue,
              let defaultsData = try? Preferences().encoded(),
              let defaultsJSON = try? JSONParser.parse(String(decoding: defaultsData, as: UTF8.self)) else {
            return Preferences()
        }
        var merged = defaultsJSON
        for (key, value) in storedPairs where defaultsJSON[key] != nil {
            let candidate = merged.setting(key, to: deepMerge(base: defaultsJSON[key]!, overlay: value))
            let candidateData = Data(JSONFormatter.string(from: candidate, style: .compact).utf8)
            if (try? decoder.decode(Preferences.self, from: candidateData)) != nil {
                merged = candidate
            }
        }
        let mergedData = Data(JSONFormatter.string(from: merged, style: .compact).utf8)
        var result = (try? decoder.decode(Preferences.self, from: mergedData)) ?? Preferences()
        // Settings from before automatic deletion existed: keep history as it was.
        if storedPairs.contains(where: { $0.key == "clipboardEnabled" }),
           !storedPairs.contains(where: { $0.key == "clipboardDeleteOldItems" }) {
            result.clipboardDeleteOldItems = false
        }
        return result
    }

    static func deepMerge(base: JSONValue, overlay: JSONValue) -> JSONValue {
        guard case .object = base, let overlayPairs = overlay.objectValue else { return overlay }
        var result = base
        for (key, value) in overlayPairs {
            if let existing = base[key] {
                result = result.setting(key, to: deepMerge(base: existing, overlay: value))
            }
        }
        return result
    }
}
