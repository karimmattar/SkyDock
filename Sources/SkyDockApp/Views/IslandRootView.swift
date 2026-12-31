import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

/// Root of each island window: draws the notch-shaped surface and the content for the
/// current mode (idle, compact live activity, banner, or the expanded dock).
struct IslandRootView: View {
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var activities: ActivityCenter
    @EnvironmentObject var dock: DockController
    @EnvironmentObject var services: AppServices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = model.islandSize
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                content
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Color.islandBackground)
            // Flatten before clipping: clipped straight to the island's curved outline, some
            // SF Symbols lose their color and draw white (Dev, Agents, Timer, System and Notes
            // tab icons, for example). As one layer they keep it; the island is small, so the
            // extra pass costs next to nothing.
            .compositingGroup()
            .clipShape(NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius))
            .overlay(dropHighlight)
            .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: 2)
            .opacity(model.mode == .hidden ? 0 : 1)
            .onDrop(of: [UTType.fileURL], isTargeted: $model.isDropTargeted, perform: handleDrop)
            Spacer(minLength: 0)
        }
        .frame(width: model.windowSize.width, height: model.windowSize.height, alignment: .top)
        .animation(settings.animation, value: model.mode)
        .animation(settings.animation, value: size)
        .animation(settings.animation, value: dock.selectedTab)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch model.mode {
        case .hidden, .idle:
            Color.clear
        case .peek:
            PeekView(model: model)
                .transition(.opacity)
        case .compact:
            if let activity = activities.current {
                CompactActivityView(model: model, activity: activity, extraCount: activities.others.count)
                    .transition(DS.Motion.appear(scale: 0.92, reduceMotion: reduceMotion))
                    .id(activity.id)
            }
        case .banner:
            if let banner = activities.banner {
                BannerView(model: model, banner: banner)
                    .transition(DS.Motion.appear(scale: 0.94, reduceMotion: reduceMotion))
                    .id(banner.id)
            }
        case .approval:
            if let prompt = activities.approval {
                ApprovalCardView(model: model, prompt: prompt, hub: services.hub)
                    .transition(DS.Motion.appear(scale: 0.94, reduceMotion: reduceMotion))
                    .id(prompt.request.id)
            }
        case .expanded:
            ExpandedIslandView(model: model)
                .transition(DS.Motion.appear(scale: 0.96, reduceMotion: reduceMotion))
        }
    }

    /// The open island and banners get a tight shadow along their edge: enough to lift them
    /// off a light wallpaper, without the wide dark halo a floating window's shadow leaves on
    /// a dark one. A live activity can instead glow softly in its own color.
    private var shadow: (color: Color, radius: CGFloat) {
        switch model.mode {
        case .expanded, .banner:
            return (settings.prefs.showShadow ? Color.black.opacity(0.35) : .clear, 5)
        case .approval:
            return (Color.warning.opacity(0.35), 10)
        case .compact:
            return (activities.current?.glow?.opacity(0.55) ?? .clear, 10)
        default:
            return (.clear, 0)
        }
    }

    @ViewBuilder
    private var dropHighlight: some View {
        if model.isDropTargeted {
            NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius)
                .stroke(Color.brandSky, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .allowsHitTesting(false)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in fileProviders {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard !urls.isEmpty else { return }
            // On the Agents tab, dropped files start a chat with them attached.
            if settings.prefs.agentHubEnabled, dock.isExpanded, dock.selectedTab == .agents {
                dock.isFileDragActive = false
                services.hub.compose(with: urls)
                return
            }
            services.shelf.add(urls)
            dock.isFileDragActive = false
            if !dock.isExpanded { dock.expand(tab: .shelf, screen: model.displayID) } else { dock.select(.shelf) }
        }
        return true
    }
}

// MARK: - Peek

/// Hover feedback while collapsed: a slightly larger island with a hint of what's inside.
struct PeekView: View {
    @ObservedObject var model: NotchViewModel

    var body: some View {
        HStack {
            Image(systemName: "chevron.compact.down")
                .font(.headline)
                .foregroundStyle(Color.islandTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 2)
        .opacity(model.geometry.hasHardwareNotch ? 0 : 1)
    }
}

// MARK: - Compact live activity

struct CompactActivityView: View {
    @ObservedObject var model: NotchViewModel
    let activity: LiveActivity
    let extraCount: Int

