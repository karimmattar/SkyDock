import AppKit
import SwiftUI
import SkyDockKit

struct HomeTab: View {
    @ObservedObject var nowPlaying: NowPlayingService
    @ObservedObject var calendar: CalendarService
    @ObservedObject var battery: BatteryMonitor

    var body: some View {
        HStack(spacing: 12) {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Card(padding: 14) {
            if let info = nowPlaying.info {
                player(info)
            } else {
                EmptyStateView(symbol: "music.note",
                               title: "Nothing playing",
                               message: "Play something in Music, Spotify, a browser or any media app.")
            }
        }
    }

    /// The album artwork's color, or ink when there's no artwork.
    private var tint: Color { nowPlaying.tint }

    /// The artwork is as large as the card allows, and the title, timeline and controls line
    /// up with its top and bottom edges, so the card has no empty bands above and below.
    private func player(_ info: NowPlayingInfo) -> some View {
        GeometryReader { geo in
            let side = min(geo.size.height, geo.size.width * 0.4, 150)
            // The controls' gaps shrink with the column, so the row never grows wider than
            // the card (it would spill past the card's padding) at the smallest island size.
            let column = geo.size.width - side - 14
            let controlGap = max(4, min(18, (column - Self.controlsWidth) / 4))
            HStack(alignment: .center, spacing: 14) {
                artwork(info, side: side)
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.islandPrimary)
                            .lineLimit(2)
                            .layoutPriority(1)
                        Text([info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — "))
                            .font(.subheadline)
                            .foregroundStyle(Color.islandSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if info.hasTimeline {
                        Scrubber(info: info, tint: tint) { nowPlaying.seek(to: $0) }
                    }
                    HStack(spacing: controlGap) {
                        Spacer(minLength: 0)
                        controlButton("backward.fill", size: Self.skipSymbolSize, help: "Previous") { nowPlaying.send(.previous) }
                        controlButton(info.isPlaying ? "pause.fill" : "play.fill", size: Self.playSymbolSize,
                                      main: true, help: info.isPlaying ? "Pause" : "Play") {
                            nowPlaying.send(.togglePlayPause)
                        }
                        controlButton("forward.fill", size: Self.skipSymbolSize, help: "Next") { nowPlaying.send(.next) }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 2)
                }
                .frame(height: side)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
    }

    private static let skipSymbolSize: CGFloat = 14
    private static let playSymbolSize: CGFloat = 16
    /// What `controlButton` adds to its symbol's width: 14 pt of frame, and 2 pt of padding
    /// on each side.
    private static let controlChrome: CGFloat = 18
    /// The three playback buttons side by side, without gaps. (Named sizes, not one sum of
    /// literals: older Swift compilers time out working out the type of such a sum.)
    private static let controlsWidth: CGFloat = skipSymbolSize * 2 + playSymbolSize + controlChrome * 3

    private func artwork(_ info: NowPlayingInfo, side: CGFloat) -> some View {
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
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle.continuous(12))
            .overlay(RoundedRectangle.continuous(12).strokeBorder(Color.islandCardEdge, lineWidth: 1))
            .shadow(color: tint.opacity(0.28), radius: 12, y: 4)
            // Paused artwork shrinks a little; with Reduce Motion it stays put and dims instead.
            .scaleEffect(info.isPlaying || reduceMotion ? 1 : 0.93)
            .opacity(info.isPlaying || !reduceMotion ? 1 : 0.75)
            .animation(reduceMotion ? DS.Motion.content : .spring(response: 0.4, dampingFraction: 0.7), value: info.isPlaying)

            if let icon = NSWorkspace.shared.appIcon(bundleID: info.bundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 26, height: 26)
                    .offset(x: 6, y: 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { nowPlaying.openPlayerApp() }
        .help("Open \(NSWorkspace.shared.appName(bundleID: info.bundleID) ?? "player")")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open \(NSWorkspace.shared.appName(bundleID: info.bundleID) ?? "the player")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { nowPlaying.openPlayerApp() }
    }

    private func controlButton(_ symbol: String, size: CGFloat, main: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle((main ? IslandButtonStyle.Kind.primary : .plain).label)
                .frame(width: size + 14, height: size + 12)
        }
        .buttonStyle(IslandButtonStyle(padding: 2, cornerRadius: main ? 100 : 10, kind: main ? .primary : .plain))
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
                        Capsule().fill(Color.islandCardHover)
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
                // A full hit target tall (24 pt) for the pointer, while the layout keeps the
                // slim 10 pt row: the extra height overlaps the labels around it.
                .frame(height: DS.Size.minHitTarget)
                .padding(.vertical, -(DS.Size.minHitTarget - 10) / 2)
                HStack {
                    Text(Format.clock(fraction * info.duration))
                    Spacer()
                    Text("-" + Format.clock(max(0, info.duration - fraction * info.duration)))
                }
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Color.islandTertiary)
            }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        // A slider for VoiceOver: it reads the position and moves 10 seconds a step.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(Format.clock(info.position(at: Date()))) of \(Format.clock(info.duration))")
        .accessibilityAdjustableAction { direction in
            guard info.duration > 0 else { return }
            let step: TimeInterval = direction == .increment ? 10 : -10
            onSeek(min(max(info.position(at: Date()) + step, 0), info.duration))
        }
    }
}

// MARK: - Up next (calendar, reminders, battery glance)

struct UpNextCard: View {
    @ObservedObject var calendar: CalendarService
    @ObservedObject var battery: BatteryMonitor

