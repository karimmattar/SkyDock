import Foundation

/// One entry in clipboard history.
///
/// The encoded form is what `clipboard.json` holds. It must stay readable by older and newer
/// versions: add only optional fields, so a history saved by 2.0 decodes unchanged.
public struct ClipboardItem: Identifiable, Equatable, Codable {
    public enum Content: Equatable, Codable {
        case text(String)
        case image(fileName: String, width: Int, height: Int)
        case files([String])
        case color(String)
    }

    public var id: UUID
    public var content: Content
    public var date: Date
    public var sourceBundleID: String?
    public var pinned: Bool
    public var kind: ContentKind
    /// Bytes the item takes on disk: its text in `clipboard.json`, or its image file. Missing in
    /// history saved before 2.1; the app measures those items when it loads them.
    public var bytes: Int64?

    public init(id: UUID = UUID(), content: Content, date: Date, sourceBundleID: String? = nil,
                pinned: Bool = false, kind: ContentKind, bytes: Int64? = nil) {
        self.id = id
        self.content = content
        self.date = date
        self.sourceBundleID = sourceBundleID
        self.pinned = pinned
        self.kind = kind
        self.bytes = bytes
    }

    public var text: String? {
        switch content {
        case let .text(s): return s
        case let .files(paths): return paths.joined(separator: "\n")
        case let .color(hex): return hex
        case .image: return nil
        }
    }

    /// One-line preview.
    public var preview: String {
        switch content {
        case let .text(s):
            let line = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines).first ?? ""
            return String(line.prefix(200))
        case let .image(_, w, h): return "Image \(w)×\(h)"
        case let .files(paths):
            let names = paths.map { ($0 as NSString).lastPathComponent }
            guard let first = names.first else { return "" }
            return names.count == 1 ? first : "\(first) + \(names.count - 1) more"
        case let .color(hex): return hex
        }
    }

    public var symbol: String {
        switch content {
        case .text: return kind.symbolName
        case .image: return "photo"
        case .files: return "doc"
        case .color: return "paintpalette"
        }
    }

    /// The image file this item owns, if any.
    public var imageFileName: String? {
        if case let .image(name, _, _) = content { return name }
        return nil
    }

    /// Bytes of an item's content that live in `clipboard.json` (everything but images, whose
    /// size is the file's and is measured where it is written).
    public static func inlineBytes(of content: Content) -> Int64 {
        switch content {
        case let .text(s): return Int64(s.utf8.count)
        case let .files(paths): return Int64(paths.reduce(0) { $0 + $1.utf8.count })
        case let .color(hex): return Int64(hex.utf8.count)
        case .image: return 0
        }
    }
}

/// What to do when a new copy would take clipboard history past its storage limit, or a new
/// pin past the pinned-item limit.
public enum ClipboardFullBehavior: String, Codable, CaseIterable {
    /// Make room: delete the oldest unpinned items (or, for pins, unpin the oldest pinned item).
    case removeOldest
    /// Keep everything and turn the new copy or pin away with a message.
    case refuseNew
}

/// The limits clipboard history keeps to. Pinned items are never deleted automatically: they
/// count toward the storage limit, but only unpinned items are removed to make room.
public struct ClipboardRetention: Equatable {
    /// How long unpinned items are kept when automatic deletion is on.
    public static let expiryAge: TimeInterval = 30 * 86_400

    /// Unpinned items kept (the newest).
    public var maxItems: Int
    /// Bytes on disk for all items together, pinned ones included.
    public var maxTotalBytes: Int64
    public var maxPinned: Int
    /// Unpinned items older than this are deleted; nil keeps them until other limits apply.
    public var maxAge: TimeInterval?
    public var whenFull: ClipboardFullBehavior

    public init(maxItems: Int, maxTotalBytes: Int64, maxPinned: Int, maxAge: TimeInterval?,
                whenFull: ClipboardFullBehavior) {
        self.maxItems = maxItems
        self.maxTotalBytes = maxTotalBytes
        self.maxPinned = maxPinned
        self.maxAge = maxAge
        self.whenFull = whenFull
    }

