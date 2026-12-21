import AppKit
import Combine
import SkyDockKit

/// Creates one island per eligible display, routes pointer events to them, detects file
/// drags heading for the notch, and hides islands while an app is full screen.
final class ScreenCoordinator {
    private let services: AppServices
    private(set) var controllers: [CGDirectDisplayID: NotchWindowController] = [:]
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()
    private var dragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
    private var dragHasFiles = false
    private var fullscreenWork: DispatchWorkItem?

    init(services: AppServices) {
        self.services = services
    }

    func start() {
        rebuild()
        installMonitors()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            // Screen changes arrive in bursts (lid open/close, arrangement); settle first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.rebuild() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleFullscreenCheck()
            })
        }

        services.settings.$prefs
            .map(\.displayPlacement)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }
            .store(in: &cancellables)
        services.settings.$prefs
            .map(\.hideInFullscreen)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.checkFullscreen() } }
            .store(in: &cancellables)

        services.dock.screenForNewExpansion = { [weak self] in self?.preferredScreen() }
        services.dock.onExpansionChanged = { [weak self] id, keyboard in
            guard let self else { return }
            for controller in self.controllers.values {
                controller.expansionChanged(expandedHere: controller.displayID == id, keyboard: keyboard)
            }
        }
        scheduleFullscreenCheck()
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        observers.forEach {
            NotificationCenter.default.removeObserver($0)
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        observers.removeAll()
        controllers.values.forEach { $0.close() }
        controllers.removeAll()
    }

    // MARK: Screens

    func eligibleScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }
        switch services.settings.prefs.displayPlacement {
        case .all:
            return screens
        case .main:
            return [screens[0]]
        case .builtIn:
            // In clamshell mode there is no built-in screen: fall back to the menu-bar screen.
            if let builtIn = screens.first(where: { $0.isBuiltIn }) { return [builtIn] }
            return [screens[0]]
        }
    }

    func rebuild() {
        let screens = eligibleScreens()
        let ids = Set(screens.map(\.displayID))
        for (id, controller) in controllers where !ids.contains(id) {
            if services.dock.expandedScreen == id { services.dock.collapse() }
            controller.close()
            controllers[id] = nil
        }
        for screen in screens {
            if let existing = controllers[screen.displayID] {
                existing.updateGeometry(for: screen)
            } else {
                controllers[screen.displayID] = NotchWindowController(screen: screen, services: services)
            }
        }
        Log.notch.info("Islands on \(self.controllers.count, privacy: .public) display(s)")
        checkFullscreen()
    }

    /// Screen for keyboard/CLI-triggered expansion: the one under the pointer, else the first island.
    func preferredScreen() -> CGDirectDisplayID? {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
           controllers[screen.displayID] != nil {
            return screen.displayID
        }
        if let builtIn = controllers.values.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 }) {
            return builtIn.displayID
        }
        return controllers.keys.sorted().first
    }

    func controller(for id: CGDirectDisplayID?) -> NotchWindowController? {
        guard let id else { return nil }
        return controllers[id]
    }

    // MARK: Pointer monitors

    private func installMonitors() {
        let moveMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moveMask, handler: { [weak self] event in
            self?.pointerMoved(dragging: event.type == .leftMouseDragged)
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: moveMask, handler: { [weak self] event in
            self?.pointerMoved(dragging: event.type == .leftMouseDragged)
            return event
        }) { monitors.append(local) }

        let downMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: downMask, handler: { [weak self] _ in
            self?.clickedOutside()
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] event in
            self?.localMouseDown(event)
            return event
        }) { monitors.append(local) }

        if let up = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] _ in
            self?.dragEnded()
        }) { monitors.append(up) }
        if let upLocal = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] event in
            DispatchQueue.main.async { self?.dragEnded() }
            return event
        }) { monitors.append(upLocal) }

        if let keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event)
        }) { monitors.append(keys) }
    }

    private func pointerMoved(dragging: Bool) {
        let point = NSEvent.mouseLocation
        if dragging { updateFileDrag(at: point) }
        for controller in controllers.values {
            controller.mouseMoved(to: point)
        }
    }

    /// A click anywhere outside the expanded island closes it (unless pinned).
    private func clickedOutside() {
        let dock = services.dock
        guard dock.isExpanded, !dock.isPinned else { return }
        let point = NSEvent.mouseLocation
        if let controller = controller(for: dock.expandedScreen),
           notchContains(controller.model.interactiveRect, point) {
            return
        }
        dock.collapse()
    }

    private func localMouseDown(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        // Clicks in our own auxiliary windows (settings, menus) must not toggle the island.
        guard event.window is NotchPanel || event.window == nil else { return }
        for controller in controllers.values {
            controller.mouseDown(at: point)
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard event.window is NotchPanel, services.dock.isExpanded else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Escape
            services.dock.collapse()
            return nil
        }
        // ↑ ↓ and Return pick from the clipboard list, so ⌃⌥V works without the pointer.
        if services.dock.selectedTab == .clipboard, flags.subtracting([.numericPad, .function]).isEmpty {
            let key: DockController.ListKey?
            switch event.keyCode {
            case 126: key = .up
            case 125: key = .down
            case 36, 76: key = .choose
            default: key = nil
            }
            if let key {
                services.dock.listKeys.send(key)
                return nil
            }
        }
        if flags == .command, let chars = event.charactersIgnoringModifiers {
            // ⌘1…⌘9 pick the first nine tabs and ⌘0 the tenth, as in Safari and Finder.
            if chars.count == 1, let digit = Int(chars) {
                let tabs = services.settings.prefs.visibleTabs
                let index = digit == 0 ? 9 : digit - 1
                if tabs.indices.contains(index) { services.dock.select(tabs[index]) }
                return nil
            }
            if chars == "," {
                services.openSettings()
                return nil
            }
            if chars == "w" {
                services.dock.collapse()
                return nil
            }
        }
        return event
    }

    // MARK: File drags

    private func updateFileDrag(at point: NSPoint) {
        let pasteboard = NSPasteboard(name: .drag)
        if pasteboard.changeCount != dragPasteboardChangeCount {
            dragPasteboardChangeCount = pasteboard.changeCount
            let types = pasteboard.types ?? []
            dragHasFiles = types.contains(.fileURL) || types.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType"))
                || types.contains(.URL)
        }
        guard dragHasFiles, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        guard services.settings.prefs.visibleTabs.contains(.shelf) else { return }
        for controller in controllers.values where notchContains(controller.model.dragActivationRect, point) {
            services.dock.isFileDragActive = true
            controller.panel.ignoresMouseEvents = false
            if !(services.dock.isExpanded && services.dock.selectedTab == .shelf
                 && services.dock.expandedScreen == controller.displayID) {
                services.dock.expand(tab: .shelf, screen: controller.displayID)
            }
            return
        }
    }

    private func dragEnded() {
        guard services.dock.isFileDragActive else { return }
        dragHasFiles = false
        services.dock.isFileDragActive = false
        controller(for: services.dock.expandedScreen)?.scheduleCollapseIfNeeded()
    }

    // MARK: Full screen

    private func scheduleFullscreenCheck() {
        checkFullscreen()
        // Full-screen transitions animate for ~0.7 s; check again once they settle.
        fullscreenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkFullscreen() }
        fullscreenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func checkFullscreen() {
        guard services.settings.prefs.hideInFullscreen else {
            controllers.values.forEach { $0.model.isHiddenForFullscreen = false }
            return
        }
        let fullscreenDisplays = FullscreenDetector.displaysWithFullscreenWindow()
        for controller in controllers.values {
            controller.model.isHiddenForFullscreen = fullscreenDisplays.contains(controller.displayID)
        }
    }
}

enum FullscreenDetector {
    /// Displays on which the frontmost app shows a window covering the entire screen
    /// (full-screen Space, presentation, video playback, games).
    static func displaysWithFullscreenWindow() -> Set<CGDirectDisplayID> {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != SkyDockInfo.bundleIdentifier else { return [] }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var result = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            let bounds = CGDisplayBounds(screen.displayID) // top-left origin, same space as window bounds
            for window in list {
                guard (window[kCGWindowOwnerPID as String] as? Int32) == front.processIdentifier,
                      (window[kCGWindowLayer as String] as? Int) == 0,
                      let dict = window[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
                if abs(rect.minX - bounds.minX) < 1, abs(rect.minY - bounds.minY) < 1,
                   abs(rect.width - bounds.width) < 1, abs(rect.height - bounds.height) < 1 {
                    result.insert(screen.displayID)
                    break
                }
            }
        }
        return result
    }
}
