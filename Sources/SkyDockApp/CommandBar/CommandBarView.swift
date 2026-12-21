import AppKit
import SwiftUI
import SkyDockKit

/// The Command Bar: one search field for apps, SkyDock, system actions, quick actions,
/// clipboard history, sums and unit conversions. Follows the system appearance like Spotlight.
struct CommandBarView: View {
    @ObservedObject var model: CommandBarModel
    /// Renders blur within the window (snapshots have nothing behind them to blur).
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    @FocusState private var fieldFocused: Bool

    static let width: CGFloat = 640
    static let fieldHeight: CGFloat = 54
    static let rowHeight: CGFloat = 42
    static let footerHeight: CGFloat = 28
    /// The panel's corners, and the inset of its result list. A selected row's corners are
    /// concentric with the panel's: the panel radius minus the inset.
    static let cornerRadius: CGFloat = 16
    static let listInset: CGFloat = 6

    /// Window height for a number of rows (the window is resized to fit, so no empty glass
    /// area swallows clicks).
    static func height(rows: Int) -> CGFloat {
        fieldHeight + footerHeight + (rows > 0 ? CGFloat(rows) * rowHeight + 13 : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            field
            if !model.results.isEmpty {
                Divider().opacity(0.6)
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        ForEach(Array(model.results.enumerated()), id: \.element.id) { index, item in
                            CommandRow(item: item, selected: index == model.selection,
                                       confirming: model.pendingConfirmation == item.id)
                                .id(item.id)
                                .onHover { if $0 { model.selection = index } }
                                .onTapGesture { model.selection = index; model.activate(item) }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { model.selection = index; model.activate(item) }
                        }
                    }
                    .padding(Self.listInset)
                    .onChange(of: model.selection) { index in
                        if model.results.indices.contains(index) { proxy.scrollTo(model.results[index].id) }
                    }
                }
            }
            Spacer(minLength: 0)
            footer
        }
        .frame(width: Self.width)
        // Liquid Glass on macOS 26, like Spotlight; the popover material before.
        .glassSurface(in: RoundedRectangle.continuous(Self.cornerRadius)) {
            VisualEffectBackground(blending: blending)
        }
        .onReceive(model.$focusRequest) { _ in
            DispatchQueue.main.async { fieldFocused = true }
        }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search apps, commands, clipboard — or type a sum", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 20))
                .focused($fieldFocused)
                .accessibilityLabel("Command Bar search")
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: Self.fieldHeight)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text("SkyDock").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            Spacer()
            Hint(keys: "↑↓", text: "Move")
            Hint(keys: "↩", text: model.pendingConfirmation == nil ? "Run" : "Confirm")
            Hint(keys: "esc", text: "Close")
        }
        .padding(.horizontal, 14)
        .frame(height: Self.footerHeight)
        .background(Color.primary.opacity(0.04))
    }

    private struct Hint: View {
        let keys: String
        let text: String

        var body: some View {
            HStack(spacing: 4) {
                Text(keys)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
                Text(text).font(.caption)
            }
            .foregroundStyle(.secondary)
        }
    }
}

struct CommandRow: View {
    let item: CommandItem
    let selected: Bool
    let confirming: Bool

    /// A command waiting for a second ↩ (Empty Trash, Quit All Apps) is a warning: its row
    /// turns yellow, and yellow needs dark text.
    private var warns: Bool { selected && confirming }
    /// Text and icons on the selected row's fill.
    private var onFill: Color { warns ? Color.black.opacity(0.85) : .white }

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(selected ? onFill.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if confirming, let confirmation = item.confirmation {
                Text(confirmation)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(selected ? onFill : Color.primary)
            } else {
                Text(item.kind)
                    .font(.caption)
                    .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary.opacity(0.8))
            }
        }
        .foregroundStyle(selected ? onFill : Color.primary)
        .padding(.horizontal, 10)
        .frame(height: CommandBarView.rowHeight)
        .background(
            RoundedRectangle.continuous(CommandBarView.cornerRadius - CommandBarView.listInset)
                .fill(selected ? (confirming ? Color.warning : Color.accentColor) : Color.clear)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var icon: some View {
        switch item.icon {
        case .symbol(let name, let color):
            Image(systemName: name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? onFill : color)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? onFill.opacity(warns ? 0.1 : 0.2) : color.opacity(0.14)))
        case .app(let path):
            Image(nsImage: AppIconCache.icon(for: path))
                .resizable()
                .interpolation(.high)
        case .swatch(let color):
            Circle().fill(color).padding(3)
        }
    }
}

/// App icons are read once per app and kept (small: 26 pt).
enum AppIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    static func icon(for path: String) -> NSImage {
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 52, height: 52)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}

/// Behind-window blur, like Spotlight.
struct VisualEffectBackground: NSViewRepresentable {
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = blending
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
