import AppKit
import Combine
import SwiftUI

/// Borderless, non-activating panel: it takes the keyboard while open but never activates
/// SkyDock, so the app you were using stays in front (and receives a paste).
final class CommandBarPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: CommandBarView.width, height: CommandBarView.height(rows: 0)),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .modalPanel
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows and hides the Command Bar, routes its keys, and keeps the window sized to the results.
final class CommandBarController: NSObject, NSWindowDelegate {
    private let model: CommandBarModel
    private lazy var panel: CommandBarPanel = {
        let panel = CommandBarPanel()
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: CommandBarView(model: model))
        return panel
    }()
    private var keyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()
    /// Top edge of the bar on screen; the window grows downwards from it.
    private var top: CGFloat = 0

    var isVisible: Bool { panel.isVisible }

    init(services: AppServices) {
        model = CommandBarModel(services: services)
        super.init()
        model.onRun = { [weak self] item in
            self?.hide()
            // Let the previous app get the keyboard back before the action runs (paste, keys).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { item.run() }
        }
        model.$results
            .map(\.count)
            .removeDuplicates()
            .sink { [weak self] count in self?.resize(rows: count) }
            .store(in: &cancellables)
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    /// `fromLink`: opened by a `skydock://` link (see `CommandBarModel.returnNeedsInteraction`).
    func show(query: String? = nil, fromLink: Bool = false) {
        model.prepareToShow()
        if let query, !query.isEmpty { model.query = String(query.prefix(200)) }
        model.returnNeedsInteraction = fromLink
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        top = frame.maxY - frame.height * 0.2
        resize(rows: model.results.count, centerIn: frame)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func hide() {
        guard panel.isVisible else { return }
        removeKeyMonitor()
        panel.orderOut(nil)
    }

    private func resize(rows: Int, centerIn frame: NSRect? = nil) {
        let height = CommandBarView.height(rows: rows)
        var origin = panel.frame.origin
        if let frame { origin.x = frame.midX - CommandBarView.width / 2 }
        origin.y = top - height
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: CommandBarView.width, height: height), display: panel.isVisible)
    }

    // MARK: Keys

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            switch event.keyCode {
            case 125: self.model.move(1); return nil          // ↓
            case 126: self.model.move(-1); return nil         // ↑
            case 36, 76: self.model.activateSelection(); return nil   // ↩, enter
            case 53: self.hide(); return nil                  // esc
            default:
                // ⌃N / ⌃P move too, as in most launchers.
                if event.modifierFlags.contains(.control), let key = event.charactersIgnoringModifiers {
                    if key == "n" { self.model.move(1); return nil }
                    if key == "p" { self.model.move(-1); return nil }
                }
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // Clicking anywhere else closes the bar.
    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}
