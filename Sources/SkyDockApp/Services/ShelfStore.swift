import AppKit
import Combine
import QuickLookThumbnailing
import SkyDockKit

struct ShelfItem: Identifiable, Equatable, Codable {
    var id: UUID
    var path: String
    var bookmark: Data?
    var added: Date

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { FileManager.default.displayName(atPath: path) }
}

/// The notch file shelf: a temporary holding area for files you drag between apps.
/// Items are references (with bookmarks so renames/moves are followed), not copies.
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private let storeURL = AppPaths.file("shelf.json")

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
        load()
    }

    func add(_ urls: [URL], announce: Bool = true) {
        var added = 0
        for url in urls {
            let standardized = url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: standardized.path),
                  !items.contains(where: { $0.path == standardized.path }) else { continue }
            let bookmark = try? standardized.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let item = ShelfItem(id: UUID(), path: standardized.path, bookmark: bookmark, added: Date())
            items.append(item)
            loadThumbnail(for: item)
            added += 1
        }
        guard added > 0 else { return }
        save()
        if announce {
            activities.post(Banner(key: "shelf", leading: .symbol("tray.and.arrow.down.fill", DockTab.shelf.tint),
                                   title: added == 1 ? "Added to Shelf" : "Added \(added) items to Shelf",
                                   body: added == 1 ? urls.first?.lastPathComponent : nil,
                                   duration: 2, action: .openTab(.shelf)))
        }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        thumbnails[item.id] = nil
        save()
    }

    /// What the last Clear All removed, so it can be undone. The files themselves never move.
    private var clearedItems: [ShelfItem] = []
    static let undoClearAction = "shelf.undoClear"

    func clear() {
        guard !items.isEmpty else { return }
        clearedItems = items
        items.removeAll()
        thumbnails.removeAll()
        save()
        activities.post(Banner(key: "shelf", leading: .symbol("tray", DockTab.shelf.tint),
                               title: clearedItems.count == 1 ? "Removed 1 item from Shelf" : "Removed \(clearedItems.count) items from Shelf",
                               body: "The files themselves are where they were.", duration: 8,
                               actionTitle: "Undo", action: .custom(Self.undoClearAction)))
    }

    /// Puts back what the last Clear All removed, after anything added since.
    func undoClear() {
        let restored = clearedItems.filter { old in
            !items.contains { $0.path == old.path } && FileManager.default.fileExists(atPath: old.path)
        }
        clearedItems = []
        guard !restored.isEmpty else { return }
        items = restored + items
        restored.forEach(loadThumbnail)
        save()
    }

    func removeAfterDragOut(_ item: ShelfItem) {
        guard settings.prefs.shelfRemoveAfterDragOut else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.remove(item) }
    }

    // MARK: Sharing

    func airDrop(_ selection: [ShelfItem]? = nil) {
        let urls = (selection ?? items).map(\.url)
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        if service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
        } else {
            activities.post(Banner(leading: .symbol("airplayaudio", .warning), title: "AirDrop unavailable",
                                   body: "Turn on Wi-Fi and Bluetooth to use AirDrop.", style: .warning))
        }
    }

    func reveal(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func open(_ item: ShelfItem) {
        NSWorkspace.shared.open(item.url)
    }

    func copyPath(_ item: ShelfItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.path, forType: .string)
    }

    func copyFiles(_ selection: [ShelfItem]? = nil) {
        let urls = (selection ?? items).map { $0.url as NSURL }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls)
    }

    /// Zips the given items next to the first one and adds the archive to the shelf.
    func compress(_ selection: [ShelfItem]) {
        guard let first = selection.first else { return }
        let directory = first.url.deletingLastPathComponent()
        let base = selection.count == 1 ? first.url.deletingPathExtension().lastPathComponent : "Archive"
        var target = directory.appendingPathComponent(base + ".zip")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(base) \(n).zip")
            n += 1
        }
        // "./" keeps names that start with "-" from being read as zip options.
        let names = selection.map { "./" + $0.url.lastPathComponent }
        let sameDir = selection.allSatisfy { $0.url.deletingLastPathComponent() == directory }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Shell.Result
            if sameDir {
                result = Shell.run("/usr/bin/zip", ["-r", "-q", "-y", target.path] + names, timeout: 600, currentDirectory: directory.path)
            } else {
                result = Shell.run("/usr/bin/zip", ["-r", "-q", "-j", target.path] + selection.map(\.path), timeout: 600)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if result.succeeded {
                    self.add([target], announce: false)
                    self.activities.post(Banner(leading: .symbol("doc.zipper", .success), title: "Compressed",
                                                body: target.lastPathComponent, style: .success, duration: 2.5))
                } else {
                    self.activities.post(Banner(leading: .symbol("exclamationmark.triangle.fill", .failure),
                                                title: "Compression failed", body: result.stderr, style: .error))
                }
            }
        }
    }

    // MARK: Thumbnails

    private func loadThumbnail(for item: ShelfItem) {
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 96, height: 96),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        thumbnails[item.id] = NSWorkspace.shared.icon(forFile: item.path)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let representation else { return }
            DispatchQueue.main.async { self?.thumbnails[item.id] = representation.nsImage }
        }
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([ShelfItem].self, from: data) else { return }
        // Resolve bookmarks so moved/renamed files are followed; drop deleted ones.
        items = decoded.compactMap { item in
            var item = item
            if let bookmark = item.bookmark {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                                      bookmarkDataIsStale: &stale) {
                    item.path = url.path
                    if stale { item.bookmark = try? url.bookmarkData() }
                }
            }
            return FileManager.default.fileExists(atPath: item.path) ? item : nil
        }
        items.forEach(loadThumbnail)
    }

    private func save() {
        do {
            try AppPaths.writePrivately(JSONEncoder().encode(items), to: storeURL)
            activities.saveSucceeded("the Shelf")
        } catch {
            activities.saveFailed("the Shelf", error)
        }
    }
}

