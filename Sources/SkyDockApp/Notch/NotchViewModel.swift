import AppKit
import Combine
import SwiftUI
import SkyDockKit

enum IslandMode: Equatable {
    case hidden
    case idle
    case peek
    case compact
    case banner
    /// An agent is waiting for permission: the interrupt card.
    case approval
    case expanded
}

/// Global island UI state shared by all screens: which screen is expanded, which tab is
/// selected, and whether the user pinned it open.
final class DockController: ObservableObject {
    @Published var selectedTab: DockTab
    @Published private(set) var expandedScreen: CGDirectDisplayID?
    @Published var isPinned = false
    /// True while files are being dragged near the island.
    @Published var isFileDragActive = false
    /// Set when expanded by the keyboard shortcut (keeps it open until dismissed).
    @Published private(set) var openedByKeyboard = false

    /// Arrow keys and Return for the list in the open tab, when the island has the keyboard.
    enum ListKey { case up, down, choose }
    let listKeys = PassthroughSubject<ListKey, Never>()

    let settings: SettingsStore
    var screenForNewExpansion: () -> CGDirectDisplayID? = { nil }
    var onExpansionChanged: ((CGDirectDisplayID?, Bool) -> Void)?
    private var lastTab: DockTab

    init(settings: SettingsStore) {
        self.settings = settings
        let initial = settings.prefs.defaultTab
        selectedTab = initial
        lastTab = initial
    }

    var isExpanded: Bool { expandedScreen != nil }

    func expand(tab: DockTab? = nil, screen: CGDirectDisplayID? = nil, keyboard: Bool = false) {
        let visible = settings.prefs.visibleTabs
        if let tab, visible.contains(tab) {
            selectedTab = tab
        } else if !isExpanded {
            let preferred = settings.prefs.rememberLastTab ? lastTab : settings.prefs.defaultTab
            selectedTab = visible.contains(preferred) ? preferred : (visible.first ?? .home)
        }
        guard let target = screen ?? expandedScreen ?? screenForNewExpansion() else { return }
        let changed = expandedScreen != target
        openedByKeyboard = keyboard || (openedByKeyboard && !changed)
        expandedScreen = target
        if changed {
            Feedback.haptic(settings.prefs.hapticFeedback)
            onExpansionChanged?(target, keyboard)
        }
    }

    func collapse() {
        guard isExpanded else { return }
        lastTab = selectedTab
        expandedScreen = nil
        isPinned = false
        openedByKeyboard = false
        onExpansionChanged?(nil, false)
    }

    func toggle(tab: DockTab? = nil, keyboard: Bool = false) {
        if isExpanded, tab == nil || tab == selectedTab {
            collapse()
        } else {
            expand(tab: tab, keyboard: keyboard)
        }
    }

    func select(_ tab: DockTab) {
        selectedTab = tab
        lastTab = tab
    }
}

/// Per-screen island state: geometry and the visual mode derived from global state.
final class NotchViewModel: ObservableObject {
    let displayID: CGDirectDisplayID
    @Published private(set) var geometry: NotchGeometry
    @Published private(set) var mode: IslandMode = .idle
    @Published var isHovering = false { didSet { if isHovering != oldValue { refresh() } } }
    @Published var isHiddenForFullscreen = false { didSet { if isHiddenForFullscreen != oldValue { refresh() } } }
    @Published var isDropTargeted = false

    let dock: DockController
    let activities: ActivityCenter
    let settings: SettingsStore
    private var cancellables = Set<AnyCancellable>()

    init(displayID: CGDirectDisplayID, geometry: NotchGeometry, dock: DockController,
         activities: ActivityCenter, settings: SettingsStore) {
        self.displayID = displayID
        self.geometry = geometry
        self.dock = dock
        self.activities = activities
        self.settings = settings

        Publishers.MergeMany(
            dock.$expandedScreen.map { _ in () }.eraseToAnyPublisher(),
            activities.$current.map { _ in () }.eraseToAnyPublisher(),
            activities.$banner.map { _ in () }.eraseToAnyPublisher(),
            activities.$approval.map { $0?.request.id }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            settings.$prefs.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.refresh() }
        .store(in: &cancellables)
        refresh()
    }

    func update(geometry: NotchGeometry) {
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        refresh()
    }

    var isExpanded: Bool { dock.expandedScreen == displayID }