    /// The limits the person chose in Settings, clamped to sane values.
    public init(preferences prefs: Preferences) {
        self.init(maxItems: max(10, prefs.clipboardLimit),
                  maxTotalBytes: Int64(max(Preferences.clipboardStorageLimitRange.lowerBound, prefs.clipboardStorageLimitMB)) * 1_000_000,
                  maxPinned: max(1, prefs.clipboardPinnedLimit),
                  maxAge: prefs.clipboardDeleteOldItems ? Self.expiryAge : nil,
                  whenFull: prefs.clipboardWhenFull)
    }
}

/// Clipboard history as a value: the items, newest first, and the rules that add, pin and
/// remove them. Kept free of AppKit so every limit is tested on any platform; the app owns the
/// pasteboard, the image files and the saving.
public struct ClipboardHistory: Equatable {
    public private(set) var items: [ClipboardItem]

    public init(items: [ClipboardItem] = []) {
        self.items = items
    }

    public var totalBytes: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    public var pinnedCount: Int { items.lazy.filter(\.pinned).count }

    public enum InsertResult: Equatable {
        /// The item is at the top. `removed` were deleted to stay within the limits; their image
        /// files can go.
        case added(removed: [ClipboardItem])
        /// Storing it would pass the storage limit (or it is larger than the limit on its own),
        /// so history is unchanged.
        case refusedStorageFull
    }

    /// Adds a copy at the top. A copy already in history moves to the top instead of being
    /// stored twice, and stays pinned if it was.
    public mutating func insert(_ item: ClipboardItem, policy: ClipboardRetention, now: Date = Date()) -> InsertResult {
        let before = items
        var item = item
        if let existing = items.firstIndex(where: { $0.content == item.content }) {
            item.pinned = items[existing].pinned
            items.remove(at: existing)
        }
        items.insert(item, at: 0)
        var removed = removeExpiredAndExtra(policy: policy, now: now, keeping: item.id)

        if totalBytes > policy.maxTotalBytes {
            if policy.whenFull == .removeOldest {
                removed += removeOldestUnpinned(until: policy.maxTotalBytes, keeping: item.id)
            }
            if totalBytes > policy.maxTotalBytes {
                items = before
                return .refusedStorageFull
            }
        }
        return .added(removed: removed)
    }

    public enum PinResult: Equatable {
        case pinned
        /// Pinned, after unpinning `unpinned` (the least recently used pin) to stay within the limit.
        case pinnedReplacing(unpinned: ClipboardItem)
        case unpinned
        /// The pinned-item limit is reached and the person chose to be asked instead.
        case refusedLimit(Int)
        case notFound
    }

