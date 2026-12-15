import AppKit
import SwiftUI
import SkyDockKit

/// Countdown timers, Pomodoro and a stopwatch.
struct TimerTab: View {
    @ObservedObject var timers: TimerService
    @EnvironmentObject var settings: SettingsStore
    @State private var custom = ""
    @State private var customError = false

    var body: some View {
        HStack(spacing: 12) {
            Card(padding: 12) {
                if let countdown = timers.countdown {
                    running(countdown)
                } else {
                    picker
                }
            }
            .frame(maxWidth: .infinity)
            StopwatchCard(timers: timers).frame(width: 196)
        }
    }

    // MARK: Running countdown

    private func running(_ countdown: Countdown) -> some View {
        TimelineView(.periodic(from: Date(), by: countdown.isPaused ? 3600 : 1)) { context in
            let remaining = countdown.remaining(at: context.date)
            HStack(spacing: 18) {
                ZStack {
                    ProgressRing(value: 1 - countdown.progress(at: context.date), color: ringColor, lineWidth: 7)
                    VStack(spacing: 0) {
                        Text(Format.clock(remaining))
                            .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.islandPrimary)
                        if countdown.isPaused {
                            Text("PAUSED").font(.caption.weight(.bold)).foregroundStyle(Color.warning)
                        }
                    }
                }
                .frame(width: 128, height: 128)

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(countdown.label)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.islandPrimary)
                            .lineLimit(1)
                        if let pomodoro = timers.pomodoro {
                            Text("Session \(pomodoro.completedFocusSessions + (pomodoro.phase == .focus ? 1 : 0)) · ends \(endText(remaining, paused: countdown.isPaused))")
                                .font(.subheadline)
                                .foregroundStyle(Color.islandSecondary)
                        } else {
                            Text("Ends \(endText(remaining, paused: countdown.isPaused))")
                                .font(.subheadline)
                                .foregroundStyle(Color.islandSecondary)
                        }
                    }
                    HStack(spacing: 6) {
                        PillButton(title: countdown.isPaused ? "Resume" : "Pause",
                                   symbol: countdown.isPaused ? "play.fill" : "pause.fill",
                                   tint: DockTab.timer.tint, prominent: true) { timers.togglePause() }
                        PillButton(title: "+1 min") { timers.add(minutes: 1) }
                        PillButton(title: "+5 min") { timers.add(minutes: 5) }
                    }
                    HStack(spacing: 6) {
                        if timers.isPomodoro {
                            PillButton(title: "Skip", symbol: "forward.end.fill") { timers.skipPhase() }
                        }
                        PillButton(title: "Stop", symbol: "stop.fill", tint: .failure, prominent: true) { timers.stop() }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var ringColor: Color {
        guard let pomodoro = timers.pomodoro else { return DockTab.timer.tint }
        return pomodoro.phase.tint
    }

    private func endText(_ remaining: TimeInterval, paused: Bool) -> String {
        if paused { return "when resumed" }
        return Date().addingTimeInterval(remaining).formatted(date: .omitted, time: .shortened)
    }

    // MARK: Picker

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: "Timer", symbol: "timer")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(settings.prefs.timerPresets.prefix(8), id: \.self) { minutes in
                    Button {
                        timers.start(seconds: TimeInterval(minutes * 60), label: nil)
                    } label: {
                        VStack(spacing: 0) {
                            Text(minutes >= 60 && minutes % 60 == 0 ? "\(minutes / 60)" : "\(minutes)")
                                .font(.system(.title2, design: .rounded).weight(.semibold))
                            Text(minutes >= 60 && minutes % 60 == 0 ? (minutes == 60 ? "hour" : "hours") : "min")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.islandTertiary)
                        }
                        .foregroundStyle(Color.islandPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "keyboard").font(.caption).foregroundStyle(Color.islandTertiary)
                    TextField("Custom: 90s, 12m, 1h30m", text: $custom)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .onSubmit(startCustom)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(customError ? 0.14 : 0.08)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(customError ? Color.failure : .clear, lineWidth: 1))
                PillButton(title: "Start", tint: DockTab.timer.tint, prominent: true, action: startCustom)
                PillButton(title: "Pomodoro", symbol: "leaf.fill", tint: DockTab.timer.tint, prominent: true) { timers.startPomodoro() }
                    .help("\(Int(settings.prefs.pomodoro.focusMinutes)) min focus, \(Int(settings.prefs.pomodoro.shortBreakMinutes)) min break")
            }
        }
    }

    private func startCustom() {
        guard let seconds = DurationParser.seconds(from: custom), seconds > 0, seconds <= 24 * 3600 else {
            customError = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { customError = false }
            return
        }
        timers.start(seconds: seconds, label: nil)
        custom = ""
    }
}

struct StopwatchCard: View {
    @ObservedObject var timers: TimerService

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "Stopwatch", symbol: "stopwatch")
                // Without laps the clock and its buttons sit in the middle of the card.
                if timers.laps.isEmpty { Spacer(minLength: 0) }
                TimelineView(.periodic(from: Date(), by: timers.stopwatchRunning ? 0.1 : 3600)) { context in
                    Text(stopwatchText(timers.stopwatchElapsed(at: context.date)))
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.islandPrimary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                HStack(spacing: 6) {
                    PillButton(title: timers.stopwatchRunning ? "Pause" : "Start",
                               symbol: timers.stopwatchRunning ? "pause.fill" : "play.fill",
                               tint: DockTab.timer.tint, prominent: true) { timers.toggleStopwatch() }
                    if timers.stopwatchRunning {
                        PillButton(title: "Lap") { timers.lap() }
                    } else if timers.stopwatchElapsed() > 0 {
                        PillButton(title: "Reset") { timers.resetStopwatch() }
                    }
                }
                .frame(maxWidth: .infinity)
                if timers.laps.isEmpty {
                    Spacer(minLength: 0)
                } else {
                    lapList
                }
            }
        }
    }

    private var lapList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 2) {
                ForEach(timers.laps) { lap in
                    HStack {
                        Text("Lap \(lap.number)").foregroundStyle(Color.islandTertiary)
                        Spacer()
                        Text(stopwatchText(lap.duration)).monospacedDigit().foregroundStyle(Color.islandSecondary)
                            .help("Total \(stopwatchText(lap.split))")
                    }
                    .font(.caption)
                }
            }
        }
        .scrollBounceDisabled()
    }

    private func stopwatchText(_ seconds: TimeInterval) -> String {
        let tenths = Int((seconds * 10).rounded(.down)) % 10
        return "\(Format.clock(seconds)).\(tenths)"
    }
}
