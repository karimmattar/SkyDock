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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let size = model.islandSize
        let shape = NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // The surface and its shadow are a layer of their own: content that changes every
                // second (a countdown, the scrubber) then never makes the shadow redraw.
                IslandSurface(topRadius: model.topRadius, bottomRadius: model.bottomRadius,
                              notchHeight: model.notchHeight, glass: usesGlass, shadow: shadow)
                content
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .clipShape(shape)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .overlay(dropHighlight)
            .opacity(model.mode == .hidden ? 0 : 1)
            .onDrop(of: [UTType.fileURL], isTargeted: $model.isDropTargeted, perform: handleDrop)
            Spacer(minLength: 0)
        }
        .frame(width: model.windowSize.width, height: model.windowSize.height, alignment: .top)
        .animation(settings.animation, value: model.mode)
        .animation(settings.animation, value: size)
        // A short ease instead of the island's spring: a spring keeps drawing frames until it
        // settles, and a tab change resizes nothing.
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : DS.Motion.tab, value: dock.selectedTab)
        .environment(\.colorScheme, .dark)
    }

    /// Glass for the states that reach below the notch. Compact activities stay black so they
    /// read as part of the camera housing. Reduce Transparency and Increase Contrast get black.
    private var usesGlass: Bool {
        guard settings.prefs.islandMaterial == .glass, !reduceTransparency, contrast != .increased else { return false }
        return model.mode == .expanded || model.mode == .banner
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
        case .expanded:
            // Laid out once at the final size and revealed as the island grows, instead of
            // being laid out again at every frame of the opening animation.
            let expanded = model.expandedSize
            ExpandedIslandView(model: model)
                .frame(width: expanded.width, height: expanded.height, alignment: .top)
                .transition(DS.Motion.appear(scale: 0.96, reduceMotion: reduceMotion))
        }
    }

    private var shadow: IslandSurface.Shadow? {
        switch model.mode {
        case .expanded, .banner:
            guard settings.prefs.showShadow else { return nil }
            return IslandSurface.Shadow(color: Color.black.opacity(usesGlass ? 0.4 : 0.55),
                                        radius: model.mode == .expanded ? 18 : 12, y: model.mode == .expanded ? 8 : 4)
        case .compact:
            return activities.current?.glow.map { IslandSurface.Shadow(color: $0.opacity(0.55), radius: 10, y: 2) }
        default:
            return nil
        }
    }

    @ViewBuilder
    private var dropHighlight: some View {
        if model.isDropTargeted {
            NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius)
                .stroke(settings.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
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
            services.shelf.add(urls)
            dock.isFileDragActive = false
            if !dock.isExpanded { dock.expand(tab: .shelf, screen: model.displayID) } else { dock.select(.shelf) }
        }
        return true
    }
}

// MARK: - Surface

/// What the island is made of: solid black, or (expanded and banners) Liquid Glass that blurs
/// the desktop behind it and fades into solid black at the notch, so the camera housing still
/// disappears into it. Drawn behind the content, with its own shadow.
struct IslandSurface: View {
    struct Shadow: Equatable {
        var color: Color
        var radius: CGFloat
        var y: CGFloat
    }

    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let notchHeight: CGFloat
    let glass: Bool
    let shadow: Shadow?

    var body: some View {
        let shape = NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
        ZStack(alignment: .top) {
            if let shadow {
                // Only the shadow outside the island: under glass, a filled shadow shape would
                // show through and turn the glass black.
                shape.fill(Color.black)
                    .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
                    .mask(OutsideShape(shape: shape).fill(style: FillStyle(eoFill: true)))
                    .allowsHitTesting(false)
            }
            if glass {
                ZStack(alignment: .top) {
                    IslandBlurView(topRadius: topRadius, bottomRadius: bottomRadius)
                    VStack(spacing: 0) {
                        Color.black.frame(height: notchHeight)
                        LinearGradient(colors: [.black, .black.opacity(DS.Glass.islandDimming)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: DS.Glass.notchFade)
                        Color.black.opacity(DS.Glass.islandDimming)
                    }
                    // The rim: light caught along the glass's lower edge, none at the notch.
                    shape.stroke(LinearGradient(stops: [.init(color: .white.opacity(0), location: 0),
                                                        .init(color: .white.opacity(0), location: 0.3),
                                                        .init(color: .white.opacity(0.2), location: 1)],
                                                startPoint: .top, endPoint: .bottom),
                                 lineWidth: 1)
                }
                .clipShape(shape)
                .transition(.opacity)
            } else {
                shape.fill(Color.islandBackground)
            }
        }
    }
}

/// The area around `shape` (out to `outset`) without the shape itself, filled even-odd: the
/// part of a shadow that may show. One path, so it masks the same way everywhere.
private struct OutsideShape<S: Shape>: Shape {
    var shape: S
    var outset: CGFloat = 80