    public mutating func togglePin(id: UUID, policy: ClipboardRetention) -> PinResult {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return .notFound }
        if items[index].pinned {
            items[index].pinned = false
            return .unpinned
        }
        guard pinnedCount >= policy.maxPinned else {
            items[index].pinned = true
            return .pinned
        }
        guard policy.whenFull == .removeOldest,
              let oldest = items.indices.filter({ items[$0].pinned }).min(by: { items[$0].date < items[$1].date }) else {
            return .refusedLimit(policy.maxPinned)
        }
        // Unpinning keeps the item in history; it is only deleted later, like any other copy.
        items[oldest].pinned = false
        let unpinned = items[oldest]
        items[index].pinned = true
        return .pinnedReplacing(unpinned: unpinned)
    }

    /// Applies the limits now (after loading, when settings change, and once an hour so old
    /// items expire while nothing is copied). Returns the items it deleted.
    @discardableResult
    public mutating func applyLimits(policy: ClipboardRetention, now: Date = Date()) -> [ClipboardItem] {
        var removed = removeExpiredAndExtra(policy: policy, now: now, keeping: nil)
        if policy.whenFull == .removeOldest, totalBytes > policy.maxTotalBytes {
            removed += removeOldestUnpinned(until: policy.maxTotalBytes, keeping: nil)
        }
        return removed
    }

    /// Moves an item to the top, as when it is copied again from history.
    public mutating func bump(id: UUID, now: Date = Date()) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.date = now
        items.insert(item, at: 0)
    }

    @discardableResult
    public mutating func remove(id: UUID) -> ClipboardItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }

    /// Empties history and returns what was removed.
    @discardableResult
    public mutating func clear(keepPinned: Bool) -> [ClipboardItem] {
        let removed = items.filter { !(keepPinned && $0.pinned) }
        items = keepPinned ? items.filter(\.pinned) : []
        return removed
    }

    /// Fills in sizes missing from history saved by an older version. `imageBytes` measures an
    /// image file.
    public mutating func measureMissingSizes(imageBytes: (String) -> Int64) {
        for index in items.indices where items[index].bytes == nil {
            if let name = items[index].imageFileName {
                items[index].bytes = imageBytes(name)
            } else {
                items[index].bytes = ClipboardItem.inlineBytes(of: items[index].content)
            }
        }
    }

    // MARK: Removal

    /// Deletes unpinned items past their age, then the oldest unpinned items past `maxItems`.
    private mutating func removeExpiredAndExtra(policy: ClipboardRetention, now: Date, keeping kept: UUID?) -> [ClipboardItem] {
        var removed: [ClipboardItem] = []
        var unpinnedSeen = 0
        var result: [ClipboardItem] = []
        for item in items {
            if item.pinned || item.id == kept {
                if !item.pinned { unpinnedSeen += 1 }
                result.append(item)
                continue
            }
            if let maxAge = policy.maxAge, now.timeIntervalSince(item.date) > maxAge {
                removed.append(item)
                continue
            }
            unpinnedSeen += 1
            if unpinnedSeen <= policy.maxItems { result.append(item) } else { removed.append(item) }
        }
        items = result
        return removed
    }

    /// Deletes unpinned items from the bottom (the least recently used) until the total fits.
    private mutating func removeOldestUnpinned(until limit: Int64, keeping kept: UUID?) -> [ClipboardItem] {
        var removed: [ClipboardItem] = []
        var total = totalBytes
        var index = items.count - 1
        while total > limit, index >= 0 {
            let item = items[index]
            if !item.pinned && item.id != kept {
                total -= item.bytes ?? 0
                removed.append(item)
                items.remove(at: index)
            }
            index -= 1
        }
        return removed
    }
}

/// Writes clipboard history in the background, one save at a time and in order.
///
/// Saves used to go to a concurrent queue, so an older snapshot could finish after a newer one
/// and win, and the last save before quitting often never ran because the process exited first.
/// Here every save gets a revision; a save that a newer one has already overtaken is skipped,
/// and `flush()` waits for the last write, which the app calls while quitting.
public final class ClipboardPersistence {
    private let queue = DispatchQueue(label: "app.skydock.clipboard.persistence", qos: .utility)
    private let write: (Data) throws -> Void
    private let onResult: ((Error?) -> Void)?
    private let lock = NSLock()
    private var requested: UInt64 = 0
    private var written: UInt64 = 0

    /// `write` stores the encoded history; it runs on the persistence queue. `onResult`, also
    /// called there, hears how each write went: nil when it worked, else the error.
    public init(write: @escaping (Data) throws -> Void, onResult: ((Error?) -> Void)? = nil) {
        self.write = write
        self.onResult = onResult
    }

    /// Queues a save of `items`. Returns its revision.
    @discardableResult
    public func save(_ items: [ClipboardItem]) -> UInt64 {
        lock.lock()
        requested += 1
        let revision = requested
        lock.unlock()
        queue.async { [self] in
            lock.lock()
            let overtaken = revision < requested || revision <= written
            lock.unlock()
            guard !overtaken else { return }
            do {
                try write(Self.encode(items))
                lock.lock()
                written = revision
                lock.unlock()
                onResult?(nil)
            } catch {
                // The previous file stays in place (writes are atomic); the next save tries again.
                onResult?(error)
            }
        }
        return revision
    }

    /// Blocks until every queued save has finished.
    public func flush() {
        queue.sync {}
    }

    /// The revision of the newest snapshot on disk.
    public var writtenRevision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return written
    }

    public static func encode(_ items: [ClipboardItem]) throws -> Data {
        try JSONEncoder().encode(items)
    }

    public static func decode(_ data: Data) -> [ClipboardItem]? {
        try? JSONDecoder().decode([ClipboardItem].self, from: data)
    }
}
