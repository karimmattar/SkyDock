import AppKit
import Combine
import SwiftUI
import SkyDockKit

/// What appears to the left of the notch in compact mode.
enum ActivityLeading: Equatable {
    case symbol(String, Color)
    case artwork(NSImage?, fallback: String)
    case agent(AgentKind)
    case image(NSImage)
    /// One badge per agent provider at work, with a ring for its state (agent hub).
    case providers([ProviderBadge])
}

/// An agent provider in the compact island: spinning ring while it works, amber while it waits.
struct ProviderBadge: Equatable {
    var kind: AgentKind
    var waiting: Bool
}

/// What appears to the right of the notch in compact mode.
enum ActivityTrailing: Equatable {
    case none
    case text(String, Color)
    /// Live countdown rendered by the view (no per-second state updates).
    case countdown(end: Date?, pausedRemaining: TimeInterval?, Color)
    /// Count-up clock from a start date (stopwatch, running tasks).
    case elapsed(since: Date, Color)
    case audioBars(playing: Bool, Color)
    case spinner(Color)
    case progress(Double, Color)
    case level(Double, Color)
    case status(success: Bool)
    case attention(Color)
    /// "2 running · 1 waiting" (agent hub).
    case counts(running: Int, waiting: Int)
}

struct LiveActivity: Identifiable, Equatable {
    var id: String
    var kind: ActivityKind
    var leading: ActivityLeading
    var trailing: ActivityTrailing
    /// Optional caption shown in the wider "peek" state and in accessibility labels.
    var title: String?
    var subtitle: String?
    /// Tab opened when the activity is clicked.
    var tab: DockTab?
    /// Draw an attention glow around the island.
    var glow: Color?
    /// Wider ears for activities with more to show (the agent hub's counts).
    var earWidth: CGFloat? = nil
}

/// A permission request shown as the island's interrupt card.
struct ApprovalPrompt: Equatable {
    var request: PermissionRequest
    var position: Int
    var total: Int
    var shownAt: Date
}

enum BannerAction: Equatable {
    case openURL(URL)
    case openTab(DockTab)
    case revealFile(URL)
    case addToShelf(URL)
    case custom(String)
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    /// Banners with the same key replace each other instead of queueing.
    var key: String?
    var leading: ActivityLeading
    var title: String
    var body: String?
    var style: NotifyStyle = .info
    var duration: TimeInterval = 4
    var actionTitle: String?
    var action: BannerAction?

    static func == (a: Banner, b: Banner) -> Bool { a.id == b.id }
}

/// Decides what the collapsed island shows: one compact activity at a time (by priority)
/// plus transient banners. Uses exactly one timer for the nearest expiry — no polling.
final class ActivityCenter: ObservableObject {
    @Published private(set) var current: LiveActivity?
    @Published private(set) var others: [LiveActivity] = []
    @Published private(set) var banner: Banner?
    /// A request an agent is waiting on. It interrupts whatever the island shows.
    @Published var approval: ApprovalPrompt?
    /// True while an island on some screen shows the approval card (its shortcuts are live).
    @Published private(set) var approvalVisible = false
    private var approvalScreens = Set<CGDirectDisplayID>()

    /// Filter applied to every activity (wired to the user's per-kind toggles).
    var isEnabled: (ActivityKind) -> Bool = { _ in true } {
        didSet { recompute() }
    }

    /// Multiplier applied to banner durations (user setting "Banner duration" / 4 s default).
    var bannerDurationScale: Double = 1

    /// Invoked when a banner action is performed.
    var actionHandler: ((BannerAction) -> Void)?

    private var scheduler = ActivityScheduler<LiveActivity>()
    private var bannerQueue: [Banner] = []
    private var expiryTimer: Timer?
    private var bannerTimer: Timer?
    private(set) var bannerHeld = false

    // MARK: Activities

    func set(_ activity: LiveActivity, lifetime: TimeInterval? = nil, priority: Int? = nil) {
        if let existing = scheduler.entries.first(where: { $0.id == activity.id }),
           existing.item == activity, lifetime == nil, existing.expiresAt == nil {
            return
        }
        scheduler.upsert(id: activity.id, kind: activity.kind, item: activity, priority: priority, lifetime: lifetime)
        recompute()
    }

    func remove(id: String) {
        guard scheduler.entries.contains(where: { $0.id == id }) else { return }
        scheduler.remove(id: id)
        recompute()
    }

    func removeAll(kind: ActivityKind) {
        guard scheduler.entries.contains(where: { $0.kind == kind }) else { return }
        scheduler.removeAll(kind: kind)
        recompute()
    }

    func activity(id: String) -> LiveActivity? {
        scheduler.entries.first { $0.id == id }?.item
    }

