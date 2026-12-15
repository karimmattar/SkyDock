import AppKit
import SwiftUI
import SkyDockKit

/// Clipboard history with smart detection and one-click developer transforms
/// (format JSON, decode JWT/Base64, convert timestamps and colors, hash…).
struct ClipboardTab: View {
    @ObservedObject var clipboard: ClipboardService
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var dock: DockController
    @State private var query = ""
    @State private var selectedID: UUID?
    /// A clear chosen from the menu, waiting for its confirmation (nil: none). true keeps pinned items.
    @State private var pendingClear: Bool?

    private var results: [ClipboardItem] { clipboard.search(query) }

    private var selected: ClipboardItem? {
        let list = results
        if let selectedID, let item = list.first(where: { $0.id == selectedID }) { return item }
        return list.first
    }

    var body: some View {
        if !settings.prefs.clipboardEnabled {
            EmptyStateView(symbol: "doc.on.clipboard", title: "Clipboard history is off",
                           message: "Turn it on to keep the last \(settings.prefs.clipboardLimit) things you copied.",
                           actionTitle: "Turn On") { settings.prefs.clipboardEnabled = true }
        } else {
            HStack(spacing: 12) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        IslandSearchField(placeholder: "Search clipboard", text: $query)
                        IconButton(symbol: clipboard.isPaused ? "play.fill" : "pause.fill", size: 11,
                                   tint: clipboard.isPaused ? .warning : .islandSecondary,
                                   help: clipboard.isPaused ? "Resume recording" : "Pause recording") {
                            clipboard.isPaused.toggle()
                        }
                        Menu {
                            Button("Clear History (Keep Pinned)…") { pendingClear = true }
                            Button("Clear Everything…") { pendingClear = false }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.body.weight(.semibold))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .foregroundStyle(Color.islandSecondary)
                        .help("More")
                        .accessibilityLabel("Clipboard options")
                    }
                    if let keepPinned = pendingClear { clearConfirmation(keepPinned: keepPinned) }
                    list
                }
                .frame(maxWidth: .infinity)
                ClipboardDetail(item: selected, clipboard: clipboard)
                    .frame(width: 250)
            }
        }
    }

    /// Asks in place before clearing: sheets and alerts don't suit the island.
    private func clearConfirmation(keepPinned: Bool) -> some View {
        let count = keepPinned ? clipboard.items.filter { !$0.pinned }.count : clipboard.items.count
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
                .accessibilityHidden(true)
            Text(count == 1 ? "Delete 1 item\(keepPinned ? " (pinned stay)" : "")?"
                 : "Delete \(count) items\(keepPinned ? " (pinned stay)" : "")?")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.islandPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            PillButton(title: "Cancel") { pendingClear = nil }
            PillButton(title: "Delete", tint: .failure, prominent: true) {
                clipboard.clear(keepPinned: keepPinned)
                pendingClear = nil
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle.continuous(DS.Radius.control).fill(Color.islandFill))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var list: some View {
        let items = results
        if items.isEmpty {
            EmptyStateView(symbol: query.isEmpty ? "doc.on.clipboard" : "magnifyingglass",
                           title: query.isEmpty ? "Nothing copied yet" : "No matches",
                           message: query.isEmpty ? "Everything you copy shows up here. Passwords that password managers mark are skipped." : nil)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            ClipboardRow(item: item, image: clipboard.thumbnail(for: item, maxPixelSize: 64), selected: item.id == selected?.id)
                                .id(item.id)
                                .onHover { if $0 { selectedID = item.id } }
                                .onTapGesture { choose(item) }
                                .contextMenu {
                                    Button("Copy") { clipboard.copy(item) }
                                    Button(item.pinned ? "Unpin" : "Pin") { clipboard.togglePin(item) }
                                    Divider()
                                    Button("Delete") { clipboard.delete(item) }
                                }
                                .accessibilityAddTraits(item.id == selected?.id ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { choose(item) }
                                .accessibilityAction(named: item.pinned ? "Unpin" : "Pin") { clipboard.togglePin(item) }
                                .accessibilityAction(named: "Delete") { clipboard.delete(item) }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollEdgeFade()
                .scrollBounceDisabled()
                .onReceive(dock.listKeys) { key in
                    guard let current = selected, let index = items.firstIndex(where: { $0.id == current.id }) else { return }
                    switch key {
                    case .up, .down:
                        let next = items[max(0, min(items.count - 1, index + (key == .up ? -1 : 1)))]
                        selectedID = next.id
                        proxy.scrollTo(next.id)
                    case .choose:
                        choose(current)
                    }
                }
            }
        }
    }

    private func choose(_ item: ClipboardItem) {
        if settings.prefs.clipboardPasteOnSelect {
            dock.collapse()
            clipboard.copy(item, paste: true)
        } else {
            clipboard.copy(item)
        }
    }
}

