import Foundation
import SkyDockKit

/// Adds up AI coding-agent usage (tokens, estimated API value, Codex plan limits) from the
/// logs Claude Code and Codex keep on this Mac. The parsing lives in SkyDockKit/AgentUsage.swift.
///
/// Battery-friendly by design: the logs are read only while the Agents tab is open (once a
/// minute), and once shortly after an agent finishes a turn, so a limit warning can appear.
/// Each read picks up only what was appended since the last one.
final class UsageService: ObservableObject {
    @Published private(set) var report: UsageReport?
    /// Set by `loadDemo()` for snapshot rendering.
    var isShowingDemo = false

    private let settings: SettingsStore
    private let activities: ActivityCenter
    /// Used only on `queue`.
    private let scanner = UsageScanner()
    private let queue = DispatchQueue(label: "app.skydock.usage", qos: .utility)
    private var scanning = false
    private var subscribers = 0
    private var timer: Timer?
    private var deferredRefresh: DispatchWorkItem?
    /// Limit warnings already shown, by window and reset time, so each is shown once.
    private var warned = Set<String>()

    /// Share of a Codex limit at which SkyDock warns.
    static let warningPercent = 90.0

    init(settings: SettingsStore, activities: ActivityCenter) {
        self.settings = settings
        self.activities = activities
    }

    private var isEnabled: Bool { settings.prefs.agentUsageEnabled && !isShowingDemo }

    // MARK: Lifecycle

    func subscribe() {
        subscribers += 1
        guard subscribers == 1 else { return }
        refresh()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func unsubscribe() {
        subscribers = max(0, subscribers - 1)
        guard subscribers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    /// An agent finished a turn: read the new tokens and limit readings a moment later, once
    /// the agent has written them. Several turns in quick succession cause one read.
    func agentFinishedTurn() {
        guard isEnabled, deferredRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.deferredRefresh = nil
            self?.refresh()
        }
        deferredRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    /// Turning tracking off forgets the report; turning it on reads right away.
    func settingsChanged() {
        if settings.prefs.agentUsageEnabled {
            if subscribers > 0 { refresh() }
        } else {
            report = nil
        }
    }

    func refresh() {
        guard isEnabled, !scanning else { return }
        scanning = true
        queue.async { [weak self] in
            guard let self else { return }
            let now = Date()
            let scan = self.scanner.scan(now: now)
            let report = UsageReport.build(records: scan.records, limits: scan.limits, now: now)
            DispatchQueue.main.async {
                self.scanning = false
                guard self.isEnabled else { return }
                if self.report != report { self.report = report }
                self.warnAboutLimits(report, now: now)
            }
        }
    }

    // MARK: Limit warnings

    private func warnAboutLimits(_ report: UsageReport, now: Date) {
        guard settings.prefs.agentLimitWarnings, let limits = report.codexLimits else { return }
        for window in limits.current(now: now) where window.usedPercent >= Self.warningPercent {
            let key = "\(window.title)|\(Int(window.resetsAt?.timeIntervalSince1970 ?? 0))"
            guard warned.insert(key).inserted else { continue }
            activities.post(Self.limitBanner(window, now: now))
        }
    }

    /// The warning for a Codex limit that's almost used up (also rendered for the User Guide).
    static func limitBanner(_ window: RateLimitWindow, now: Date) -> Banner {
        var body = "\(Int(window.usedPercent.rounded()))% used"
        if let resets = window.resetsAt { body += " · resets " + resetText(resets, now: now) }
        return Banner(key: "usage:codex", leading: .agent(.codex),
                      title: "Codex \(window.title.lowercased()) limit almost reached",
                      body: body, style: .warning, duration: 8, action: .openTab(.agents))
    }

    /// "4:10 PM" today, "Fri 9:00 AM" later.
    static func resetText(_ date: Date, now: Date = Date()) -> String {
        let formatter = Calendar.current.isDate(date, inSameDayAs: now) ? todayFormatter : laterFormatter
        return formatter.string(from: date)
    }

    /// Made once each: views call `resetText` from `body`.
    private static let todayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.timeStyle = .short
        return formatter
    }()

    private static let laterFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("EEE j:mm")
        return formatter
    }()

    // MARK: Demo

    /// Sample numbers for the showcase renders and the demo video.
    func loadDemo(now: Date = Date()) {
        isShowingDemo = true
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let claudeTokens = [4.1, 6.8, 2.2, 9.5, 7.4, 3.1, 5.6]
        let claudeCost = [3.10, 5.20, 1.60, 7.90, 6.10, 2.40, 4.35]
        let codexTokens = [0.6, 1.2, 0, 0.9, 1.8, 0.4, 1.1]
        let codexCost = [0.40, 0.80, 0, 0.60, 1.20, 0.30, 0.75]
        var days: [UsageReport.Day] = []
        for index in 0..<7 {
            guard let start = calendar.date(byAdding: .day, value: index - 6, to: today) else { continue }
            var day = UsageReport.Day(start: start)
            day.claude.tokens = TokenCounts(input: Int(claudeTokens[index] * 1_000_000))
            day.claude.cost = claudeCost[index]
            day.claude.responses = 120
            day.codex.tokens = TokenCounts(input: Int(codexTokens[index] * 1_000_000))
            day.codex.cost = codexCost[index]
            day.codex.responses = codexTokens[index] > 0 ? 30 : 0
            days.append(day)
        }
        var window = UsageTotals()
        window.tokens = TokenCounts(input: 2_300_000)
        window.cost = 1.85
        window.responses = 48
        let windowStart = calendar.dateInterval(of: .hour, for: now.addingTimeInterval(-2 * 3600))?.start ?? now
        let limits = CodexRateLimits(
            primary: RateLimitWindow(usedPercent: 42, windowMinutes: 300, resetsAt: now.addingTimeInterval(2 * 3600 + 600)),
            secondary: RateLimitWindow(usedPercent: 18, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(4 * 86_400)),
            plan: "plus", observedAt: now)
        report = UsageReport(generated: now, days: days, models: [], projects: [],
                             claudeWindow: .init(start: windowStart, end: windowStart.addingTimeInterval(UsageReport.claudeWindowLength),
                                                 totals: window),
                             codexLimits: limits)
    }
}