/// Watches ~/Downloads for in-progress browser downloads (.crdownload, .download, .part)
/// using a kernel vnode source — no polling while nothing changes.
final class DownloadsWatcher {
    private let activities: ActivityCenter
    private let settings: SettingsStore
    private let shelf: ShelfStore
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var inProgress: [String: Date] = [:]
    private var rescanWorkItem: DispatchWorkItem?
    private let directory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first

    private static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload"]

    init(activities: ActivityCenter, settings: SettingsStore, shelf: ShelfStore) {
        self.activities = activities
        self.settings = settings
        self.shelf = shelf
    }

    func start() {
        guard source == nil, !opening, settings.prefs.watchDownloads, let directory else { return }
        opening = true
        let generation = self.generation
        // open() waits while macOS asks whether SkyDock may use the Downloads folder (first launch,
        // or after an update changes the app's identity). Off the main thread, the island and the
        // rest of launch carry on while the prompt is up.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fd = open(directory.path, O_EVTONLY)
            DispatchQueue.main.async {
                guard let self, self.generation == generation, fd >= 0 else {
                    if fd >= 0 { close(fd) }
                    self?.opening = false
                    return
                }
                self.opening = false
                self.watch(fd)
            }
        }
    }

    private var opening = false
    /// Bumped by stop(), so a folder that finishes opening after it is closed again.
    private var generation = 0

    private func watch(_ descriptor: Int32) {
        fd = descriptor
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleRescan() }
        // Close the descriptor this source owns (not whatever `self.fd` holds by the time
        // the asynchronous cancel handler runs, which may already belong to a new source).
        let ownedFD = fd
        source.setCancelHandler { close(ownedFD) }
        source.resume()
        self.source = source
        rescan(initial: true)
    }

    func stop() {
        generation += 1
        opening = false
        source?.cancel()
        source = nil
        fd = -1
        inProgress.removeAll()
        activities.removeAll(kind: .download)
    }

    private func scheduleRescan() {
        rescanWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.rescan(initial: false) }
        rescanWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func rescan(initial: Bool) {
        guard let directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let partials = Set(names.filter { Self.partialExtensions.contains(($0 as NSString).pathExtension.lowercased()) })

        for name in partials where inProgress[name] == nil {
            inProgress[name] = Date()
            if !initial {
                let display = Self.finalName(for: name)
                activities.set(LiveActivity(id: "download:\(name)", kind: .download,
                                            leading: .symbol("arrow.down.circle.fill", DockTab.shelf.tint),
                                            trailing: .spinner(DockTab.shelf.tint), title: display, subtitle: "Downloading",
                                            tab: .shelf))
            }
        }
        for (name, _) in inProgress where !partials.contains(name) {
            inProgress[name] = nil
            activities.remove(id: "download:\(name)")
            let final = Self.finalName(for: name)
            let finalURL = directory.appendingPathComponent(final)
            if FileManager.default.fileExists(atPath: finalURL.path) {
                announceDownload(finalURL)
            }
        }
    }

    /// The "Downloaded" banner, with an Add to Shelf button.
    fileprivate func announceDownload(_ url: URL) {
        guard settings.prefs.isActivityEnabled(.download) else { return }
        let name = url.lastPathComponent
        activities.post(Banner(key: "download:\(name)", leading: .symbol("checkmark.circle.fill", .success),
                               title: "Downloaded", body: name, style: .success, duration: 4,
                               actionTitle: "Add to Shelf", action: .addToShelf(url)))
    }

    /// `report.pdf.crdownload` → `report.pdf`; Safari's `report.pdf.download` bundle → `report.pdf`.
    static func finalName(for partial: String) -> String {
        (partial as NSString).deletingPathExtension
    }
}

// MARK: - Demo data (snapshot rendering only)

extension DownloadsWatcher {
    /// Shows the banner for a finished download (the file doesn't need to exist).
    func demoDownloadFinished(_ name: String) {
        announceDownload(URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads").appendingPathComponent(name))
    }
}

extension ShelfStore {
    func loadDemo(paths: [String]) {
        items = paths.filter { FileManager.default.fileExists(atPath: $0) }.map {
            ShelfItem(id: UUID(), path: $0, bookmark: nil, added: Date())
        }
    }
}
