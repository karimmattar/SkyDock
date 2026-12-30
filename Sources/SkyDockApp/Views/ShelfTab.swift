import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

/// Temporary file tray: drop files on the notch, drag them back out anywhere, AirDrop them.
struct ShelfTab: View {
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var dock: DockController
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @State private var selection: Set<UUID> = []
    /// "Clear All" was clicked once: the next click clears (the island's confirm-in-place).
    @State private var confirmClear = false

    private var isDragging: Bool { dock.isFileDragActive || model.isDropTargeted }

    var body: some View {
        HStack(spacing: 12) {
            if shelf.items.isEmpty || isDragging {
                dropZone
            } else {
                files
            }
            if isDragging {
                VStack(spacing: 8) {
                    airDropZone
                    if settings.prefs.agentHubEnabled {
                        FileDropZone(title: "Ask an Agent", symbol: "sparkles", tint: .brandSky, compact: true) { urls in
                            dock.isFileDragActive = false
                            services.hub.compose(with: urls)
                        }
                    }
                }
                .frame(width: 150)
            } else if !shelf.items.isEmpty {
                sidebar.frame(width: 118)
            }
        }
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(isDragging ? Color.brandSky : .islandStroke,
                          style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 4]))
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isDragging ? Color.brandSky.opacity(0.12) : .islandCard))
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: isDragging ? "tray.and.arrow.down.fill" : "tray")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isDragging ? Color.brandSky : .islandSecondary)
                        .frame(width: 38, height: 38)
                        .islandCard(cornerRadius: 11)
                        .padding(.bottom, 2)
                    Text(isDragging ? "Drop to keep on the Shelf" : "Drop files on the notch")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.islandPrimary)
                    if !isDragging {
                        Text("Park files here, then drag them out into any app or folder.")
                            .font(.subheadline)
                            .foregroundStyle(Color.islandTertiary)
                    }
                }
            )
            .animation(.easeOut(duration: 0.15), value: isDragging)
    }

    private var airDropZone: some View {
        AirDropDropZone(tint: .brandSky) { urls in
            dock.isFileDragActive = false
            share(urls: urls)
        }
    }

    private func share(urls: [URL]) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            shelf.add(urls)
            return
        }
        service.perform(withItems: urls)
    }

    private var files: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(shelf.items) { item in
                    ShelfTile(item: item, thumbnail: shelf.thumbnails[item.id], selected: selection.contains(item.id))
                        .onTapGesture(count: 2) { shelf.open(item) }
                        .onTapGesture {
                            if NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift) {
                                if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                            } else {
                                selection = selection == [item.id] ? [] : [item.id]
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(selection.contains(item.id) ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction {
                            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                        }
                        .accessibilityAction(named: "Open") { shelf.open(item) }
                        .accessibilityAction(named: "Remove from shelf") { shelf.remove(item) }
                        .onDrag {
                            shelf.removeAfterDragOut(item)
                            return NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
                        }
                        .contextMenu { contextMenu(for: item) }
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 2)
            .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .islandCard()
    }

    @ViewBuilder
    private func contextMenu(for item: ShelfItem) -> some View {
        let targets = selectedItems(including: item)
        Button("Open") { targets.forEach(shelf.open) }
        Button("Show in Finder") { shelf.reveal(item) }
        Divider()
        Button("Copy") { shelf.copyFiles(targets) }
        Button("Copy Path") { shelf.copyPath(item) }
        Button("AirDrop…") { shelf.airDrop(targets) }
        Button(targets.count > 1 ? "Compress \(targets.count) Items" : "Compress") { shelf.compress(targets) }
        if settings.prefs.agentHubEnabled {
            Button("Ask an Agent…") { services.hub.compose(with: targets.map(\.url)) }
        }
        Divider()
        Button(targets.count > 1 ? "Remove \(targets.count) Items from Shelf" : "Remove from Shelf") {
            targets.forEach(shelf.remove)
            selection.subtract(targets.map(\.id))
        }
    }

    private func selectedItems(including item: ShelfItem) -> [ShelfItem] {
        if selection.contains(item.id) {
            return shelf.items.filter { selection.contains($0.id) }
        }
        return [item]
    }

    private var currentSelection: [ShelfItem]? {
        let chosen = shelf.items.filter { selection.contains($0.id) }
        return chosen.isEmpty ? nil : chosen
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(currentSelection.map { "\($0.count) selected" } ?? "\(shelf.items.count) item\(shelf.items.count == 1 ? "" : "s")")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.islandTertiary)
                .padding(.leading, 6)
                .padding(.bottom, 2)
            sidebarButton("AirDrop", symbol: "airplayaudio") { shelf.airDrop(currentSelection) }
            sidebarButton("Copy", symbol: "doc.on.doc") { shelf.copyFiles(currentSelection) }
            sidebarButton("Compress", symbol: "doc.zipper") { shelf.compress(currentSelection ?? shelf.items) }
            Spacer(minLength: 0)
            sidebarButton(currentSelection == nil ? (confirmClear ? "Click to Confirm" : "Clear All") : "Remove",
                          symbol: confirmClear ? "trash.fill" : "trash", tint: .failure) {
                if let chosen = currentSelection {
                    chosen.forEach(shelf.remove)
                    selection.removeAll()
                } else if confirmClear {
                    confirmClear = false
                    shelf.clear()
                } else {
                    confirmClear = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { confirmClear = false }
                }
            }
            .accessibilityHint(currentSelection == nil && !confirmClear ? "Asks again before removing every file from the shelf" : "")
        }
        .onChange(of: selection) { _ in confirmClear = false }
    }

    private func sidebarButton(_ title: String, symbol: String, tint: Color = .islandPrimary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 14)
                Text(title).font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(tint)
        }
        .buttonStyle(IslandButtonStyle(padding: 6, cornerRadius: 8))
    }
}