    var animatableData: S.AnimatableData {
        get { shape.animatableData }
        set { shape.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -outset, dy: -outset))
        path.addPath(shape.path(in: rect))
        return path
    }
}

// MARK: - Peek

/// Hover feedback while collapsed: a slightly larger island with a hint of what's inside.
struct PeekView: View {
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var settings: SettingsStore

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
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Padding goes inside the ear width: the island reserves exactly `earWidth` per side.
                ActivityLeadingView(leading: activity.leading, size: min(22, height - 10))
                    .padding(.leading, 12)
                    .frame(width: NotchViewModel.earWidth, alignment: .leading)
                Spacer(minLength: model.geometry.hasHardwareNotch ? model.notchWidth : 0)
                HStack(spacing: 4) {
                    if extraCount > 0 {
                        Circle().fill(Color.islandTertiary).frame(width: 4, height: 4)
                    }
                    ActivityTrailingView(trailing: activity.trailing, size: min(22, height - 10))
                }
                .padding(.trailing, 12)
                .frame(width: NotchViewModel.earWidth, alignment: .trailing)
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
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var dock: DockController

    var body: some View {
        let tint = Color.style(banner.style, accent: settings.accent)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ActivityLeadingView(leading: banner.leading, size: min(20, model.notchHeight - 10))
                    .padding(.leading, 16)
                Spacer(minLength: 0)
                Circle().fill(tint).frame(width: 7, height: 7).padding(.trailing, 18)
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
                    PillButton(title: title, tint: tint, prominent: true) { activities.perform(action) }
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
    }
}

// MARK: - Expanded dock

struct ExpandedIslandView: View {
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var dock: DockController
    @EnvironmentObject var services: AppServices

    var body: some View {
        VStack(spacing: 0) {
            DockHeader(model: model, agents: services.agents, timers: services.timers, shelf: services.shelf)
                .frame(height: model.notchHeight)
            tabContent
                .padding(.horizontal, DS.Island.inset)
                .padding(.top, DS.Space.s)
                .padding(.bottom, DS.Island.inset)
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
            case .agents: AgentsTab(agents: services.agents)
            case .timer: TimerTab(timers: services.timers)
            case .system: SystemTab(system: services.system, battery: services.battery)
            case .actions: ActionsTab(quickActions: services.quickActions)
            case .notes: NotesTab(notes: services.notes)
            case .mirror: MirrorTab(camera: services.camera)
            }
        }
        .id(dock.selectedTab)
        // Tab content switches at once, as in macOS's own tab views; only the selected tab's
        // glass slides. Cross-fading two whole tabs drew both on every frame of the fade.
        .transition(.identity)
    }
}

/// Tab bar living in the "ears" on both sides of the camera housing.
struct DockHeader: View {
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var dock: DockController
    @EnvironmentObject var services: AppServices
    @ObservedObject var agents: AgentService
    @ObservedObject var timers: TimerService
    @ObservedObject var shelf: ShelfStore
    @Namespace private var selection

    /// Space between the island's edge and the outermost tab: the island's top corners curve in.
    private static let edgeInset: CGFloat = 18

    var body: some View {
        let tabs = settings.prefs.visibleTabs
        let width = model.expandedSize.width
        let gap = model.cameraGap
        let side = max(0, (width - gap) / 2 - Self.edgeInset)
        let leftCount = gap > 0 ? Int((Double(tabs.count) / 2).rounded(.up)) : tabs.count
        let leftTabs = Array(tabs.prefix(leftCount))
        let rightTabs = Array(tabs.dropFirst(leftCount))
        let controls = 2
        let maxPerSide = max(leftTabs.count, rightTabs.count + controls)
        let iconWidth = gap > 0 ? min(32, side / CGFloat(max(maxPerSide, 1))) : 32

        HStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(leftTabs, id: \.self) { tab in tabButton(tab, width: iconWidth) }
            }
            .frame(width: gap > 0 ? side : nil, alignment: .leading)
            .padding(.leading, Self.edgeInset)

