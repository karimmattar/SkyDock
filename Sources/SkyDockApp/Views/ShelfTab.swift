import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

/// Temporary file tray: drop files on the notch, drag them back out anywhere, AirDrop them.
struct ShelfTab: View {
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var model: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var dock: DockController
    @State private var selection: Set<UUID> = []

    private var isDragging: Bool { dock.isFileDragActive || model.isDropTargeted }

    var body: some View {
        HStack(spacing: 12) {
            if shelf.items.isEmpty || isDragging {
                dropZone
            } else {
                files
            }
            if isDragging {
                airDropZone.frame(width: 150)
            } else if !shelf.items.isEmpty {
                sidebar.frame(width: 118)
            }
        }
    }

    private var dropZone: some View {
        RoundedRectangle.continuous(DS.Radius.card)
            .strokeBorder(isDragging ? settings.accent : Color.white.opacity(0.2),
                          style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
            .background(GlassShape(shape: RoundedRectangle.continuous(DS.Radius.card), level: .pane,
                                   tint: isDragging ? settings.accent : nil, tintOpacity: 0.14))
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: isDragging ? "tray.and.arrow.down.fill" : "tray")
                        .font(.largeTitle)
                        .foregroundStyle(isDragging ? settings.accent : Color.islandTertiary)
                        .symbolRenderingMode(.hierarchical)
                    Text(isDragging ? "Drop to keep on the Shelf" : "Drop files on the notch")
                        .font(.body.weight(.semibold))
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
        AirDropDropZone(tint: settings.accent) { urls in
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
        .glassPane()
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
            sidebarButton(currentSelection == nil ? "Clear All" : "Remove", symbol: "trash", tint: .failure) {
                if let chosen = currentSelection {
                    chosen.forEach(shelf.remove)
                    selection.removeAll()
                } else {
                    shelf.clear()
                }
            }
        }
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
    @EnvironmentObject var settings: SettingsStore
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
            Group {
                if selected {
                    GlassShape(shape: RoundedRectangle.continuous(DS.Radius.panel), level: .pressed, tint: settings.accent,
                               tintOpacity: 0.3)
                } else if hovering {
                    GlassShape(shape: RoundedRectangle.continuous(DS.Radius.panel), level: .hover)
                }
            }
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
    @State private var targeted = false

    var body: some View {
        GlassShape(shape: RoundedRectangle.continuous(DS.Radius.card), level: targeted ? .pressed : .pane,
                   tint: targeted ? tint : nil, tintOpacity: 0.28)
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: "airplayaudio")
                        .font(.largeTitle.weight(.medium))
                        .foregroundStyle(targeted ? tint : Color.islandSecondary)
                    Text("AirDrop").font(.callout.weight(.semibold)).foregroundStyle(Color.islandPrimary)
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