    func activities(kind: ActivityKind) -> [LiveActivity] {
        scheduler.entries.filter { $0.kind == kind }.map(\.item)
    }

    private func recompute() {
        let now = Date()
        scheduler.prune(now: now)
        let top = scheduler.current(now: now, enabled: isEnabled)?.item
        let rest = scheduler.others(now: now, enabled: isEnabled).map(\.item)
        if top != current { current = top }
        if rest != others { others = rest }

        expiryTimer?.invalidate()
        expiryTimer = nil
        if let next = scheduler.nextExpiry(after: now) {
            let timer = Timer(fire: next.addingTimeInterval(0.01), interval: 0, repeats: false) { [weak self] _ in
                self?.recompute()
            }
            RunLoop.main.add(timer, forMode: .common)
            expiryTimer = timer
        }
    }

    /// Each screen's island reports whether it shows the approval card.
    func setApprovalVisible(_ visible: Bool, on display: CGDirectDisplayID) {
        if visible { approvalScreens.insert(display) } else { approvalScreens.remove(display) }
        let any = !approvalScreens.isEmpty
        if any != approvalVisible { approvalVisible = any }
    }

    // MARK: Banners

    func post(_ banner: Banner) {
        guard isEnabled(.notification) || banner.style == .error else { return }
        if let key = banner.key {
            if self.banner?.key == key {
                show(banner)
                return
            }
            bannerQueue.removeAll { $0.key == key }
        }
        if self.banner == nil {
            show(banner)
        } else {
            bannerQueue.append(banner)
            if bannerQueue.count > 5 { bannerQueue.removeFirst(bannerQueue.count - 5) }
        }
    }

    /// Keeps the banner on screen while the pointer is over it.
    func holdBanner(_ hold: Bool) {
        bannerHeld = hold
        if hold {
            bannerTimer?.invalidate()
        } else if let banner {
            scheduleBannerDismissal(after: min(banner.duration * bannerDurationScale, 2.5))
        }
    }

    func dismissBanner() {
        bannerTimer?.invalidate()
        bannerTimer = nil
        if bannerQueue.isEmpty {
            banner = nil
        } else {
            show(bannerQueue.removeFirst())
        }
    }

    /// Removes every activity and banner at once. Snapshot rendering uses it to move between
    /// unrelated states; nothing in the running app needs it.
    func clearAll() {
        bannerTimer?.invalidate()
        bannerTimer = nil
        bannerQueue.removeAll()
        banner = nil
        approval = nil
        for kind in ActivityKind.allCases { scheduler.removeAll(kind: kind) }
        recompute()
    }

    // MARK: Save failures

    /// What's failing to save right now, so each failure is reported once and not on every retry.
    private var failingSaves: Set<String> = []

    /// Reports that `what` ("your notes", "the Shelf"…) couldn't be written to disk. Shown once
    /// until a save of it works again, as an error so it shows even with notifications off.
    func saveFailed(_ what: String, _ error: Error) {
        Log.app.error("Couldn't save \(what, privacy: .public): \(error.localizedDescription)")
        guard failingSaves.insert(what).inserted else { return }
        post(Banner(key: "save.\(what)", leading: .symbol("exclamationmark.triangle.fill", .failure),
                    title: "Couldn't save \(what)",
                    body: "SkyDock keeps trying. Check that your Mac has free disk space.", style: .error, duration: 10))
    }

    func saveSucceeded(_ what: String) {
        failingSaves.remove(what)
    }

    func perform(_ action: BannerAction) {
        actionHandler?(action)
        dismissBanner()
    }

    private func show(_ banner: Banner) {
        self.banner = banner
        scheduleBannerDismissal(after: banner.duration * bannerDurationScale)
        announce(banner)
    }

    /// Reads the banner out with VoiceOver: it's gone in seconds and never takes focus.
    private func announce(_ banner: Banner) {
        guard let app = NSApp else { return }
        var text = [banner.title, banner.body].compactMap { $0 }.joined(separator: ". ")
        if let actionTitle = banner.actionTitle { text += ". \(actionTitle) is available in the island." }
        let urgent = banner.style == .error || banner.style == .warning
        NSAccessibility.post(element: app, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: (urgent ? NSAccessibilityPriorityLevel.high : .medium).rawValue])
    }

    private func scheduleBannerDismissal(after seconds: TimeInterval) {
        bannerTimer?.invalidate()
        let timer = Timer(timeInterval: max(1, seconds), repeats: false) { [weak self] _ in
            guard let self, !self.bannerHeld else { return }
            self.dismissBanner()
        }
        RunLoop.main.add(timer, forMode: .common)
        bannerTimer = timer
    }
}
