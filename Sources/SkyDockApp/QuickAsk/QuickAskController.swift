import AppKit
import Combine
import SwiftUI
import SkyDockKit

/// Shows Quick Ask under the notch of the screen you're on. Like the Command Bar it never
/// activates SkyDock, so the app you were in stays in front.
final class QuickAskController: NSObject, NSWindowDelegate {
    let model: QuickAskModel
    private lazy var panel: CommandBarPanel = {
        let panel = CommandBarPanel()
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: QuickAskView(model: model))
        return panel
    }()
    private var keyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()
    /// Top edge of the panel on screen; it grows downwards from there.
    private var top: CGFloat = 0

    var isVisible: Bool { panel.isVisible }

    init(services: AppServices) {
        model = QuickAskModel(services: services)
        super.init()
        model.onContinue = { [weak self, weak services] id in
            self?.hide()
            services?.hubWindow.showChat(id)
        }
        // Resize when what the panel shows changes.
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.resize() }
            .store(in: &cancellables)
    }

    /// Reads the selection first: once the panel takes the keyboard, the app in front can
    /// still answer, but reading before keeps it simple and quick.
    func show() {
        let selection = SelectedText.current()
        model.prepareToShow(selection: selection, canReadSelection: AXIsProcessTrusted())
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        let menuBar = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        top = screen.frame.maxY - menuBar - 8
        var frame = panel.frame
        frame.origin.x = screen.frame.midX - QuickAskView.width / 2
        panel.setFrame(frame, display: false)
        resize()
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func hide() {
        guard panel.isVisible else { return }
        removeKeyMonitor()
        panel.orderOut(nil)
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    private func resize() {
        let height = QuickAskView.height(for: model)
        let frame = NSRect(x: panel.frame.origin.x, y: top - height, width: QuickAskView.width, height: height)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: panel.isVisible)
    }

    // MARK: Keys

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            switch event.keyCode {
            case 53: // esc
                self.hide()
                return nil
            case 36 where command, 76 where command: // ⌘↩
                self.model.continueInWindow()
                return nil
            default:
                if command, event.charactersIgnoringModifiers == "c", self.model.phase == .answering, !self.hasTextSelection {
                    self.model.copyAnswer()
                    return nil
                }
                return event
            }
        }
    }

    /// Text selected in the answer is copied as usual.
    private var hasTextSelection: Bool {
        guard let text = panel.firstResponder as? NSTextView else { return false }
        return text.selectedRange().length > 0
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // Clicking anywhere else closes the panel; the chat goes on in the Agents window.
    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}
