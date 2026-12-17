import Dispatch
import Foundation
import Testing
@testable import SkyDockKit

/// Clipboard history limits: count, size, pins and age. Pinned items are never deleted.
@Suite struct ClipboardHistoryTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func text(_ s: String, bytes: Int64? = nil, age: TimeInterval = 0, pinned: Bool = false) -> ClipboardItem {
        ClipboardItem(content: .text(s), date: now.addingTimeInterval(-age), pinned: pinned, kind: .text,
                      bytes: bytes ?? Int64(s.utf8.count))
    }

    func image(_ name: String, bytes: Int64, age: TimeInterval = 0, pinned: Bool = false) -> ClipboardItem {
        ClipboardItem(content: .image(fileName: name, width: 10, height: 10), date: now.addingTimeInterval(-age),
                      pinned: pinned, kind: .text, bytes: bytes)
    }

    func policy(items: Int = 200, bytes: Int64 = 1_000, pinned: Int = 3, maxAge: TimeInterval? = nil,
                whenFull: ClipboardFullBehavior = .removeOldest) -> ClipboardRetention {
        ClipboardRetention(maxItems: items, maxTotalBytes: bytes, maxPinned: pinned, maxAge: maxAge, whenFull: whenFull)
    }

    /// History with `items` given newest first.
    func history(_ items: [ClipboardItem]) -> ClipboardHistory {
        ClipboardHistory(items: items)
    }

    // MARK: Adding

    @Test func duplicatesMoveToTheTopAndKeepTheirPin() {
        var h = history([text("b"), text("a", pinned: true)])
        let result = h.insert(text("a"), policy: policy(), now: now)
        #expect(result == .added(removed: []))
        #expect(h.items.map(\.text) == ["a", "b"])
        #expect(h.items[0].pinned)
    }

    @Test func keepsTheNewestUnpinnedItemsAndEveryPin() {
        var h = history([text("3"), text("2", pinned: true), text("1")])
        guard case let .added(removed) = h.insert(text("4"), policy: policy(items: 2), now: now) else {
            Issue.record("refused"); return
        }
        #expect(h.items.map(\.text) == ["4", "3", "2"])
        #expect(removed.map(\.text) == ["1"])
    }

    @Test func storageLimitRemovesTheOldestUnpinnedItems() {
        var h = history([text("c", bytes: 300), image("pinned.png", bytes: 400, pinned: true), text("a", bytes: 300)])
        guard case let .added(removed) = h.insert(text("d", bytes: 300), policy: policy(bytes: 1_000), now: now) else {
            Issue.record("refused"); return
        }
        #expect(removed.map(\.text) == ["a"])
        #expect(h.items.compactMap(\.text) == ["d", "c"])
        #expect(h.items.contains { $0.pinned }, "pinned items are never deleted to make room")
        #expect(h.totalBytes == 1_000)
    }

    @Test func refusingKeepsHistoryAsItWas() {
        let start = history([text("b", bytes: 500), text("a", bytes: 400)])
        var h = start
        #expect(h.insert(text("c", bytes: 200), policy: policy(bytes: 1_000, whenFull: .refuseNew), now: now) == .refusedStorageFull)
        #expect(h == start)
        // A copy already in history that moves to the top takes no new room.
        #expect(h.insert(text("a", bytes: 400), policy: policy(bytes: 1_000, whenFull: .refuseNew), now: now) == .added(removed: []))
        #expect(h.items.compactMap(\.text) == ["a", "b"])
    }

    @Test func aCopyLargerThanTheLimitIsRefusedEvenWhenRemovingOldest() {
        let start = history([text("a", bytes: 100)])
        var h = start
        #expect(h.insert(image("huge.png", bytes: 2_000), policy: policy(bytes: 1_000), now: now) == .refusedStorageFull)
        #expect(h == start, "nothing was deleted for a copy that could never fit")
    }

    @Test func pinnedItemsAloneCanFillTheStorage() {
        var h = history([image("p.png", bytes: 900, pinned: true), text("a", bytes: 50)])
        #expect(h.insert(text("b", bytes: 200), policy: policy(bytes: 1_000), now: now) == .refusedStorageFull)
        #expect(h.items.count == 2)
    }

    // MARK: Age

    @Test func oldUnpinnedItemsExpire() {
        let day: TimeInterval = 86_400
        var h = history([text("new", age: day), text("pinned", age: 90 * day, pinned: true), text("old", age: 31 * day)])
        let removed = h.applyLimits(policy: policy(maxAge: ClipboardRetention.expiryAge), now: now)
        #expect(removed.map(\.text) == ["old"])
        #expect(h.items.map(\.text) == ["new", "pinned"])

        var keepAll = history([text("old", age: 400 * day)])
        #expect(keepAll.applyLimits(policy: policy(maxAge: nil), now: now).isEmpty, "automatic deletion off")
    }

    // MARK: Pins

    @Test func pinLimitUnpinsTheLeastRecentlyUsedPin() {
        var h = history([text("new"), text("p2", age: 10, pinned: true), text("p1", age: 20, pinned: true)])
        let result = h.togglePin(id: h.items[0].id, policy: policy(pinned: 2))
        guard case let .pinnedReplacing(unpinned) = result else { Issue.record("\(result)"); return }
        #expect(unpinned.text == "p1")
        #expect(h.items.filter(\.pinned).map(\.text) == ["new", "p2"])
        #expect(h.items.count == 3, "the unpinned item stays in history")
    }

    @Test func pinLimitCanRefuse() {
        var h = history([text("new"), text("p1", pinned: true)])
        #expect(h.togglePin(id: h.items[0].id, policy: policy(pinned: 1, whenFull: .refuseNew)) == .refusedLimit(1))
        #expect(!h.items[0].pinned)
        #expect(h.togglePin(id: h.items[1].id, policy: policy(pinned: 1, whenFull: .refuseNew)) == .unpinned)
        #expect(h.togglePin(id: h.items[0].id, policy: policy(pinned: 1, whenFull: .refuseNew)) == .pinned)
        #expect(h.togglePin(id: UUID(), policy: policy()) == .notFound)
    }

    // MARK: Other edits

    @Test func bumpClearAndRemove() {
        var h = history([text("b"), text("a", pinned: true)])
        h.bump(id: h.items[1].id, now: now.addingTimeInterval(5))
        #expect(h.items.map(\.text) == ["a", "b"])
        #expect(h.items[0].date == now.addingTimeInterval(5))
        #expect(h.remove(id: h.items[1].id)?.text == "b")
        #expect(h.clear(keepPinned: true).isEmpty)
        #expect(h.clear(keepPinned: false).map(\.text) == ["a"])
        #expect(h.items.isEmpty)
    }

    @Test func measuresSizesMissingFromOlderHistory() {
        var h = history([
            ClipboardItem(content: .text("héllo"), date: now, kind: .text),
            ClipboardItem(content: .image(fileName: "x.png", width: 1, height: 1), date: now, kind: .text),
            ClipboardItem(content: .files(["/a", "/bc"]), date: now, kind: .filePath),
            ClipboardItem(content: .color("#FFFFFF"), date: now, kind: .hexColor, bytes: 99),
        ])
        h.measureMissingSizes { $0 == "x.png" ? 4_096 : 0 }
        #expect(h.items.map(\.bytes) == [6, 4_096, 5, 99])
    }

    // MARK: Settings

    @Test func retentionFollowsSettings() {
        var prefs = Preferences()
        #expect(prefs.clipboardDeleteOldItems && prefs.clipboardStorageLimitMB == 500 && prefs.clipboardPinnedLimit == 50)
        #expect(prefs.clipboardWhenFull == .removeOldest && !prefs.clipboardPaused)
        prefs.clipboardStorageLimitMB = 1
        prefs.clipboardDeleteOldItems = false
        prefs.clipboardWhenFull = .refuseNew
        let retention = ClipboardRetention(preferences: prefs)
        #expect(retention.maxTotalBytes == Int64(Preferences.clipboardStorageLimitRange.lowerBound) * 1_000_000, "clamped")
        #expect(retention.maxAge == nil)
        #expect(retention.whenFull == .refuseNew)
        #expect(retention.maxItems == 200 && retention.maxPinned == 50)
    }

    @Test func updatingKeepsOldHistoryUntilAutomaticDeletionIsTurnedOn() throws {
        // Settings saved by 2.0 have no clipboardDeleteOldItems key.
        var json = try JSONParser.parse(String(decoding: Preferences().encoded(), as: UTF8.self))
        json = json.removing("clipboardDeleteOldItems")
        let upgraded = Preferences.decode(Data(JSONFormatter.string(from: json).utf8))
        #expect(!upgraded.clipboardDeleteOldItems)
        #expect(upgraded.clipboardStorageLimitMB == 500, "other new settings take their defaults")

        var chosen = Preferences()
        chosen.clipboardDeleteOldItems = true
        #expect(Preferences.decode(try chosen.encoded()).clipboardDeleteOldItems)
        #expect(Preferences.decode(Data("{}".utf8)).clipboardDeleteOldItems, "a fresh install has it on")
    }

    // MARK: Saved format

    @Test func readsHistorySavedByVersion2() throws {
        let saved = """
        [{"id":"6C0E5A5E-3B1A-4C59-9C38-0D5C7F4C1A11","content":{"text":{"_0":"hello"}},"date":800000000,"pinned":true,"kind":"text"},
         {"id":"7D1F6B6F-4C2B-4D6A-AD49-1E6D8F5D2B22","content":{"image":{"fileName":"A.png","width":3,"height":4}},
          "date":799999000,"sourceBundleID":"com.apple.Safari","pinned":false,"kind":"text"}]
        """
        let items = try #require(ClipboardPersistence.decode(Data(saved.utf8)))
        #expect(items.map(\.text) == ["hello", nil])
        #expect(items[1].imageFileName == "A.png")
        #expect(items.allSatisfy { $0.bytes == nil })
        let roundTrip = try #require(ClipboardPersistence.decode(ClipboardPersistence.encode(items)))
        #expect(roundTrip == items)
    }

    // MARK: Saving

    @Test func theNewestSaveAlwaysWinsAndEverySaveIsWrittenBeforeFlushReturns() throws {
        final class Disk: @unchecked Sendable {
            let lock = NSLock()
            var writes: [Int] = []
            var concurrent = 0
            var overlapped = false
        }
        let disk = Disk()
        let persistence = ClipboardPersistence { data in
            disk.lock.lock()
            disk.concurrent += 1
            if disk.concurrent > 1 { disk.overlapped = true }
            disk.lock.unlock()
            // Larger histories take longer to write, as on disk.
            usleep(UInt32.random(in: 0...2_000))
            let count = ClipboardPersistence.decode(data)?.count ?? -1
            disk.lock.lock()
            disk.writes.append(count)
            disk.concurrent -= 1
            disk.lock.unlock()
        }
        var items: [ClipboardItem] = []
        for n in 1...60 {
            items.insert(text("item \(n)"), at: 0)
            persistence.save(items)
            if n % 7 == 0 { usleep(UInt32.random(in: 0...3_000)) }
        }
        persistence.flush()
        #expect(disk.writes.last == 60, "the last snapshot is on disk once flush returns")
        #expect(disk.writes == disk.writes.sorted(), "an older snapshot never replaces a newer one")
        #expect(!disk.overlapped, "one write at a time")
        #expect(persistence.writtenRevision == 60)
    }

    @Test func aFailedWriteIsRetriedByTheNextSave() {
        final class Flaky: @unchecked Sendable { var fail = true; var written = 0 }
        let flaky = Flaky()
        struct Full: Error {}
        let persistence = ClipboardPersistence { _ in
            if flaky.fail { throw Full() }
            flaky.written += 1
        }
        persistence.save([text("a")])
        persistence.flush()
        #expect(persistence.writtenRevision == 0)
        flaky.fail = false
        persistence.save([text("a")])
        persistence.flush()
        #expect(persistence.writtenRevision == 2 && flaky.written == 1)
    }

    @Test func eachWriteReportsHowItWent() {
        final class Log: @unchecked Sendable { var fail = true; var results: [Bool] = [] }
        let log = Log()
        struct Full: Error {}
        let persistence = ClipboardPersistence(write: { _ in if log.fail { throw Full() } },
                                               onResult: { error in log.results.append(error == nil) })
        persistence.save([text("a")])
        persistence.flush()
        log.fail = false
        persistence.save([text("b")])
        persistence.flush()
        #expect(log.results == [false, true], "the app can say a save failed, then clear it once one works")
    }
}
