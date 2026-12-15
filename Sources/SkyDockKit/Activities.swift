import Foundation

/// Categories of compact "live activities" shown around the notch while collapsed.
/// Raw values double as stable identifiers in settings.
public enum ActivityKind: String, Codable, CaseIterable, Identifiable {
    case hud            // volume / brightness feedback
    case notification   // transient banner (CLI notify, command finished, clipboard copied…)
    case agent          // coding agent working / waiting
    case task           // `skydock run` / progress reported by scripts
    case timer          // countdown / pomodoro
    case meeting        // upcoming calendar event
    case charging       // power adapter connected / battery low
    case media          // now playing
    case devServer      // new dev server started listening
    case awake          // keep-awake is on
    case download       // file downloading

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hud: return "Volume & Brightness"
        case .notification: return "Notifications"
        case .agent: return "Coding Agents"
        case .task: return "Tasks & Commands"
        case .timer: return "Timers"
        case .meeting: return "Upcoming Meetings"
        case .charging: return "Battery & Charging"
        case .media: return "Now Playing"
        case .devServer: return "Dev Servers"
        case .awake: return "Keep Awake"
        case .download: return "Downloads"
        }
    }

    /// Default importance; higher wins the compact slot.
    public var defaultPriority: Int {
        switch self {
        case .hud: return 100
        case .notification: return 90
        case .agent: return 70
        case .task: return 65
        case .timer: return 60
        case .meeting: return 55
        case .charging: return 50
        case .download: return 45
        case .devServer: return 40
        case .media: return 30
        case .awake: return 10
        }
    }
}

/// Generic scheduler that decides which activity owns the compact island.
/// Pure and deterministic so the rules are unit-testable.
public struct ActivityScheduler<Item> {
    public struct Entry {
        public let id: String
        public let kind: ActivityKind
        public var priority: Int
        public var updatedAt: Date
        public var expiresAt: Date?
        public var item: Item
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    public mutating func upsert(id: String, kind: ActivityKind, item: Item, priority: Int? = nil,
                                now: Date = Date(), lifetime: TimeInterval? = nil) {
        let entry = Entry(id: id, kind: kind, priority: priority ?? kind.defaultPriority, updatedAt: now,
                          expiresAt: lifetime.map { now.addingTimeInterval($0) }, item: item)
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx] = entry
        } else {
            entries.append(entry)
        }
    }

    public mutating func remove(id: String) {
        entries.removeAll { $0.id == id }
    }

    public mutating func removeAll(kind: ActivityKind) {
        entries.removeAll { $0.kind == kind }
    }

    /// Drops expired entries; returns true if anything changed.
    @discardableResult
    public mutating func prune(now: Date = Date()) -> Bool {
        let before = entries.count
        entries.removeAll { ($0.expiresAt ?? .distantFuture) <= now }
        return entries.count != before
    }

    /// Highest priority wins; among equals the most recently updated.
    public func current(now: Date = Date(), enabled: (ActivityKind) -> Bool = { _ in true }) -> Entry? {
        entries
            .filter { ($0.expiresAt ?? .distantFuture) > now && enabled($0.kind) }
            .max { a, b in
                if a.priority != b.priority { return a.priority < b.priority }
                return a.updatedAt < b.updatedAt
            }
    }

    /// Everything except `current`, ordered by importance — used for the secondary indicator dots.
    public func others(now: Date = Date(), enabled: (ActivityKind) -> Bool = { _ in true }) -> [Entry] {
        guard let top = current(now: now, enabled: enabled) else { return [] }
        return entries
            .filter { $0.id != top.id && ($0.expiresAt ?? .distantFuture) > now && enabled($0.kind) }
            .sorted { a, b in a.priority != b.priority ? a.priority > b.priority : a.updatedAt > b.updatedAt }
    }

    /// Earliest future expiry — lets the UI schedule exactly one timer instead of polling.
    public func nextExpiry(after now: Date = Date()) -> Date? {
        entries.compactMap(\.expiresAt).filter { $0 > now }.min()
    }
}

/// Tabs of the expanded island. Raw values are used by `skydock open <tab>` and URLs.
public enum DockTab: String, Codable, CaseIterable, Identifiable {
    case home, shelf, clipboard, dev, agents, timer, system, actions, notes, mirror

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .shelf: return "Shelf"
        case .clipboard: return "Clipboard"
        case .dev: return "Dev"
        case .agents: return "Agents"
        case .timer: return "Timer"
        case .system: return "System"
        case .actions: return "Actions"
        case .notes: return "Notes"
        case .mirror: return "Mirror"
        }
    }

    /// The tab's SF Symbol, as an outline. The dock fills in the selected tab's icon
    /// (`symbolVariant(.fill)`), and menus show outlines, as macOS does.
    public var symbolName: String {
        switch self {
        case .home: return "house"
        case .shelf: return "tray.full"
        case .clipboard: return "doc.on.clipboard"
        case .dev: return "terminal"
        case .agents: return "sparkles"
        case .timer: return "timer"
        case .system: return "gauge.with.dots.needle.67percent"
        case .actions: return "bolt"
        case .notes: return "note.text"
        case .mirror: return "camera"
        }
    }

    public static func parse(_ text: String) -> DockTab? {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        if let tab = DockTab(rawValue: t) { return tab }
        switch t {
        case "music", "media", "nowplaying", "now-playing", "calendar": return .home
        case "files", "tray", "drop": return .shelf
        case "clip", "clips", "pasteboard", "history": return .clipboard
        case "ports", "developer", "servers", "ssh": return .dev
        case "ai", "agent", "claude", "codex": return .agents
        case "pomodoro", "timers", "stopwatch": return .timer
        case "stats", "monitor", "cpu", "battery": return .system
        case "shortcuts", "launcher", "quick": return .actions
        case "note", "scratchpad", "scratch": return .notes
        case "camera", "webcam": return .mirror
        default: return nil
        }
    }

    public static let defaultOrder: [DockTab] = [.home, .shelf, .clipboard, .dev, .agents, .timer, .system, .actions, .notes, .mirror]
}