struct ClipboardRow: View {
    let item: ClipboardItem
    let image: NSImage?
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            leading.frame(width: 22, height: 22)
            Text(item.preview.isEmpty ? " " : item.preview)
                .font(item.kind == .code || item.kind == .json ? .system(.subheadline, design: .monospaced) : .callout)
                .foregroundStyle(Color.islandPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if item.pinned {
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(DockTab.clipboard.tint)
            }
            Text(Format.relative(from: Date(), to: item.date))
                .font(.caption)
                .foregroundStyle(Color.islandTertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Color.islandFill : .clear))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var leading: some View {
        switch item.content {
        case .image:
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                kindIcon
            }
        case .color(let hex):
            let rgba = RGBA(hex: hex)
            RoundedRectangle(cornerRadius: 5)
                .fill(rgba.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b, opacity: $0.a) } ?? .gray)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.islandStroke, lineWidth: 0.5))
                .frame(width: 16, height: 16)
        default:
            if item.kind == .hexColor, let rgba = item.text.flatMap(RGBA.init(hex:)) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a))
                    .frame(width: 16, height: 16)
            } else if let icon = NSWorkspace.shared.appIcon(bundleID: item.sourceBundleID), item.kind == .text {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            } else {
                kindIcon
            }
        }
    }

    private var kindIcon: some View {
        Image(systemName: item.symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.islandSecondary)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.islandCard))
    }
}

/// Preview plus the transforms that make sense for the detected content type.
struct ClipboardDetail: View {
    let item: ClipboardItem?
    let clipboard: ClipboardService
    @State private var output: String?
    @State private var outputError: String?
    @State private var appliedTransform: TextTransform?

    var body: some View {
        Card(padding: 10) {
            if let item {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        Image(systemName: item.symbol).font(.caption.weight(.bold))
                        Text(item.kind.label.uppercased()).font(.caption.weight(.bold)).tracking(0.5)
                        Spacer()
                        if let app = NSWorkspace.shared.appName(bundleID: item.sourceBundleID) {
                            Text(app).font(.caption).lineLimit(1)
                        }
                    }
                    .foregroundStyle(Color.islandTertiary)

                    preview(item)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    if let text = item.text {
                        transforms(for: item, text: text)
                    }
                }
                .id(item.id)
                .onChange(of: item.id) { _ in
                    output = nil
                    outputError = nil
                    appliedTransform = nil
                }
            } else {
                EmptyStateView(symbol: "wand.and.stars", title: "Smart actions",
                               message: "Copy JSON, a JWT, a timestamp or a color to get instant tools.")
            }
        }
    }

    @ViewBuilder
    private func preview(_ item: ClipboardItem) -> some View {
        if let output {
            ScrollView {
                Text(output)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.islandPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let outputError {
            Text(outputError).font(.subheadline).foregroundStyle(Color.failure)
        } else {
            switch item.content {
            case .image:
                if let image = clipboard.thumbnail(for: item, maxPixelSize: 720) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .color(let hex):
                colorPreview(hex)
            case .files(let paths):
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(paths.prefix(5), id: \.self) { path in
                        HStack(spacing: 5) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 14, height: 14)
                            Text((path as NSString).lastPathComponent).font(.subheadline).lineLimit(1)
                        }
                        .foregroundStyle(Color.islandPrimary)
                    }
                    if paths.count > 5 {
                        Text("+ \(paths.count - 5) more").font(.caption).foregroundStyle(Color.islandTertiary)
                    }
                }
            case .text(let text):
                if item.kind == .hexColor {
                    colorPreview(text)
                } else {
                    ScrollView {
                        Text(String(text.prefix(4000)))
                            .font(.system(.caption, design: item.kind == .text || item.kind == .multiline ? .default : .monospaced))
                            .foregroundStyle(Color.islandPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func colorPreview(_ hex: String) -> some View {
        HStack(spacing: 10) {
            if let rgba = RGBA(hex: hex) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a))
                    .frame(width: 46, height: 46)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.islandStroke, lineWidth: 0.5))
                // Each value is its own copy button, a full hit target tall.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach([rgba.hexString, rgba.rgbString, rgba.hslString], id: \.self) { value in
                        Button {
                            clipboard.copyText(value)
                        } label: {
                            Text(value).font(.system(.caption, design: .monospaced)).foregroundStyle(Color.islandPrimary)
                                .padding(.horizontal, 4)
                                .frame(minHeight: DS.Size.minHitTarget)
                        }
                        .buttonStyle(IslandButtonStyle(padding: 0, cornerRadius: 6))
                        .help("Copy \(value)")
                        .accessibilityLabel("Copy \(value)")
                    }
                }
                .padding(.leading, -4)
            }
        }
    }

    @ViewBuilder
    private func transforms(for item: ClipboardItem, text: String) -> some View {
        let suggestions = Array(TextTransform.suggestions(for: item.kind).prefix(6))
        VStack(alignment: .leading, spacing: 5) {
            if let output {
                HStack(spacing: 6) {
                    PillButton(title: "Copy Result", symbol: "doc.on.doc", tint: DockTab.clipboard.tint, prominent: true) {
                        clipboard.copyText(output, announce: appliedTransform?.title ?? "Copied")
                    }
                    PillButton(title: "Back", symbol: "arrow.uturn.backward") {
                        self.output = nil
                        appliedTransform = nil
                    }
                }
            } else if !suggestions.isEmpty {
                FlowRow(spacing: 5) {
                    ForEach(suggestions, id: \.self) { transform in
                        Button {
                            apply(transform, to: text)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: transform.symbolName).font(.caption.weight(.semibold))
                                Text(transform.title).font(.caption.weight(.medium))
                            }
                            .foregroundStyle(Color.islandPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.islandFill))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func apply(_ transform: TextTransform, to text: String) {
        do {
            output = try transform.apply(text)
            outputError = nil
            appliedTransform = transform
        } catch {
            output = nil
            outputError = "\(transform.title) failed: \(error.localizedDescription)"
        }
    }
}

/// Minimal wrapping layout for chips (macOS 13 `Layout`).
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