struct ShelfTile: View {
    let item: ShelfItem
    let thumbnail: NSImage?
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 5) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 60, height: 60)
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
            Text(item.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.islandPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(width: 84, height: 28, alignment: .top)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Color.islandPressed : hovering ? .islandFill : .clear)
        )
        .onHover { hovering = $0 }
        .help(item.path)
        .accessibilityLabel(item.name)
    }
}

/// Dropping onto this zone sends files straight to AirDrop.
struct AirDropDropZone: View {
    let tint: Color
    let onDrop: ([URL]) -> Void

    var body: some View {
        FileDropZone(title: "AirDrop", symbol: "airplayaudio", tint: tint, onDrop: onDrop)
    }
}

/// A target in the open island that takes dropped files (AirDrop, Ask an Agent).
struct FileDropZone: View {
    let title: String
    let symbol: String
    let tint: Color
    var compact = false
    let onDrop: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        RoundedRectangle.continuous(DS.Radius.card)
            .fill(targeted ? tint.opacity(0.24) : Color.islandCard)
            .overlay(RoundedRectangle.continuous(DS.Radius.card)
                .strokeBorder(targeted ? tint.opacity(0.6) : Color.islandCardEdge, lineWidth: 1))
            .overlay(
                VStack(spacing: compact ? 3 : 6) {
                    Image(systemName: symbol)
                        .font((compact ? Font.title3 : Font.title).weight(.medium))
                        .foregroundStyle(targeted ? tint : Color.islandSecondary)
                    Text(title).font(.callout.weight(.medium)).foregroundStyle(Color.islandPrimary)
                }
            )
            .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
                let group = DispatchGroup()
                var urls: [URL] = []
                let lock = NSLock()
                for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    group.enter()
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url, url.isFileURL { lock.lock(); urls.append(url); lock.unlock() }
                        group.leave()
                    }
                }
                group.notify(queue: .main) { if !urls.isEmpty { onDrop(urls) } }
                return true
            }
            .animation(.easeOut(duration: 0.15), value: targeted)
    }
}
