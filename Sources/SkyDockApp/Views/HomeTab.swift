import AppKit
import SwiftUI
import SkyDockKit

struct HomeTab: View {
    @ObservedObject var nowPlaying: NowPlayingService
    @ObservedObject var calendar: CalendarService
    @ObservedObject var battery: BatteryMonitor

    var body: some View {
        HStack(spacing: DS.Island.gutter) {
            MediaCard(nowPlaying: nowPlaying)
                .frame(maxWidth: .infinity)
            // Bounded so the media card can't squeeze the agenda into an unreadable column.
            UpNextCard(calendar: calendar, battery: battery)
                .frame(minWidth: 220, idealWidth: 250, maxWidth: 280)
        }
    }
}

// MARK: - Media

struct MediaCard: View {
    @ObservedObject var nowPlaying: NowPlayingService
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        Card {
            if let info = nowPlaying.info {
                player(info)
            } else {
                EmptyStateView(symbol: "music.note",
                               title: "Nothing playing",
                               message: "Play something in Music, Spotify, a browser or any media app.")
            }
        }
        // The artwork's color lights the glass from behind, like Now Playing on the Lock Screen.
        .background {
            if nowPlaying.info != nil {
                RadialGradient(colors: [tint.opacity(0.26), tint.opacity(0)], center: .leading, startRadius: 0, endRadius: 300)
                    .clipShape(RoundedRectangle.continuous(DS.Radius.card))
                    .allowsHitTesting(false)
            }
        }
    }

    private var tint: Color {
        settings.prefs.tintFromArtwork ? nowPlaying.tint : settings.accent
    }

    private func player(_ info: NowPlayingInfo) -> some View {
        HStack(alignment: .center, spacing: DS.Space.l - 2) {
            artwork(info)
            VStack(alignment: .leading, spacing: DS.Space.s - 2) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.islandPrimary)
                        .lineLimit(1)
                    Text([info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — "))
                        .font(.subheadline)
                        .foregroundStyle(Color.islandSecondary)
                        .lineLimit(1)
                }
                if info.hasTimeline {
                    Scrubber(info: info, tint: tint) { nowPlaying.seek(to: $0) }
                }
                HStack(spacing: DS.Space.m) {
                    Spacer(minLength: 0)
                    controlButton("backward.fill", size: 15, help: "Previous") { nowPlaying.send(.previous) }
                    controlButton(info.isPlaying ? "pause.fill" : "play.fill", size: 19, prominent: true,
                                  help: info.isPlaying ? "Pause" : "Play") {
                        nowPlaying.send(.togglePlayPause)
                    }
                    controlButton("forward.fill", size: 15, help: "Next") { nowPlaying.send(.next) }
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func artwork(_ info: NowPlayingInfo) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image = info.artwork {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [tint.opacity(0.5), tint.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "music.note").font(.largeTitle.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle.continuous(DS.Radius.row + 2))
            .overlay(RoundedRectangle.continuous(DS.Radius.row + 2).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: tint.opacity(0.35), radius: 10, y: 3)
            .scaleEffect(info.isPlaying ? 1 : 0.93)
            .animation(.spring(response: 0.4, dampingFraction: 0.7), value: info.isPlaying)

            if let icon = AppInfoCache.shared.icon(bundleID: info.bundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .offset(x: 6, y: 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { nowPlaying.openPlayerApp() }
        .help("Open \(AppInfoCache.shared.name(bundleID: info.bundleID) ?? "player")")
    }

    /// Transport controls on glass circles; play/pause rests on glass, the others rise on hover.
    private func controlButton(_ symbol: String, size: CGFloat, prominent: Bool = false, help: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Color.islandPrimary)
                .frame(width: size + (prominent ? 20 : 15), height: size + (prominent ? 20 : 15))
        }
        .buttonStyle(IslandButtonStyle(padding: 0, cornerRadius: DS.Radius.capsule, glassAtRest: prominent))
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Playback position with drag-to-seek. Ticks twice a second only while playing.
struct Scrubber: View {
    let info: NowPlayingInfo
    let tint: Color
    let onSeek: (TimeInterval) -> Void
    @State private var dragFraction: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: Date(), by: info.isPlaying ? 0.5 : 3600)) { context in
            let position = info.position(at: context.date)
            let fraction = dragFraction ?? (info.duration > 0 ? min(max(position / info.duration, 0), 1) : 0)
            VStack(spacing: 3) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.16))
                        Capsule().fill(tint).frame(width: max(4, geo.size.width * fraction))
                    }
                    .frame(height: hovering || dragFraction != nil ? 6 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                dragFraction = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                            }
                            .onEnded { value in
                                let f = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                                onSeek(f * info.duration)
                                dragFraction = nil
                            }
                    )
                }
                .frame(height: 10)
                HStack {
                    Text(Format.clock(fraction * info.duration))
                    Spacer()
                    Text("-" + Format.clock(max(0, info.duration - fraction * info.duration)))
                }
                .font(.system(.caption, design: .rounded).weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Color.islandTertiary)
            }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - Up next (calendar, reminders, battery glance)