            if gap > 0 {
                Spacer(minLength: gap)
            } else {
                Spacer(minLength: DS.Space.s)
            }

            HStack(spacing: 0) {
                ForEach(rightTabs, id: \.self) { tab in tabButton(tab, width: iconWidth) }
                if !rightTabs.isEmpty {
                    Capsule().fill(Color.islandSeparator).frame(width: 1, height: 14).padding(.horizontal, 3)
                }
                DockHeaderButton(symbol: dock.isPinned ? "pin.fill" : "pin", width: iconWidth,
                                 tint: dock.isPinned ? settings.accent : .islandSecondary,
                                 help: dock.isPinned ? "Unpin (island closes when the pointer leaves)" : "Pin open") {
                    dock.isPinned.toggle()
                }
                DockHeaderButton(symbol: "gearshape.fill", width: iconWidth, tint: .islandSecondary, help: "Settings (⌘,)") {
                    services.openSettings()
                }
            }
            .frame(width: gap > 0 ? side : nil, alignment: .trailing)
            .padding(.trailing, Self.edgeInset)
        }
        .frame(maxWidth: .infinity)
    }

    private func tabButton(_ tab: DockTab, width: CGFloat) -> some View {
        DockTabButton(tab: tab, width: width, selected: dock.selectedTab == tab, badge: badgeColor(for: tab),
                      accent: settings.accent, selection: selection) {
            dock.select(tab)
        }
    }

    /// Small attention dots on tab icons (agents waiting, timer running, shelf not empty).
    private func badgeColor(for tab: DockTab) -> Color? {
        switch tab {
        case .agents:
            if agents.sessions.contains(where: { $0.state == .waiting || $0.state == .error }) { return .warning }
            if agents.sessions.contains(where: { $0.state == .working }) { return settings.accent }
            return nil
        case .timer:
            return timers.countdown != nil || timers.stopwatchRunning ? settings.accent : nil
        case .shelf:
            return shelf.items.isEmpty ? nil : .islandTertiary
        default:
            return nil
        }
    }
}

/// The symbol size of tab icons and header controls: SF Symbols at 15 pt, medium weight, as in
/// a macOS toolbar.
private let dockSymbolFont = Font.system(size: 15, weight: .medium)

/// One tab in the dock header. The selected tab sits on tinted glass that slides between tabs
/// (`matchedGeometryEffect`); others brighten on hover.
private struct DockTabButton: View {
    let tab: DockTab
    let width: CGFloat
    let selected: Bool
    let badge: Color?
    let accent: Color
    let selection: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: tab.symbolName)
                    .font(dockSymbolFont)
                    .foregroundStyle(selected || hovering ? Color.islandPrimary : Color.islandSecondary)
                    .frame(width: width - 2, height: DS.Size.tabHeight - 2)
                    .background {
                        if selected {
                            GlassShape(shape: Capsule(), level: .pressed, tint: accent, tintOpacity: 0.34)
                                .matchedGeometryEffect(id: "selected-tab", in: selection)
                        } else if hovering {
                            GlassShape(shape: Capsule(), level: .control)
                        }
                    }
                if let badge {
                    Circle().fill(badge)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Color.black.opacity(0.8), lineWidth: 1.5))
                        .offset(x: -2, y: 2)
                }
            }
            .frame(width: width, height: DS.Size.tabHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(DS.Motion.hover, value: hovering)
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityValue(badge == nil ? "" : "Has updates")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Pin and Settings, styled like the tabs next to them.
private struct DockHeaderButton: View {
    let symbol: String
    let width: CGFloat
    let tint: Color
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(dockSymbolFont)
                .foregroundStyle(hovering ? Color.islandPrimary : tint)
                .frame(width: width - 2, height: DS.Size.tabHeight - 2)
                .background {
                    if hovering { GlassShape(shape: Capsule(), level: .control) }
                }
                .frame(width: width, height: DS.Size.tabHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(DS.Motion.hover, value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}