    var body: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Date(), format: .dateTime.weekday(.wide))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.islandSecondary)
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
                // Once turned down, macOS doesn't ask again: send people to the switch instead.
                let denied = calendar.calendarDenied
                Text(denied ? "Calendar access is off. Switch SkyDock on in System Settings to see your next meetings."
                            : "See your next meetings and join them with one click.")
                    .font(.subheadline)
                    .foregroundStyle(Color.islandSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                PillButton(title: denied ? "Open System Settings" : "Connect Calendar", symbol: "calendar",
                           kind: .primary) {
                    if denied {
                        if let url = PermissionKind.calendar.settingsURL { NSWorkspace.shared.open(url) }
                    } else {
                        calendar.requestCalendarAccess()
                    }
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

    var body: some View {
        let now = Date()
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(event.color).frame(width: 3, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.islandPrimary)
                    .lineLimit(1)
                Text(timeText(now: now))
                    .font(.caption)
                    .foregroundStyle(event.isHappening(at: now) ? Color.brandSky : .islandTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let meeting = event.meeting {
                PillButton(title: "Join", symbol: "video.fill", kind: .primary) { calendar.join(event) }
                    .help("Join \(meeting.service.displayName)")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { calendar.open(event) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens it in Calendar")
        .accessibilityAction { calendar.open(event) }
        .accessibilityAction(named: "Join") { if event.meeting != nil { calendar.join(event) } }
    }

    /// Made once: building a DateFormatter loads locale data, and this runs in `body`.
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    private func timeText(now: Date) -> String {
        let formatter = Self.timeFormatter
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
                    .frame(minWidth: DS.Size.minHitTarget, minHeight: DS.Size.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Mark as completed")
            .accessibilityLabel("Complete \(reminder.title)")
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
                .font(.subheadline.weight(.medium))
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
                    RoundedRectangle(cornerRadius: 3).stroke(Color.islandTertiary, lineWidth: 1)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color)
                        .frame(width: max(1, (geo.size.width - 5) * CGFloat(min(max(level, 0), 1))))
                        .padding(1.5)
                }
                RoundedRectangle(cornerRadius: 1).fill(Color.islandTertiary).frame(width: 1.5, height: geo.size.height * 0.4)
            }
        }
    }
}
