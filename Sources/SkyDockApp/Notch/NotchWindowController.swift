import AppKit
import SwiftUI
import SkyDockKit

/// Borderless, non-activating panel that floats above the menu bar on every Space,
/// including next to full-screen apps. It only becomes key when a text field needs it,
/// so hovering the island never steals keyboard focus from the frontmost app.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        level = .mainMenu + 3
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // The panel must never be pushed below the menu bar by AppKit's constraint logic.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Hosting view that accepts the first click (so buttons work without first focusing the panel).
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the island window for one display.
final class NotchWindowController {
    let model: NotchViewModel
    let panel: NotchPanel
    private let services: AppServices
    private var hoverWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?
    private(set) var isMouseInside = false

    init(screen: NSScreen, services: AppServices) {
        self.services = services
        model = NotchViewModel(displayID: screen.displayID,
                               geometry: screen.notchGeometry,
                               dock: services.dock,
                               activities: services.activities,
                               settings: services.settings)
        let size = model.windowSize
        panel = NotchPanel(contentRect: model.geometry.windowFrame(for: size))
        let root = IslandRootView(model: model)
            .environmentObject(services.settings)
            .environmentObject(services.dock)
            .environmentObject(services.activities)
            .environmentObject(services)
        let hosting = IslandHostingView(rootView: AnyView(root))
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setFrame(model.geometry.windowFrame(for: size), display: false)
        panel.orderFrontRegardless()
    }

    var displayID: CGDirectDisplayID { model.displayID }

    func updateGeometry(for screen: NSScreen) {
        model.update(geometry: screen.notchGeometry)
        let frame = model.geometry.windowFrame(for: model.windowSize)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func close() {
        hoverWork?.cancel()
        collapseWork?.cancel()
        panel.orderOut(nil)
        panel.close()
    }

    // MARK: Pointer handling (driven by ScreenCoordinator's event monitors)

    /// Called for every pointer movement anywhere on screen, so it does as little as possible:
    /// the window server is only told when the island starts or stops taking clicks.
    func mouseMoved(to point: NSPoint) {
        let inside = notchContains(model.interactiveRect, point)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        guard inside != isMouseInside else { return }
        isMouseInside = inside
        inside ? mouseEntered() : mouseExited()
    }

    private func mouseEntered() {
        collapseWork?.cancel()
        guard !model.isHiddenForFullscreen else { return }
        model.isHovering = true
        guard services.settings.prefs.openOnHover, !model.isExpanded else { return }
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            // Don't pop open while the user is dragging a selection or window along the top edge.
            guard let self, self.isMouseInside, NSEvent.pressedMouseButtons & 1 == 0 else { return }
            self.services.dock.expand(screen: self.displayID)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, services.settings.prefs.hoverDelay), execute: work)
    }

    private func mouseExited() {
        hoverWork?.cancel()
        model.isHovering = false
        scheduleCollapseIfNeeded()
    }

    func scheduleCollapseIfNeeded() {
        guard model.isExpanded else { return }
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isMouseInside, self.shouldAutoCollapse else { return }
            self.services.dock.collapse()
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, services.settings.prefs.collapseDelay), execute: work)
    }

    /// Auto-collapse on mouse exit unless the user is clearly still using the island.
    var shouldAutoCollapse: Bool {
        let dock = services.dock
        if dock.isPinned || dock.openedByKeyboard || dock.isFileDragActive { return false }
        if panel.isKeyWindow, panel.firstResponder is NSTextView { return false }
        if services.menuTrackingDepth > 0 { return false }
        return true
    }

    /// Clicking the island while collapsed expands it.
    func mouseDown(at point: NSPoint) {
        guard notchContains(model.interactiveRect, point) else { return }
        // Banners handle their own taps (action button, tap-to-open).
        if model.mode == .banner { return }
        if !model.isExpanded {
            hoverWork?.cancel()
            let tab = services.activities.banner == nil ? services.activities.current?.tab : nil
            services.dock.expand(tab: tab, screen: displayID)
        }
    }

    func expansionChanged(expandedHere: Bool, keyboard: Bool) {
        if expandedHere {
            collapseWork?.cancel()
            panel.ignoresMouseEvents = false
            if keyboard {
                // Non-activating panel: takes keyboard input without activating SkyDock,
                // so the previously focused app gets it back as soon as the island closes.
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
        } else {
            if panel.isKeyWindow {
                panel.makeFirstResponder(nil)
                // Ordering out and back in drops key status without disturbing the active app.
                panel.orderOut(nil)
                panel.orderFrontRegardless()
            }
            panel.ignoresMouseEvents = !isMouseInside
        }
    }
}