    func refresh() {
        let next: IslandMode
        if isHiddenForFullscreen && !isExpanded {
            next = .hidden
        } else if activities.approval != nil {
            // An agent is blocked until someone answers: this wins over everything, the open
            // island included, which comes back once the request is answered.
            next = .approval
        } else if isExpanded {
            next = .expanded
        } else if activities.banner != nil {
            next = .banner
        } else if activities.current != nil {
            next = .compact
        } else if isHovering {
            next = .peek
        } else if !geometry.hasHardwareNotch && settings.prefs.virtualNotchStyle == .revealOnHover {
            next = .hidden
        } else {
            next = .idle
        }
        if next != mode {
            mode = next
            activities.setApprovalVisible(next == .approval, on: displayID)
        }
    }

    deinit {
        activities.setApprovalVisible(false, on: displayID)
    }

    // MARK: Metrics

    var notchWidth: CGFloat { geometry.notchRect.width }
    var notchHeight: CGFloat { max(geometry.notchRect.height, 24) }

    /// Width of the area that must stay clear of content because the camera housing sits there.
    var cameraGap: CGFloat { geometry.hasHardwareNotch ? notchWidth : 0 }

    var topRadius: CGFloat {
        switch mode {
        case .expanded: return 12
        case .banner, .approval: return 8
        default: return 6
        }
    }

    var bottomRadius: CGFloat {
        switch mode {
        case .expanded: return 28
        case .banner, .approval: return 22
        case .compact, .peek: return 12
        case .idle, .hidden: return geometry.hasHardwareNotch ? 10 : 12
        }
    }

    /// Space between the open island's edges and its content, the same on the sides and
    /// the bottom. Cards use `bottomRadius - contentInset` as their corner radius
    /// (`DS.Radius.card`), so their corners sit concentric with the island's.
    static let contentInset: CGFloat = 12

    static let earWidth: CGFloat = 74
    /// Ears for activities with a little more to say ("2 running · 1 waiting").
    static let wideEarWidth: CGFloat = 128

    /// The current compact activity's ear width.
    var compactEarWidth: CGFloat { activities.current?.earWidth ?? Self.earWidth }
    static let detailRowHeight: CGFloat = 30

    var expandedSize: CGSize {
        let size = settings.prefs.islandSize.expandedSize
        return CGSize(width: max(CGFloat(size.width), cameraGap + 300), height: CGFloat(size.height))
    }

    var islandSize: CGSize {
        let baseWidth = geometry.hasHardwareNotch ? notchWidth : 150
        switch mode {
        case .hidden:
            return CGSize(width: baseWidth, height: 0)
        case .idle:
            return CGSize(width: baseWidth + topRadius * 2, height: notchHeight)
        case .peek:
            return CGSize(width: baseWidth + topRadius * 2 + 18, height: notchHeight + 4)
        case .compact:
            let core = geometry.hasHardwareNotch ? notchWidth : 120
            let detail = isHovering && activities.current?.title != nil ? Self.detailRowHeight : 0
            return CGSize(width: core + compactEarWidth * 2 + topRadius * 2, height: notchHeight + detail)
        case .banner:
            return CGSize(width: max(cameraGap + 200, 380), height: notchHeight + 58)
        case .approval:
            return CGSize(width: max(cameraGap + 260, 470), height: notchHeight + 112)
        case .expanded:
            return expandedSize
        }
    }

    /// Fixed window size large enough for the biggest state plus shadow room.
    var windowSize: CGSize {
        let largest = IslandSize.large.expandedSize
        return CGSize(width: max(CGFloat(largest.width), cameraGap + 300) + 80, height: CGFloat(largest.height) + 50)
    }

    /// Screen-space rect that should receive the pointer in the current mode.
    var interactiveRect: CGRect {
        let size = islandSize
        if isHiddenForFullscreen && !isExpanded { return .zero }
        switch mode {
        case .hidden:
            // A thin strip at the top-center edge reveals the island (Fitts' law).
            let width = max(geometry.notchRect.width, 160)
            return CGRect(x: geometry.notchRect.midX - width / 2, y: geometry.screenFrame.maxY - 3, width: width, height: 3)
        case .expanded:
            return geometry.islandRect(for: size).insetBy(dx: -2, dy: -2)
        default:
            return geometry.hoverRect(for: size, padding: 6)
        }
    }

    /// Area in which a file drag should open the shelf.
    var dragActivationRect: CGRect {
        geometry.hoverRect(for: CGSize(width: max(islandSize.width, 260), height: notchHeight + 30), padding: 40)
    }
}
