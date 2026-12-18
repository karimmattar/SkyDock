import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

/// The message box under a chat: Return sends, Shift-Return (or Option-Return) adds a line,
/// ↑ in an empty box brings back your last message. Files dropped or pasted on it, and pasted
/// screenshots, become attachments.
struct ChatComposer: View {
    @Binding var text: String
    @Binding var attachments: [URL]
    let running: Bool
    let sending: Bool
    let placeholder: String
    let send: () -> Void
    let stop: () -> Void
    /// Your last message, for ↑.
    var lastMessage: () -> String? = { nil }
    /// Bumped to put the cursor in the box (a chat opened, a message reused).
    var focusToken = 0
    /// Controls beside the attach button (the start screen's model and folder), in place of the hint.
    var chips: AnyView?
    /// The box's least height for its text (the start screen's is taller).
    var minTextHeight: CGFloat = 0
    @State private var dropTargeted = false
    @State private var focused = false
    @State private var height: CGFloat = ComposerTextView.lineHeight + 8

    private var canSend: Bool {
        !running && !sending && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty {
                AttachmentChips(attachments: $attachments).padding(.horizontal, 10).padding(.top, 8)
            }
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .padding(.top, 4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                ComposerTextView(text: $text, height: $height, focused: $focused, focusToken: focusToken,
                                 placeholder: placeholder,
                                 submit: { if canSend { send() } },
                                 addFiles: add,
                                 recall: {
                                     guard let last = lastMessage(), !last.isEmpty else { return false }
                                     text = last
                                     return true
                                 })
                    .frame(height: max(height, minTextHeight))
            }
            .padding(.horizontal, 10)
            .padding(.top, attachments.isEmpty ? 10 : 0)
            HStack(spacing: 10) {
                Button(action: chooseFiles) { Image(systemName: "paperclip") }
                    .buttonStyle(.borderless)
                    .help("Attach files, screenshots or folders")
                    .accessibilityLabel("Attach files")
                if let chips {
                    chips
                } else {
                    Text(running ? "You can send when it's done, or stop it." : "↵ to send · ⇧↵ for a new line")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if running {
                    Button(action: stop) {
                        Image(systemName: "stop.circle.fill").font(.title2).foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Stop the agent (⌘.)")
                    .accessibilityLabel("Stop the agent")
                } else {
                    Button(action: send) {
                        if sending {
                            ProgressView().controlSize(.small).frame(width: 22, height: 22)
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
                        }
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .help("Send (↵)")
                    .accessibilityLabel("Send")
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        // A control floating over the transcript: Liquid Glass on macOS 26 (opaque with Reduce
        // Transparency), the text background with a hairline before.
        .glassSurface(in: RoundedRectangle.continuous(DS.Radius.card)) { Color(nsColor: .textBackgroundColor) }
        .overlay(RoundedRectangle.continuous(DS.Radius.card)
            .strokeBorder(dropTargeted ? Color.accentColor : focused ? Color.accentColor.opacity(0.55) : Color.clear,
                          lineWidth: 1.5))
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            FileDrops.load(providers, completion: add)
            return true
        }
    }

    private func add(_ urls: [URL]) {
        for url in urls where !attachments.contains(url) { attachments.append(url) }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    static func json(for urls: [URL]) -> JSONValue {
        .array(urls.map { ["path": .string($0.path), "name": .string($0.lastPathComponent)] })
    }
}

/// An NSTextView that grows with its text up to `maxLines`, then scrolls.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var focused: Bool
    var focusToken: Int
    var placeholder: String
    var submit: () -> Void
    var addFiles: ([URL]) -> Void
    /// ↑ in an empty box; returns whether it put something there.
    var recall: () -> Bool
    var maxLines: CGFloat = 10

    static var lineHeight: CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .body)
        return ceil(NSLayoutManager().defaultLineHeight(for: font))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 0, height: 4)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.postsFrameChangedNotifications = true
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel("Message")
        textView.setAccessibilityPlaceholderValue(placeholder)
        textView.string = text
        scroll.documentView = textView
        context.coordinator.textView = textView
        // The width is known only after layout, and wrapping depends on it.
        context.coordinator.frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: textView, queue: .main
        ) { [weak coordinator = context.coordinator] _ in coordinator?.updateHeight() }
        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
            context.coordinator.updateHeight()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        textView.setAccessibilityPlaceholderValue(placeholder)
        if textView.string != text {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            context.coordinator.updateHeight()
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let observer = coordinator.frameObserver { NotificationCenter.default.removeObserver(observer) }
        coordinator.frameObserver = nil
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: ComposerNSTextView?
        var lastFocusToken: Int
        var frameObserver: NSObjectProtocol?

        init(_ parent: ComposerTextView) {
            self.parent = parent
            self.lastFocusToken = parent.focusToken
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            updateHeight()
        }

        func textDidBeginEditing(_ notification: Notification) { setFocused(true) }
        func textDidEndEditing(_ notification: Notification) { setFocused(false) }

        func setFocused(_ value: Bool) {
            guard parent.focused != value else { return }
            DispatchQueue.main.async { self.parent.focused = value }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if textView.hasMarkedText() { return false }
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.submit()
                return true
            case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            case #selector(NSResponder.moveUp(_:)):
                guard textView.string.isEmpty else { return false }
                return parent.recall()
            default:
                return false
            }
        }

        func updateHeight() {
            guard let textView, let container = textView.textContainer, let layout = textView.layoutManager else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height
            let line = ComposerTextView.lineHeight
            let inset = textView.textContainerInset.height * 2
            let wanted = min(max(used, line), line * parent.maxLines) + inset
            if abs(wanted - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = wanted }
            }
        }
    }
}

/// Routes pasted and dropped files (and pasted images) to the attachments.
final class ComposerNSTextView: NSTextView {
    weak var coordinator: ComposerTextView.Coordinator?

    override func paste(_ sender: Any?) {
        if attachFromPasteboard(.general) { return }
        pasteAsPlainText(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if Self.fileURLs(on: sender.draggingPasteboard).isEmpty { return super.draggingEntered(sender) }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(on: sender.draggingPasteboard)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        coordinator?.parent.addFiles(urls)
        return true
    }

    /// Files on the pasteboard, or an image without text (a screenshot), saved to a file.
    private func attachFromPasteboard(_ board: NSPasteboard) -> Bool {
        let urls = Self.fileURLs(on: board)
        if !urls.isEmpty {
            coordinator?.parent.addFiles(urls)
            return true
        }
        guard board.string(forType: .string) == nil,
              let image = NSImage(pasteboard: board),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SkyDock Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = formatter.string(from: Date())
        let url = folder.appendingPathComponent("Pasted Image \(stamp).png")
        do {
            try png.write(to: url, options: .atomic)
            coordinator?.parent.addFiles([url])
            return true
        } catch {
            return false
        }
    }

    static func fileURLs(on board: NSPasteboard) -> [URL] {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}

struct AttachmentChips: View {
    @Binding var attachments: [URL]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments, id: \.self) { url in
                    HStack(spacing: 5) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                        Text(url.lastPathComponent).font(.caption).lineLimit(1)
                        Button {
                            attachments.removeAll { $0 == url }
                        } label: { Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.secondary) }
                        .buttonStyle(.borderless)
                        .help("Remove")
                        .accessibilityLabel("Remove \(url.lastPathComponent)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    .help(url.path)
                }
            }
        }
    }
}
