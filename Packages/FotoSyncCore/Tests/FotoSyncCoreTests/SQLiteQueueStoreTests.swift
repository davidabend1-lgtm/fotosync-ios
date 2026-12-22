#if canImport(SQLite3)
import XCTest
@testable import FotoSyncCore

final class SQLiteQueueStoreTests: XCTestCase {
    private var url: URL!

    override func setUp() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-\(UUID().uuidString).sqlite")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    private func entry(_ i: Int, state: EntryState = .pending) -> QueueEntry {
        let asset = makeAssets(i + 1)[i]
        return QueueEntry(asset: asset, remotePath: "Fotos/\(i)", state: state)
    }

    func testInsertIsIdempotentAndSurvivesReopen() async throws {
        do {
            let store = try SQLiteQueueStore(url: url)
            let first = try await store.insertIfMissing((0..<100).map { entry($0) })
            let second = try await store.insertIfMissing((0..<150).map { entry($0) })
            XCTAssertEqual(first, 100)
            XCTAssertEqual(second, 50)
        }
        let reopened = try SQLiteQueueStore(url: url)
        let stats = try await reopened.stats()
        XCTAssertEqual(stats.pending, 150)
    }

    func testAuditEntriesAndRequeue() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing([entry(0, state: .done), entry(1, state: .done), entry(2)])
        _ = try await store.insertIfMissing([
            QueueEntry(asset: AssetDescriptor(id: "file:k:1:2:a.pdf", creationDate: Date(), originalFilename: "O/a.pdf"),
                       remotePath: "x/a.pdf", state: .done),
            QueueEntry(asset: AssetDescriptor(id: "contacts:1", creationDate: Date(), originalFilename: "K.vcf"),
                       remotePath: "x/k.vcf", state: .done),
        ])
        let first = entry(0).asset.id, second = entry(1).asset.id, open = entry(2).asset.id
        try await store.recordFingerprint(Fingerprint(id: first, size: 7, sha256: "ab"))

        let entries = try await store.doneAuditEntries()
        XCTAssertEqual(Set(entries.map(\.asset.id)), [first, second])
        XCTAssertEqual(entries.first { $0.asset.id == first }?.fingerprint?.size, 7)
        XCTAssertNil(entries.first { $0.asset.id == second }?.fingerprint)

        let changed = try await store.requeue([first, open, "unbekannt"])
        XCTAssertEqual(changed, 1)
        let stats = try await store.stats()
        XCTAssertEqual(stats.pending, 2)
        XCTAssertEqual(stats.done, 3)
    }

    func testRemoveUnsentPhotosKeepsDoneFilesAndNewer() async throws {
        let store = try SQLiteQueueStore(url: url)
        // entry(i) wurde 1_600_000_000 + i * 60 aufgenommen.
        _ = try await store.insertIfMissing((0..<10).map { entry($0) })
        var done = entry(1); done.state = .done
        var failed = entry(2); failed.state = .failed(retryAfter: Date())
        try await store.update(done)
        try await store.update(failed)
        let old = Date(timeIntervalSince1970: 1_500_000_000)
        let file = QueueEntry(asset: AssetDescriptor(id: "file:k:1:2:a.pdf", creationDate: old,
                                                     originalFilename: "Ordner/a.pdf"),
                              remotePath: "x/a.pdf", state: .pending)
        let contacts = QueueEntry(asset: AssetDescriptor(id: "contacts:1", creationDate: old,
                                                         originalFilename: "Kontakte.vcf"),
                                  remotePath: "x/k.vcf", state: .pending)
        _ = try await store.insertIfMissing([file, contacts])

        let removed = try await store.removeUnsentPhotos(createdBefore: Date(timeIntervalSince1970: 1_600_000_000 + 5 * 60))
        XCTAssertEqual(removed, 4) // 0, 2 (Fehler), 3, 4; 1 ist schon gesichert
        let ids = try await store.allIdentifiers()
        XCTAssertTrue(ids.contains(entry(1).asset.id))
        XCTAssertFalse(ids.contains(entry(2).asset.id))
        XCTAssertTrue(ids.contains(entry(5).asset.id))
        XCTAssertTrue(ids.contains(file.asset.id))
        XCTAssertTrue(ids.contains(contacts.asset.id))
        let stats = try await store.stats()
        XCTAssertEqual(stats.pending, 7)
        XCTAssertEqual(stats.done, 1)
    }

    func testRemoveUnsentPhotosNotInFilter() async throws {
        let store = try SQLiteQueueStore(url: url)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        func make(_ id: String) -> QueueEntry {
            QueueEntry(asset: AssetDescriptor(id: id, creationDate: date, originalFilename: "a.jpg"),
                       remotePath: "x/" + id, state: .pending)
        }
        _ = try await store.insertIfMissing(["keep", "keep#live", "drop", "drop#edit", "sent",
                                             "file:k:1:2:a.pdf", "contacts:1"].map(make))
        var sent = make("sent"); sent.state = .done
        try await store.update(sent)
        let removed = try await store.removeUnsentPhotos(notIn: ["keep"])
        XCTAssertEqual(removed, 2)
        let remaining = try await store.allIdentifiers()
        XCTAssertEqual(remaining, ["keep", "keep#live", "sent", "file:k:1:2:a.pdf", "contacts:1"])
    }

    func testDoneIdentifiersInRemoteFolder() async throws {
        let store = try SQLiteQueueStore(url: url)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        func make(_ id: String, _ path: String, done: Bool) -> QueueEntry {
            QueueEntry(asset: AssetDescriptor(id: id, creationDate: date, originalFilename: "a.jpg"),
                       remotePath: path, state: done ? .done : .pending)
        }
        _ = try await store.insertIfMissing([
            make("a", "F/A/2027/03/x.jpg", done: true),
            make("b", "F/A/2027/03/y.jpg", done: false),
            make("c", "F/A/2027/03/sub/z.jpg", done: true),
            make("d", "F/A/2027/031/w.jpg", done: true),
        ])
        let names = try await store.doneIdentifiers(inRemoteFolder: "F/A/2027/03")
        XCTAssertEqual(names, ["x.jpg": "a"])
    }

    func testRemotePathsForDeletionCheck() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing((0..<3).map { entry($0) })
        let ids = makeAssets(3).map(\.id)
        let paths = try await store.remotePaths(for: [ids[0], ids[2], "unbekannt"])
        XCTAssertEqual(paths, [ids[0]: "Fotos/0", ids[2]: "Fotos/2"])
    }

    func testDoneIDsOnlyListsFinishedUploads() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing((0..<3).map { entry($0) })
        var done = entry(1); done.state = .done
        try await store.update(done)
        var skipped = entry(2); skipped.state = .skipped
        try await store.update(skipped)
        let ids = makeAssets(3).map(\.id)
        let result = try await store.doneIDs(among: ids + ["unbekannt"])
        XCTAssertEqual(result, [ids[1]])
    }

    func testAllAssetsLeavesOutSkipped() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing([entry(0), entry(1, state: .done), entry(2, state: .skipped)])
        let assets = try await store.allAssets()
        XCTAssertEqual(Set(assets.map(\.id)), [entry(0).asset.id, entry(1).asset.id])
        XCTAssertEqual(assets.first { $0.id == entry(1).asset.id }?.originalFilename, entry(1).asset.originalFilename)
    }

    func testAllIdentifiersListsEveryEntry() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing((0..<5).map { entry($0) })
        var done = entry(1); done.state = .done
        try await store.update(done)
        let ids = try await store.allIdentifiers()
        XCTAssertEqual(ids, Set((0..<5).map { entry($0).asset.id }))
    }

    func testRoundTripOfAllFields() async throws {
        let store = try SQLiteQueueStore(url: url)
        var e = entry(3)
        _ = try await store.insertIfMissing([e])
        e.state = .failed(retryAfter: Date(timeIntervalSince1970: 1_000))
        e.attempts = 2
        e.lastError = "Zeitüberschreitung"
        try await store.update(e)

        let batch = try await store.nextBatch(limit: 10, now: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(batch, [e])
        let notYet = try await store.nextBatch(limit: 10, now: Date(timeIntervalSince1970: 500))
        XCTAssertTrue(notYet.isEmpty)
    }

    func testRetryFailedNowMakesFailedEntriesDue() async throws {
        let store = try SQLiteQueueStore(url: url)
        let future = Date().addingTimeInterval(3600)
        _ = try await store.insertIfMissing([entry(0, state: .failed(retryAfter: future)), entry(1, state: .done)])
        let before = try await store.nextBatch(limit: 10, now: Date())
        XCTAssertTrue(before.isEmpty)
        let changed = try await store.retryFailedNow()
        XCTAssertEqual(changed, 1)
        let after = try await store.nextBatch(limit: 10, now: Date())
        XCTAssertEqual(after.map(\.remotePath), ["Fotos/0"])
    }

    func testSkippedStateRoundTrip() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing([entry(0, state: .skipped), entry(1)])
        let stats = try await store.stats()
        XCTAssertEqual(stats.skipped, 1)
        XCTAssertEqual(stats.pending, 1)
        let batch = try await store.nextBatch(limit: 10, now: Date())
        XCTAssertEqual(batch.map(\.remotePath), ["Fotos/1"])
    }

    func testNewestFirstAndResetInterrupted() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing([entry(0), entry(1, state: .uploading), entry(2, state: .done)])

        let before = try await store.nextBatch(limit: 10, now: Date())
        XCTAssertEqual(before.map(\.remotePath), ["Fotos/0"])

        let reset = try await store.resetInterrupted()
        XCTAssertEqual(reset, 1)
        let after = try await store.nextBatch(limit: 10, now: Date())
        XCTAssertEqual(after.map(\.remotePath), ["Fotos/1", "Fotos/0"])
    }

    func testEngineWithSQLiteStore() async throws {
        let store = try SQLiteQueueStore(url: url)
        let remote = FakeRemoteStorage(seed: 7)
        await remote.setWriteFailureRate(0.2)
        let clock = TestClock()
        let builder = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: TimeZone(identifier: "UTC")!)
        let engine = SyncEngine(store: store, remote: remote, exporter: FakeExporter(),
                                pathBuilder: builder, config: .init(batchSize: 25),
                                now: { clock.now() })
        try await engine.enqueue(makeAssets(500))

        for _ in 0..<50 {
            _ = try await engine.run()
            if try await store.stats().done == 500 { break }
            clock.advance(25 * 60 * 60)
        }
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 500)
        let files = await remote.files
        XCTAssertEqual(files.count, 500)
    }

    func testRecentDonePhotoIDsNewestFirstOnlyOriginals() async throws {
        let store = try SQLiteQueueStore(url: url)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func make(_ id: String, minutes: Double, state: EntryState) -> QueueEntry {
            QueueEntry(asset: AssetDescriptor(id: id, creationDate: date.addingTimeInterval(minutes * 60),
                                              originalFilename: "x"),
                       remotePath: "Fotos/" + id, state: state)
        }
        _ = try await store.insertIfMissing([
            make("a/L0/001", minutes: 1, state: .done),
            make("b/L0/001", minutes: 3, state: .done),
            make("b/L0/001#live", minutes: 3, state: .done),
            make("c/L0/001", minutes: 5, state: .pending),
            make("file:k:1:2:x.pdf", minutes: 9, state: .done),
            make("contacts:2026", minutes: 9, state: .done),
            make("d/L0/001", minutes: 2, state: .done),
        ])
        let ids = try await store.recentDonePhotoIDs(limit: 2)
        XCTAssertEqual(ids, ["b/L0/001", "d/L0/001"])
        let all = try await store.recentDonePhotoIDs()
        XCTAssertEqual(all, ["b/L0/001", "d/L0/001", "a/L0/001"])
        let done = try await store.doneOriginalPhotoIDs()
        XCTAssertEqual(done, ["a/L0/001", "b/L0/001", "d/L0/001"])
    }

    func testRequeueOnlyTouchesDoneAndSkipped() async throws {
        let store = try SQLiteQueueStore(url: url)
        _ = try await store.insertIfMissing([entry(0, state: .done), entry(1, state: .skipped),
                                             entry(2, state: .failed(retryAfter: .distantFuture)), entry(3, state: .done)])
        let skipped = try await store.skippedIdentifiers()
        XCTAssertEqual(skipped, [entry(1).asset.id])
        let changed = try await store.requeue([entry(0), entry(1), entry(2)].map(\.asset.id) + ["fehlt"])
        XCTAssertEqual(changed, 2)
        var stats = try await store.stats()
        XCTAssertEqual(stats.pending, 2)
        XCTAssertEqual(stats.failed, 1)
        XCTAssertEqual(stats.done, 1)
        let all = try await store.requeueAllDone()
        XCTAssertEqual(all, 1)
        stats = try await store.stats()
        XCTAssertEqual(stats.done, 0)
        XCTAssertEqual(stats.pending, 3)
    }
}
#endif
