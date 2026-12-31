import AppKit
import Combine
import SwiftUI
import SkyDockKit

/// Countdown timers, Pomodoro and a stopwatch. State is timestamp-based; a single
/// one-shot Timer fires at completion, so nothing ticks while the UI is hidden.
final class TimerService: ObservableObject {
    @Published private(set) var countdown: Countdown?
    @Published private(set) var pomodoro: PomodoroState?
    @Published private(set) var stopwatchStart: Date?
    @Published private(set) var stopwatchAccumulated: TimeInterval = 0
    /// Newest first, as in the Clock app. At most 50 are kept.
    @Published private(set) var laps: [StopwatchLap] = []

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var completionTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    static let activityID = "timer"
    static let stopwatchActivityID = "stopwatch"

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
        // A Timer's clock stops while the Mac sleeps, so a timer that was due during sleep
        // would ring late by however long the Mac slept. Re-arm it from the wall clock.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleCompletion()
        }
    }

    deinit {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    var isPomodoro: Bool { pomodoro != nil }

    // MARK: Countdown

    func start(seconds: TimeInterval, label: String? = nil) {
        pomodoro = nil
        begin(Countdown(label: label?.isEmpty == false ? label! : "Timer", duration: seconds))
    }

    func startPomodoro() {
        var state = PomodoroState(config: settings.prefs.pomodoro)
        state.reset()
        pomodoro = state
        begin(Countdown(label: state.phase.title, duration: state.currentDuration))
    }

    private func begin(_ value: Countdown) {
        countdown = value
        scheduleCompletion()
        updateActivity()
    }

    func togglePause() {
        guard var c = countdown else { return }
        if c.isPaused { c.resume() } else { c.pause() }
        countdown = c
        scheduleCompletion()
        updateActivity()
    }

    func add(minutes: Double) {
        guard let c = countdown else { return }
        countdown = c.extended(by: minutes * 60)
        scheduleCompletion()
        updateActivity()
    }

    func stop() {
        completionTimer?.invalidate()
        completionTimer = nil
        countdown = nil
        pomodoro = nil
        activities.remove(id: Self.activityID)
    }

    func skipPhase() {
        guard pomodoro != nil else { return }
        advancePomodoro(announce: false)
    }

    private func scheduleCompletion() {
        completionTimer?.invalidate()
        completionTimer = nil
        guard let c = countdown, !c.isPaused else { return }
        let timer = Timer(timeInterval: max(0.05, c.remaining()), repeats: false) { [weak self] _ in self?.finished() }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        completionTimer = timer
    }

    private func finished() {
        guard let c = countdown else { return }
        if pomodoro != nil {
            advancePomodoro(announce: true)
            return
        }
        countdown = nil
        activities.remove(id: Self.activityID)
        activities.post(Banner(key: "timer", leading: .symbol("bell.fill", DockTab.timer.tint), title: "\(c.label) finished",
                               body: Format.duration(c.duration), style: .success, duration: 8,
                               actionTitle: "+5 min", action: .custom("timer.snooze")))
        Feedback.sound("Glass", enabled: settings.prefs.soundEffects)
        Feedback.haptic(settings.prefs.hapticFeedback)
    }

    func snooze() {
        start(seconds: 300, label: "Snooze")
    }

    private func advancePomodoro(announce: Bool) {
        guard var state = pomodoro else { return }
        let finishedPhase = state.phase
        state.config = settings.prefs.pomodoro
        let next = state.advance()
        pomodoro = state
        countdown = Countdown(label: next.title, duration: state.currentDuration)
        scheduleCompletion()
        updateActivity()
        if announce {
            let title = finishedPhase == .focus ? "Focus session done — take a break" : "Break's over — back to focus"
            activities.post(Banner(key: "timer", leading: .symbol(next == .focus ? "brain.head.profile" : "cup.and.saucer.fill",
                                                                  next.tint),
                                   title: title, body: "\(next.title) · \(Format.duration(state.currentDuration))",
                                   style: .success, duration: 6))
            Feedback.sound(finishedPhase == .focus ? "Hero" : "Glass", enabled: settings.prefs.soundEffects)
        }
    }

    private func updateActivity() {
        guard let c = countdown else {
            activities.remove(id: Self.activityID)
            return
        }
        let color = pomodoro?.phase.tint ?? .brandSky
        let symbol: String
        if let pomodoro { symbol = pomodoro.phase == .focus ? "brain.head.profile" : "cup.and.saucer.fill" } else { symbol = "timer" }
        activities.set(LiveActivity(id: Self.activityID, kind: .timer, leading: .symbol(symbol, .white),
                                    trailing: .countdown(end: c.isPaused ? nil : Date().addingTimeInterval(c.remaining()),
                                                         pausedRemaining: c.isPaused ? c.remaining() : nil, c.isPaused ? .islandSecondary : color),
                                    title: c.label, subtitle: c.isPaused ? "Paused" : nil, tab: .timer))
    }

    // MARK: Stopwatch

    var stopwatchRunning: Bool { stopwatchStart != nil }

    func stopwatchElapsed(at now: Date = Date()) -> TimeInterval {
        stopwatchAccumulated + (stopwatchStart.map { now.timeIntervalSince($0) } ?? 0)
    }

    func toggleStopwatch() {
        if let start = stopwatchStart {
            stopwatchAccumulated += Date().timeIntervalSince(start)
            stopwatchStart = nil
            activities.remove(id: Self.stopwatchActivityID)
        } else {
            stopwatchStart = Date()
            activities.set(LiveActivity(id: Self.stopwatchActivityID, kind: .timer,
                                        leading: .symbol("stopwatch", DockTab.timer.tint),
                                        trailing: .elapsed(since: Date().addingTimeInterval(-stopwatchAccumulated), DockTab.timer.tint),
                                        title: "Stopwatch", tab: .timer), priority: ActivityKind.timer.defaultPriority - 1)
        }
    }

    func lap() {
        guard stopwatchRunning else { return }
        let split = stopwatchElapsed()
        let previous = laps.first
        laps.insert(StopwatchLap(number: (previous?.number ?? 0) + 1, split: split,
                                 duration: split - (previous?.split ?? 0)), at: 0)
        if laps.count > 50 { laps.removeLast() }
    }

    func resetStopwatch() {
        stopwatchStart = nil
        stopwatchAccumulated = 0
        laps = []
        activities.remove(id: Self.stopwatchActivityID)
    }
}

/// One stopwatch lap: its own length plus the total time when it was taken.
struct StopwatchLap: Identifiable, Equatable {
    let number: Int
    /// Total stopwatch time when the lap was taken.
    let split: TimeInterval
    /// Time since the previous lap (or since the start, for lap 1).
    let duration: TimeInterval
    var id: Int { number }
}