struct UpNextCard: View {
    @ObservedObject var calendar: CalendarService
    @ObservedObject var battery: BatteryMonitor
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Date(), format: .dateTime.weekday(.wide))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(settings.accent)
                            .textCase(.uppercase)
                        Text(Date(), format: .dateTime.month(.abbreviated).day())
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.islandPrimary)
                    }
                    Spacer()
                    if let state = battery.state {
                        BatteryPill(state: state)
                    }
                }
                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !calendar.calendarAccess && calendar.calendarStatusKnown {
            VStack(alignment: .leading, spacing: 6) {
                Text("See your next meetings and join them with one click.")
                    .font(.subheadline)
                    .foregroundStyle(Color.islandSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                PillButton(title: "Connect Calendar", symbol: "calendar", tint: settings.accent, prominent: true) {
                    calendar.requestCalendarAccess()
                }
            }
            Spacer(minLength: 0)
        } else {
            let upcoming = Array(calendar.upcoming.prefix(3))
            if upcoming.isEmpty && calendar.reminders.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal").foregroundStyle(Color.success)
                    Text("Nothing else on the calendar").foregroundStyle(Color.islandSecondary)
                }
                .font(.subheadline)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(upcoming) { event in
                            EventRow(event: event, calendar: calendar)
                        }
                        ForEach(calendar.reminders.prefix(3)) { reminder in
                            ReminderRow(reminder: reminder) { calendar.complete(reminder) }
                        }
                    }
                }
                .scrollBounceDisabled()
            }
        }
    }
}

struct EventRow: View {
    let event: CalendarEvent
    let calendar: CalendarService
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        let now = Date()
        HStack(spacing: 8) {
            Capsule().fill(event.color).frame(width: 3.5, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.islandPrimary)
                    .lineLimit(1)
                Text(timeText(now: now))
                    .font(.caption)
                    .foregroundStyle(event.isHappening(at: now) ? settings.accent : Color.islandTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let meeting = event.meeting {
                PillButton(title: "Join", symbol: "video.fill", tint: .success, prominent: true) { calendar.join(event) }
                    .help("Join \(meeting.service.displayName)")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { calendar.open(event) }
    }

    /// Made once: a DateFormatter is expensive to create, and rows render often.
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    private func timeText(now: Date) -> String {
        let formatter = Self.formatter
        let range = "\(formatter.string(from: event.start)) – \(formatter.string(from: event.end))"
        if event.isHappening(at: now) { return "Now · ends \(Format.relative(from: now, to: event.end))" }
        if !Calendar.current.isDateInToday(event.start) { return "Tomorrow · \(range)" }
        if event.start.timeIntervalSince(now) < 3600 { return "\(Format.relative(from: now, to: event.start)) · \(range)" }
        return range
    }
}

struct ReminderRow: View {
    let reminder: ReminderItem
    let complete: () -> Void
    @State private var done = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { done = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { complete() }
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(reminder.color)
            }
            .buttonStyle(.plain)
            .help("Mark as completed")
            Text(reminder.title)
                .font(.subheadline)
                .foregroundStyle(done ? Color.islandTertiary : Color.islandPrimary)
                .strikethrough(done)
                .lineLimit(1)
            Spacer(minLength: 0)
            if reminder.isOverdue() {
                Text("Overdue").font(.caption.weight(.semibold)).foregroundStyle(Color.failure)
            }
        }
    }
}

struct BatteryPill: View {
    let state: BatteryState

    var body: some View {
        HStack(spacing: 4) {
            if state.isCharging {
                Image(systemName: "bolt.fill").font(.caption.weight(.bold)).foregroundStyle(Color.success)
            }
            Text(Format.percent(state.level))
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
            BatteryGlyph(level: state.level, color: color)
                .frame(width: 22, height: 10)
        }
        .foregroundStyle(Color.islandSecondary)
        .help(helpText)
    }

    private var color: Color {
        if state.isCharging || state.onAC { return .success }
        if state.lowPowerMode { return .warning }
        return state.level <= 0.2 ? .failure : .white
    }

    private var helpText: String {
        if state.isCharged { return "Fully charged" }
        if let minutes = state.minutesRemaining, minutes > 0 {
            return (state.isCharging ? "Full in " : "") + Format.duration(TimeInterval(minutes * 60)) + (state.isCharging ? "" : " remaining")
        }
        return state.isCharging ? "Charging" : "On battery"
    }
}

struct BatteryGlyph: View {
    let level: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.45), lineWidth: 1)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color)
                        .frame(width: max(1, (geo.size.width - 5) * CGFloat(min(max(level, 0), 1))))
                        .padding(1.5)
                }
                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.45)).frame(width: 1.5, height: geo.size.height * 0.4)
            }
        }
    }
}