    var body: some View {
        let height = model.notchHeight
        let ear = activity.earWidth ?? NotchViewModel.earWidth
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Padding goes inside the ear width: the island reserves exactly `earWidth` per side.
                ActivityLeadingView(leading: activity.leading, size: min(22, height - 10))
                    .padding(.leading, 12)
                    .frame(width: ear, alignment: .leading)
                Spacer(minLength: model.geometry.hasHardwareNotch ? model.notchWidth : 0)
                HStack(spacing: 4) {
                    if extraCount > 0 {
                        Circle().fill(Color.islandTertiary).frame(width: 4, height: 4)
                    }
                    ActivityTrailingView(trailing: activity.trailing, size: min(22, height - 10))
                }
                .padding(.trailing, 12)
                .frame(width: ear, alignment: .trailing)
            }
            .frame(height: height)

            if model.isHovering, let title = activity.title {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.islandPrimary)
                    if let subtitle = activity.subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(Color.islandSecondary)
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: NotchViewModel.detailRowHeight - 4)
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([activity.kind.title, activity.title, activity.subtitle].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - Banner

struct BannerView: View {
    @ObservedObject var model: NotchViewModel
    let banner: Banner
    @EnvironmentObject var activities: ActivityCenter
    @EnvironmentObject var dock: DockController

    var body: some View {
        let tint = Color.style(banner.style)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ActivityLeadingView(leading: banner.leading, size: min(20, model.notchHeight - 10))
                    .padding(.leading, 16)
                Spacer(minLength: 0)
                PulsingDot(color: tint).frame(width: 6, height: 6).padding(.trailing, 18)
            }
            .frame(height: model.notchHeight)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.islandPrimary)
                        .lineLimit(1)
                    if let body = banner.body, !body.isEmpty {
                        Text(body)
                            .font(.subheadline)
                            .foregroundStyle(Color.islandSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                if let title = banner.actionTitle, let action = banner.action {
                    PillButton(title: title, kind: .primary) { activities.perform(action) }
                }
                IconButton(symbol: "xmark", size: 10, tint: .islandTertiary, help: "Dismiss") {
                    activities.dismissBanner()
                }
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let action = banner.action, banner.actionTitle == nil {
                activities.perform(action)
            } else {
                activities.dismissBanner()
                dock.expand(screen: model.displayID)
            }
        }
        .onHover { activities.holdBanner($0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(banner.title). \(banner.body ?? "")")
        // Clicking the banner opens what it's about (or the island); so does VoiceOver's press.
        .accessibilityAction {
            if let action = banner.action, banner.actionTitle == nil {
                activities.perform(action)
            } else {
                activities.dismissBanner()
                dock.expand(screen: model.displayID)
            }
        }
    }
}

// MARK: - Expanded dock

struct ExpandedIslandView: View {
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var dock: DockController
    @EnvironmentObject var services: AppServices

    var body: some View {
        VStack(spacing: 0) {
            DockHeader(model: model, hub: services.hub, timers: services.timers, shelf: services.shelf)
                .frame(height: DockBarMetrics.rowHeight(notchHeight: model.notchHeight))
            // The same space on the sides and the bottom, measured from the island's body
            // (inside the ears), so card corners sit concentric with the island's.
            tabContent
                .padding(.horizontal, model.topRadius + NotchViewModel.contentInset)
                .padding(.top, 8)
                .padding(.bottom, NotchViewModel.contentInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        Group {
            switch dock.selectedTab {
            case .home: HomeTab(nowPlaying: services.nowPlaying, calendar: services.calendar, battery: services.battery)
            case .shelf: ShelfTab(shelf: services.shelf, model: model)
            case .clipboard: ClipboardTab(clipboard: services.clipboard)
            case .dev: DevTab(ports: services.ports, ssh: services.ssh, awake: services.awake)
            case .agents: AgentsTab(agents: services.agents, usage: services.usage, hub: services.hub,
                                    openAgentSettings: { [weak services] in services?.openSettings(.agentHub) })
            case .timer: TimerTab(timers: services.timers)
            case .system: SystemTab(system: services.system, battery: services.battery)
            case .actions: ActionsTab(quickActions: services.quickActions)
            case .notes: NotesTab(notes: services.notes)
            case .mirror: MirrorTab(camera: services.camera)
            }
        }
        .id(dock.selectedTab)
        .transition(.opacity)
    }
}

/// Tab bar living in the "ears" on both sides of the camera housing.
struct DockHeader: View {
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var dock: DockController
    @ObservedObject var hub: AgentHub
    @ObservedObject var timers: TimerService
    @ObservedObject var shelf: ShelfStore
    @Namespace private var selection

    var body: some View {
        let tabs = settings.prefs.visibleTabs
        let width = model.islandSize.width
        let gap = model.cameraGap
        // Lines the first and last button up with the cards' edges below.
        let edge = model.topRadius + NotchViewModel.contentInset
        let side = max(0, (width - gap) / 2 - edge)
        // With a camera in the middle, split the row evenly. The right side ends with the
        // divider and Pin, each one button wide, so with the usual ten tabs both sides hold six
        // slots and sit the same distance from the camera. Each button is then as large as
        // the fuller side allows.
        let leftCount = gap > 0 ? DockBarMetrics.leftTabCount(of: tabs.count) : tabs.count
        let leftTabs = Array(tabs.prefix(leftCount))
        let rightTabs = Array(tabs.dropFirst(leftCount))
        let rightSlots = DockBarMetrics.rightSlots(tabs: rightTabs.count)
        let rowHeight = DockBarMetrics.rowHeight(notchHeight: model.notchHeight)
        var diameter = min(DockBarMetrics.maxDiameter, rowHeight - 2)
        if gap > 0 {
            diameter = min(diameter,
                           DockBarMetrics.diameter(fitting: leftTabs.count, in: side),
                           DockBarMetrics.diameter(fitting: rightSlots, in: side))
        }
        let metrics = DockBarMetrics(diameter: diameter)

        return HStack(spacing: 0) {
            HStack(spacing: DockBarMetrics.gap) {
                ForEach(leftTabs, id: \.self) { tab in tabButton(tab, metrics: metrics) }
            }
            .frame(width: gap > 0 ? side : nil, alignment: .leading)
            .padding(.leading, edge)

            if gap > 0 {
                Spacer(minLength: gap)
            } else {
                Spacer(minLength: 8)
            }

            HStack(spacing: DockBarMetrics.gap) {
                ForEach(rightTabs, id: \.self) { tab in tabButton(tab, metrics: metrics) }
                if !rightTabs.isEmpty {
                    // A hairline in a button-wide slot sets Pin apart from the tabs.
                    Capsule().fill(Color.islandSeparator)
                        .frame(width: 1, height: metrics.diameter * 0.5)
                        .frame(width: metrics.diameter)
                }
                pinButton(metrics: metrics)
            }
            .frame(width: gap > 0 ? side : nil, alignment: .trailing)
            .padding(.trailing, edge)
        }
        .frame(maxWidth: .infinity)
    }

    private func tabButton(_ tab: DockTab, metrics: DockBarMetrics) -> some View {
        DockTabButton(tab: tab, metrics: metrics, selected: dock.selectedTab == tab, badge: badge(for: tab),
                      selection: selection) {
            dock.select(tab)
        }
    }

    /// Keeps the island open when the pointer leaves. It's a control rather than a place, so it
    /// sits past a divider and only its pin fills in. (Settings opens from the menu bar icon, the Command
    /// Bar, or ⌘, while the island is open.)
    private func pinButton(metrics: DockBarMetrics) -> some View {
        IconButton(symbol: dock.isPinned ? "pin.fill" : "pin", size: metrics.symbolSize,
                   tint: dock.isPinned ? .brandSky : .islandSecondary,
                   help: dock.isPinned ? "Unpin (island closes when the pointer leaves)" : "Pin open",
                   cornerRadius: metrics.radius) {
            dock.isPinned.toggle()
        }
        .frame(width: metrics.diameter, height: metrics.diameter)
    }

    /// Small attention marks on tab icons (agents waiting or running, timer running, shelf
    /// not empty).
    private func badge(for tab: DockTab) -> TabBadge? {
        switch tab {
        case .agents:
            let waiting = hub.waitingCount, running = hub.runningCount
            if waiting > 0 {
                return TabBadge(color: .warning, urgent: true,
                                description: waiting == 1 ? "1 agent needs you" : "\(waiting) agents need you")
            }
            if running > 0 {
                return TabBadge(color: .brandSky, urgent: false,
                                description: running == 1 ? "1 agent working" : "\(running) agents working")
            }
            return nil
        case .timer:
            guard timers.countdown != nil || timers.stopwatchRunning else { return nil }
            return TabBadge(color: .brandSky, urgent: false,
                            description: timers.countdown != nil ? "Timer running" : "Stopwatch running")
        case .shelf:
            let count = shelf.items.count
            guard count > 0 else { return nil }
            return TabBadge(color: .islandTertiary, urgent: false,
                            description: count == 1 ? "1 item" : "\(count) items")
        default:
            return nil
        }
    }
}

/// Sizes for the dock's tab bar, worked out from the room beside the camera.
///
/// Each tab is a 27 pt square with soft corners and a 12 pt icon. Where the island is too narrow
/// for that (the Compact size on a Mac with a notch), buttons and icons shrink together so every
/// tab still fits.
struct DockBarMetrics {
    let diameter: CGFloat

    static let maxDiameter: CGFloat = 27
    /// Space between buttons.
    static let gap: CGFloat = 6

    var radius: CGFloat { diameter * 0.31 }
    var symbolSize: CGFloat { min(12, diameter * 0.44) }
    var symbolFont: Font { .system(size: symbolSize, weight: .medium) }

    /// The tab bar's row: the notch's height, so the tabs sit beside the camera, but never
    /// shorter than 34 pt. Without a notch the menu bar is only about 24 pt tall, and the
    /// buttons would shrink with it.
    static func rowHeight(notchHeight: CGFloat) -> CGFloat { max(notchHeight, 34) }

    /// Slots on the right of the camera: its tabs and Pin, plus the divider when there are tabs.
    static func rightSlots(tabs: Int) -> Int { tabs + (tabs > 0 ? 2 : 1) }

    /// How many of `count` tabs go left of the camera so both sides hold as close to the same
    /// number of slots as possible (on a tie, the left gets the extra one). Three tabs split
    /// two and one, not three and none, so Pin doesn't sit alone.
    static func leftTabCount(of count: Int) -> Int {
        var best = count
        for left in stride(from: count, through: 0, by: -1)
            where abs(left - rightSlots(tabs: count - left)) < abs(best - rightSlots(tabs: count - best)) {
            best = left
        }
        return best
    }

    /// The largest button that fits `count` buttons and the gaps between them in `room`.
    static func diameter(fitting count: Int, in room: CGFloat) -> CGFloat {
        guard count > 0 else { return maxDiameter }
        return (room - gap * CGFloat(count - 1)) / CGFloat(count)
    }
}

/// One tab in the dock header: a quiet outline icon. The selected tab sits on a solid near-white
/// chip with its icon filled in dark, and the chip slides between tabs
/// (`matchedGeometryEffect`), so where you are is the brightest thing in the row.
///
/// A badge sits on the button's corner with a black ring, so it stays separate from the
/// button: a dot, or an exclamation mark when something needs you, so the two differ by
/// shape as well as color.
private struct DockTabButton: View {
    let tab: DockTab
    let metrics: DockBarMetrics
    let selected: Bool
    let badge: TabBadge?
    let selection: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                let shape = RoundedRectangle.continuous(metrics.radius)
                if selected {
                    // With Reduce Motion the chip fades in on the new tab instead of sliding.
                    if reduceMotion {
                        shape.fill(Color.white.opacity(0.94))
                    } else {
                        shape.fill(Color.white.opacity(0.94))
                            .matchedGeometryEffect(id: "selected-tab", in: selection)
                    }
                } else {
                    shape.fill(hovering ? Color.islandFill : .clear)
                }
                Image(systemName: tab.symbolName)
                    .symbolVariant(selected ? .fill : .none)
                    .font(metrics.symbolFont)
                    .foregroundStyle(selected ? IslandButtonStyle.Kind.primary.label
                                     : hovering ? Color.islandPrimary : .islandSecondary)
            }
            .frame(width: metrics.diameter, height: metrics.diameter)
            .overlay(alignment: .topTrailing) {
                if let badge {
                    // Without the white chip behind it, the badge moves in to sit on the icon.
                    let inset: CGFloat = selected ? 0 : 3
                    Group {
                        if badge.urgent {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 10, weight: .bold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.islandBackground, badge.color)
                        } else {
                            Circle().fill(badge.color).frame(width: 7, height: 7)
                        }
                    }
                    .background(Circle().fill(Color.islandBackground).padding(-1.5))
                    .offset(x: (badge.urgent ? 2 : 1) - inset, y: (badge.urgent ? -2 : -1) + inset)
                }
            }
            .contentShape(RoundedRectangle.continuous(metrics.radius))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(DS.Motion.hover, value: hovering)
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityValue(badge?.description ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// What a tab's badge says: its color, whether it's drawn as "needs you", and the words
/// VoiceOver reads for it.
struct TabBadge: Equatable {
    let color: Color
    let urgent: Bool
    let description: String
}
