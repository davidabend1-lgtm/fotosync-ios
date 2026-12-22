import XCTest
@testable import FotoSyncCore

final class SyncEngineTests: XCTestCase {
    let builder = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: TimeZone(identifier: "UTC")!)

    private func makeEngine(store: InMemoryQueueStore = InMemoryQueueStore(),
                            remote: FakeRemoteStorage = FakeRemoteStorage(),
                            exporter: FakeExporter = FakeExporter(),
                            clock: TestClock = TestClock(),
                            batchSize: Int = 50) -> SyncEngine {
        SyncEngine(store: store, remote: remote, exporter: exporter, pathBuilder: builder,
                   config: .init(batchSize: batchSize, baseRetryDelay: 60),
                   now: { clock.now() })
    }

    func testUploadsEverythingOnce() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let engine = makeEngine(store: store, remote: remote)
        let assets = makeAssets(120)

        try await engine.enqueue(assets)
        let summary = try await engine.run()

        XCTAssertEqual(summary.uploaded, 120)
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 120)
        let files = await remote.files
        XCTAssertEqual(files.count, 120)
        XCTAssertTrue(files.keys.allSatisfy { !$0.hasSuffix(".partial") })
        for asset in assets {
            XCTAssertEqual(files[builder.path(for: asset)], FakeExporter.content(for: asset))
        }
    }

    func testEnqueueTwiceDoesNotDuplicate() async throws {
        let store = InMemoryQueueStore()
        let engine = makeEngine(store: store)
        let assets = makeAssets(10)

        let first = try await engine.enqueue(assets)
        _ = try await engine.run()
        let second = try await engine.enqueue(assets)
        let summary = try await engine.run()

        XCTAssertEqual(first, 10)
        XCTAssertEqual(second, 0)
        XCTAssertEqual(summary.uploaded, 0)
    }

    func testSkipsFilesAlreadyOnNAS() async throws {
        // Datenbank verloren, Dateien liegen aber schon auf dem NAS.
        let remote = FakeRemoteStorage()
        let assets = makeAssets(5)
        for asset in assets {
            await remote.put(FakeExporter.content(for: asset), at: builder.path(for: asset))
        }
        let engine = makeEngine(remote: remote)

        try await engine.enqueue(assets)
        let summary = try await engine.run()

        XCTAssertEqual(summary.skippedAlreadyOnNAS, 5)
        XCTAssertEqual(summary.uploaded, 0)
        let writes = await remote.writeCalls
        XCTAssertEqual(writes, 0)
    }

    func testResumesFromPartialFile() async throws {
        let remote = FakeRemoteStorage()
        let asset = makeAssets(1)[0]
        let content = FakeExporter.content(for: asset)
        let half = content.prefix(content.count / 2)
        await remote.put(Data(half), at: builder.path(for: asset) + ".partial")
        let engine = makeEngine(remote: remote)

        try await engine.enqueue([asset])
        let summary = try await engine.run()

        XCTAssertEqual(summary.resumed, 1)
        XCTAssertEqual(summary.uploaded, 1)
        let files = await remote.files
        XCTAssertEqual(files[builder.path(for: asset)], content)
        let written = await remote.bytesWritten
        XCTAssertEqual(written, content.count - half.count, "nur der Rest wird übertragen")
    }

    func testOversizedPartialIsDiscarded() async throws {
        let remote = FakeRemoteStorage()
        let asset = makeAssets(1)[0]
        let content = FakeExporter.content(for: asset)
        await remote.put(Data(repeating: 9, count: content.count + 10), at: builder.path(for: asset) + ".partial")
        let engine = makeEngine(remote: remote)

        try await engine.enqueue([asset])
        _ = try await engine.run()

        let files = await remote.files
        XCTAssertEqual(files[builder.path(for: asset)], content)
    }

    func testFailingFileDoesNotBlockOthersAndIsRetriedLater() async throws {
        let store = InMemoryQueueStore()
        let clock = TestClock()
        let assets = makeAssets(10)
        let broken = assets[3]
        let exporter = FakeExporter(failingIDs: [broken.id])
        let engine = makeEngine(store: store, exporter: exporter, clock: clock)

        try await engine.enqueue(assets)
        let first = try await engine.run()
        XCTAssertEqual(first.uploaded, 9)
        XCTAssertEqual(first.failed, 1)

        // Vor Ablauf der Wartezeit passiert nichts.
        let second = try await engine.run()
        XCTAssertEqual(second.failed, 0)
        XCTAssertEqual(second.uploaded, 0)

        await exporter.stopFailing(broken.id)
        clock.advance(61)
        let third = try await engine.run()
        XCTAssertEqual(third.uploaded, 1)
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 10)
    }

    func testRetryDelayGrowsAndIsCapped() async {
        let engine = makeEngine()
        let d1 = await engine.retryDelay(attempts: 1)
        let d2 = await engine.retryDelay(attempts: 2)
        let d3 = await engine.retryDelay(attempts: 3)
        let dMax = await engine.retryDelay(attempts: 100)
        XCTAssertEqual(d1, 60)
        XCTAssertEqual(d2, 120)
        XCTAssertEqual(d3, 240)
        XCTAssertEqual(dMax, 24 * 60 * 60)
    }

    func testNewestPhotosGoFirst() async throws {
        let store = InMemoryQueueStore()
        let clock = TestClock()
        let engine = makeEngine(store: store, clock: clock, batchSize: 5)
        let assets = makeAssets(20)

        try await engine.enqueue(assets)
        // Deadline sofort erreicht: nichts passiert.
        let none = try await engine.run(until: clock.now())
        XCTAssertTrue(none.stoppedEarly)
        XCTAssertEqual(none.uploaded, 0)

        let batch = try await store.nextBatch(limit: 3, now: clock.now())
        XCTAssertEqual(batch.map(\.asset.id), [assets[19].id, assets[18].id, assets[17].id])
    }

    func testRecoversEntriesStuckInUploadingAfterCrash() async throws {
        let store = InMemoryQueueStore()
        let asset = makeAssets(1)[0]
        _ = try await store.insertIfMissing([
            QueueEntry(asset: asset, remotePath: builder.path(for: asset), state: .uploading),
        ])
        let engine = makeEngine(store: store)

        let summary = try await engine.run()

        XCTAssertEqual(summary.uploaded, 1)
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 1)
    }

    /// Großer Bestand mit vielen Verbindungsabbrüchen und vielen kurzen Läufen.
    /// Am Ende muss jedes Foto genau einmal und vollständig auf dem NAS liegen.
    func testLargeLibraryWithFlakyNetworkAndShortRuns() async throws {
        let count = 20_000
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage(seed: 42)
        await remote.setWriteFailureRate(0.1)
        let clock = TestClock()
        let engine = makeEngine(store: store, remote: remote, clock: clock, batchSize: 50)
        let assets = makeAssets(count)

        try await engine.enqueue(assets)

        var runs = 0
        while true {
            runs += 1
            XCTAssertLessThan(runs, 500, "Sync kommt nicht zum Ende")
            // Jeder Lauf arbeitet alles ab, was gerade dran ist. Fehlgeschlagene
            // Dateien warten, bis ihre Wartezeit vorbei ist.
            let summary = try await engine.run(until: clock.now().addingTimeInterval(3600))
            let stats = try await store.stats()
            if stats.done == count { break }
            XCTAssertFalse(summary.stoppedEarly)
            // Zeit vergehen lassen, damit fehlgeschlagene Dateien wieder dran sind.
            clock.advance(25 * 60 * 60)
        }

        let files = await remote.files
        XCTAssertEqual(files.count, count, "keine Duplikate, keine Reste")
        XCTAssertTrue(files.keys.allSatisfy { !$0.hasSuffix(".partial") })
        for asset in assets {
            XCTAssertEqual(files[builder.path(for: asset)], FakeExporter.content(for: asset))
        }
    }

    func testCancellationLeavesQueueConsistent() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let engine = makeEngine(store: store, remote: remote, batchSize: 10)
        let assets = makeAssets(2_000)
        try await engine.enqueue(assets)

        let task = Task { try await engine.run() }
        try await Task.sleep(nanoseconds: 5_000_000)
        task.cancel()
        _ = try? await task.value

        // Nach dem Abbruch hängt nichts auf "uploading", ein neuer Lauf macht alles fertig.
        _ = try await engine.run()
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 2_000)
        XCTAssertEqual(stats.uploading, 0)
        let files = await remote.files
        XCTAssertEqual(files.count, 2_000)
    }

    func testPrefetchedExportsAreUsedOnceAndCleanedUp() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let exporter = FakeExporter(failingIDs: [makeAssets(30)[7].id])
        let engine = SyncEngine(store: store, remote: remote, exporter: exporter,
                                pathBuilder: builder, config: .init(batchSize: 10))
        try await engine.enqueue(makeAssets(30))
        let summary = try await engine.run()
        XCTAssertEqual(summary.uploaded, 29)
        XCTAssertEqual(summary.failed, 1)
        let exports = await exporter.exportCount
        XCTAssertEqual(exports, 30, "jede Datei genau einmal exportiert")
        XCTAssertEqual(exporter.leftoverFiles(), 0)
    }

    func testParallelWorkersUploadEverythingExactlyOnce() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let exporter = FakeExporter(failingIDs: [makeAssets(200)[13].id])
        // Drei Verbindungen zum selben (gefälschten) NAS.
        let engine = SyncEngine(store: store, remote: remote, extraRemotes: [remote, remote],
                                exporter: exporter, pathBuilder: builder, config: .init(batchSize: 20))
        let assets = makeAssets(200)
        try await engine.enqueue(assets)
        let summary = try await engine.run()
        XCTAssertEqual(summary.uploaded, 199)
        XCTAssertEqual(summary.failed, 1)
        let exports = await exporter.exportCount
        XCTAssertEqual(exports, 200, "jede Datei genau einmal exportiert")
        XCTAssertEqual(exporter.leftoverFiles(), 0)
        let files = await remote.files
        XCTAssertEqual(files.count, 199)
        XCTAssertTrue(files.keys.allSatisfy { !$0.hasSuffix(".partial") })
        for asset in assets where asset.id != assets[13].id {
            XCTAssertEqual(files[builder.path(for: asset)], FakeExporter.content(for: asset))
        }
    }

    /// Bei Latenz pro Datei (WLAN, NAS) müssen drei Verbindungen deutlich schneller sein als eine.
    func testParallelWorkersAreFasterWithLatency() async throws {
        func measure(connections: Int) async throws -> TimeInterval {
            let store = InMemoryQueueStore()
            let remote = FakeRemoteStorage()
            // Wartezeit deutlich über dem Rechenaufwand pro Datei, sonst misst der Test auf
            // ausgelasteten CI-Rechnern den Prozessor statt der Verbindungen.
            await remote.setWriteDelay(milliseconds: 80)
            let engine = SyncEngine(store: store, remote: remote,
                                    extraRemotes: Array(repeating: remote, count: connections - 1),
                                    exporter: FakeExporter(), pathBuilder: builder, config: .init(batchSize: 30))
            try await engine.enqueue(makeAssets(60))
            let start = Date()
            let summary = try await engine.run()
            XCTAssertEqual(summary.uploaded, 60)
            return Date().timeIntervalSince(start)
        }
        let single = try await measure(connections: 1)
        let triple = try await measure(connections: 3)
        print("Parallel: 1 Verbindung \(single)s, 3 Verbindungen \(triple)s")
        XCTAssertLessThan(triple, single / 2, "drei Verbindungen sollen mindestens doppelt so schnell sein")
    }

    /// Mit Ordnerliste nur eine Rückfrage pro neuer Datei (Prüfung nach dem Upload).
    func testDirectoryListingSavesLookups() async throws {
        for listing in [true, false] {
            let store = InMemoryQueueStore()
            let remote = FakeRemoteStorage()
            await remote.setSupportsListing(listing)
            let engine = SyncEngine(store: store, remote: remote, exporter: FakeExporter(),
                                    pathBuilder: builder, config: .init(batchSize: 10))
            let assets = makeAssets(30)
            // Eines liegt schon vollständig auf dem NAS, eines halb.
            await remote.put(FakeExporter.content(for: assets[3]), at: builder.path(for: assets[3]))
            let half = FakeExporter.content(for: assets[5])
            await remote.put(half.prefix(half.count / 2), at: builder.path(for: assets[5]) + ".partial")
            try await engine.enqueue(assets)
            let summary = try await engine.run()
            XCTAssertEqual(summary.uploaded, 29)
            XCTAssertEqual(summary.skippedAlreadyOnNAS, 1)
            XCTAssertEqual(summary.resumed, 1)
            let files = await remote.files
            for asset in assets {
                XCTAssertEqual(files[builder.path(for: asset)], FakeExporter.content(for: asset))
            }
            let stats = await remote.statCalls
            if listing {
                XCTAssertLessThanOrEqual(stats, 29 + 4, "mit Ordnerliste kaum Rückfragen")
            } else {
                XCTAssertEqual(stats, 30 + 29 + 29)
            }
        }
    }

    func testParallelWorkersStopCleanlyOnCancel() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let exporter = FakeExporter()
        let engine = SyncEngine(store: store, remote: remote, extraRemotes: [remote, remote],
                                exporter: exporter, pathBuilder: builder, config: .init(batchSize: 50))
        try await engine.enqueue(makeAssets(500))
        let task = Task { try await engine.run() }
        try await Task.sleep(nanoseconds: 5_000_000)
        task.cancel()
        _ = try? await task.value
        _ = try await engine.run()
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 500)
        XCTAssertEqual(stats.uploading, 0)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(exporter.leftoverFiles(), 0)
    }

    func testStoppingDiscardsPrefetchedExport() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let exporter = FakeExporter()
        let engine = SyncEngine(store: store, remote: remote, exporter: exporter,
                                pathBuilder: builder, config: .init(batchSize: 50))
        try await engine.enqueue(makeAssets(200))
        let task = Task { try await engine.run() }
        try await Task.sleep(nanoseconds: 3_000_000)
        task.cancel()
        _ = try? await task.value
        XCTAssertEqual(exporter.leftoverFiles(), 0, "kein Export bleibt liegen")
        _ = try await engine.run()
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 200)
        XCTAssertEqual(exporter.leftoverFiles(), 0)
    }

    // MARK: - NAS nicht erreichbar / gelöschte Fotos

    func testDoesNotStartWhenNASUnreachable() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        await remote.setAvailable(false)
        let engine = makeEngine(store: store, remote: remote)
        try await engine.enqueue(makeAssets(20))

        do {
            _ = try await engine.run()
            XCTFail("Lauf hätte abbrechen müssen")
        } catch let error as SyncError {
            guard case .remoteUnavailable = error else { return XCTFail("falscher Fehler: \(error)") }
        }
        let stats = try await store.stats()
        XCTAssertEqual(stats.pending, 20, "kein Eintrag darf als Fehler markiert werden")
        XCTAssertEqual(stats.failed, 0)
    }

    func testConnectionLossMidRunKeepsEntriesPendingAndResumesLater() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        await remote.setDisconnectAfterWrites(5)
        let engine = makeEngine(store: store, remote: remote)
        try await engine.enqueue(makeAssets(30))

        do {
            _ = try await engine.run()
            XCTFail("Lauf hätte abbrechen müssen")
        } catch SyncError.remoteUnavailable {}

        var stats = try await store.stats()
        XCTAssertEqual(stats.done, 5)
        XCTAssertEqual(stats.failed, 0, "Verbindungsabbruch ist kein Fehler der Datei")
        XCTAssertEqual(stats.pending, 25)

        // Wieder zu Hause: alles läuft durch.
        await remote.setDisconnectAfterWrites(nil)
        await remote.setAvailable(true)
        _ = try await engine.run()
        stats = try await store.stats()
        XCTAssertEqual(stats.done, 30)
        let files = await remote.files
        XCTAssertEqual(files.count, 30)
    }

    func testDeletedPhotoIsSkippedNotRetried() async throws {
        let store = InMemoryQueueStore()
        let clock = TestClock()
        let assets = makeAssets(5)
        let engine = makeEngine(store: store, exporter: FakeExporter(goneIDs: [assets[2].id]), clock: clock)

        try await engine.enqueue(assets)
        let first = try await engine.run()
        XCTAssertEqual(first.uploaded, 4)
        XCTAssertEqual(first.skipped, 1)
        XCTAssertEqual(first.failed, 0)

        clock.advance(48 * 60 * 60)
        let second = try await engine.run()
        XCTAssertEqual(second.skipped, 0, "übersprungene Fotos werden nicht erneut versucht")
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 4)
        XCTAssertEqual(stats.skipped, 1)
        XCTAssertEqual(stats.relevantTotal, 4)
    }

    /// Grosse Videos, deren Upload still abbricht (nur halb angekommen): wird sofort
    /// fortgesetzt statt als Fehler markiert.
    func testSilentlyTruncatedLargeUploadsAreCompleted() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        await remote.setSilentTruncateEvery(2)
        let exporter = FakeExporter()
        let assets = makeAssets(6)
        for asset in assets.prefix(3) {
            await exporter.setSize(8 * 1024 * 1024 + 123, for: asset.id) // ~8 MB „Video“
        }
        let engine = makeEngine(store: store, remote: remote, exporter: exporter)
        try await engine.enqueue(assets)
        let summary = try await engine.run()

        XCTAssertEqual(summary.failed, 0)
        XCTAssertEqual(summary.uploaded, 6)
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 6)
        let files = await remote.files
        for asset in assets.prefix(3) {
            XCTAssertEqual(files[builder.path(for: asset)]?.count, 8 * 1024 * 1024 + 123)
        }
        XCTAssertTrue(files.keys.allSatisfy { !$0.hasSuffix(".partial") })
        XCTAssertGreaterThan(summary.bytesTransferred, Int64(3 * 8 * 1024 * 1024))
    }

    func testErrorTextsAreReadableGerman() {
        let text = ErrorText.describe(SyncError.sizeMismatch(path: "a.partial"))
        XCTAssertFalse(text.contains("sizeMismatch"))
        XCTAssertEqual(ErrorText.readable("sizeMismatch(path: \"x\")"), text)
        XCTAssertEqual(ErrorText.readable("Foto wurde gelöscht."), "Foto wurde gelöscht.")
    }

    func testDoesNotReuploadPhotosFromNumberedMonthFolders() async throws {
        // Früher "2027/03", jetzt "2027/Mär2027": vorhandene Fotos nicht doppelt hochladen.
        let remote = FakeRemoteStorage()
        let assets = makeAssets(6)
        for asset in assets.prefix(4) {
            await remote.put(FakeExporter.content(for: asset), at: builder.path(for: asset))
        }
        let named = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: TimeZone(identifier: "UTC")!,
                                      monthStyle: .name, language: "de")
        let engine = SyncEngine(store: InMemoryQueueStore(), remote: remote, exporter: FakeExporter(),
                                pathBuilder: named)
        try await engine.enqueue(assets)
        let summary = try await engine.run()

        XCTAssertEqual(summary.skippedAlreadyOnNAS, 4)
        XCTAssertEqual(summary.uploaded, 2)
        let files = await remote.files
        XCTAssertEqual(files.count, 6)
        for asset in assets.suffix(2) {
            XCTAssertNotNil(files[named.path(for: asset)])
        }
    }

    func testDoesNotReuploadPhotosAfterFileNameStyleChange() async throws {
        // Andere Art von Dateinamen im selben Ordner: vorhandene Fotos nicht doppelt hochladen.
        let remote = FakeRemoteStorage()
        let assets = makeAssets(5)
        for asset in assets.prefix(3) {
            await remote.put(FakeExporter.content(for: asset), at: builder.path(for: asset))
        }
        let readable = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: TimeZone(identifier: "UTC")!,
                                         nameStyle: .readableDate)
        let engine = SyncEngine(store: InMemoryQueueStore(), remote: remote, exporter: FakeExporter(),
                                pathBuilder: readable)
        try await engine.enqueue(assets)
        let summary = try await engine.run()

        XCTAssertEqual(summary.skippedAlreadyOnNAS, 3)
        XCTAssertEqual(summary.uploaded, 2)
        let files = await remote.files
        XCTAssertEqual(files.count, 5)
        for asset in assets.suffix(2) {
            XCTAssertNotNil(files[readable.path(for: asset)])
        }
    }

    func testDoesNotReuploadFilesAfterLanguageChange() async throws {
        // Früher "Dateien" und "Kontakte" (Deutsch), jetzt "Files"/"Contacts": nicht doppelt hochladen.
        let remote = FakeRemoteStorage()
        let utc = TimeZone(identifier: "UTC")!
        let german = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: utc, language: "de")
        let english = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: utc, language: "en")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let file = AssetDescriptor(id: "file:k:1:2:Rechnung.pdf", creationDate: date,
                                   originalFilename: "Downloads/Rechnung.pdf")
        let contacts = AssetDescriptor(id: "contacts:abc", creationDate: date, originalFilename: "Kontakte_2027-01-15.vcf")
        let newFile = AssetDescriptor(id: "file:k:1:2:Neu.pdf", creationDate: date,
                                      originalFilename: "Downloads/Neu.pdf")
        await remote.put(FakeExporter.content(for: file), at: german.path(for: file))
        await remote.put(FakeExporter.content(for: contacts), at: german.path(for: contacts))
        XCTAssertEqual(german.path(for: file), "Fotos/Test/Dateien/Downloads/Rechnung.pdf")
        XCTAssertEqual(english.path(for: file), "Fotos/Test/Files/Downloads/Rechnung.pdf")

        let engine = SyncEngine(store: InMemoryQueueStore(), remote: remote, exporter: FakeExporter(),
                                pathBuilder: english)
        try await engine.enqueue([file, contacts, newFile])
        let summary = try await engine.run()

        XCTAssertEqual(summary.skippedAlreadyOnNAS, 2)
        XCTAssertEqual(summary.uploaded, 1)
        let files = await remote.files
        XCTAssertNotNil(files["Fotos/Test/Files/Downloads/Neu.pdf"])
        XCTAssertNil(files["Fotos/Test/Files/Downloads/Rechnung.pdf"])
        XCTAssertNil(files["Fotos/Test/Contacts/Kontakte_2027-01-15.vcf"])
    }

    func testDifferentSizeInOldFolderIsUploadedAgain() async throws {
        let remote = FakeRemoteStorage()
        let asset = makeAssets(1)[0]
        await remote.put(Data("kaputt".utf8), at: builder.path(for: asset))
        let named = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: TimeZone(identifier: "UTC")!,
                                      monthStyle: .name, language: "en")
        let engine = SyncEngine(store: InMemoryQueueStore(), remote: remote, exporter: FakeExporter(),
                                pathBuilder: named)
        try await engine.enqueue([asset])
        let summary = try await engine.run()
        XCTAssertEqual(summary.uploaded, 1)
        let files = await remote.files
        XCTAssertEqual(files[named.path(for: asset)], FakeExporter.content(for: asset))
    }

    func testSetsCaptureDateOnNAS() async throws {
        let remote = FakeRemoteStorage()
        let engine = makeEngine(remote: remote)
        let assets = makeAssets(3)
        try await engine.enqueue(assets)
        _ = try await engine.run()
        let dates = await remote.fileDates
        for asset in assets {
            XCTAssertEqual(dates[builder.path(for: asset)], asset.creationDate)
        }
    }

    func testFullNASStopsWithoutMarkingFilesFailed() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        await remote.setStorageFull(true)
        let exporter = FakeExporter()
        let engine = makeEngine(store: store, remote: remote, exporter: exporter)
        try await engine.enqueue(makeAssets(30))
        do {
            _ = try await engine.run()
            XCTFail("Der Lauf muss bei vollem NAS enden")
        } catch SyncError.remoteFull {}
        var stats = try await store.stats()
        XCTAssertEqual(stats.failed, 0)
        XCTAssertEqual(stats.pending, 30)
        XCTAssertEqual(exporter.leftoverFiles(), 0)
        let exports = await exporter.exportCount
        XCTAssertLessThan(exports, 5)

        // Platz geschaffen: alles geht weiter.
        await remote.setStorageFull(false)
        let summary = try await engine.run()
        XCTAssertEqual(summary.uploaded, 30)
        stats = try await store.stats()
        XCTAssertEqual(stats.done, 30)
    }

    func testChangedEditReplacesOldFileOnNAS() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let exporter = FakeExporter()
        let edit = AssetDescriptor(id: "a#edit", creationDate: Date(timeIntervalSince1970: 1_600_000_000),
                                   originalFilename: "IMG_1.JPG")
        await exporter.setSize(100, for: edit.id)
        let engine = makeEngine(store: store, remote: remote, exporter: exporter)
        try await engine.enqueue([edit])
        _ = try await engine.run()

        await exporter.setSize(250, for: edit.id)
        try await store.update(QueueEntry(asset: edit, remotePath: builder.path(for: edit), state: .pending))
        let summary = try await engine.run()
        XCTAssertEqual(summary.uploaded, 1)
        let files = await remote.files
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files[builder.path(for: edit)]?.count, 250)
    }

    func testMostlyFailedIgnoresSingleErrors() {
        var summary = RunSummary()
        summary.failed = 3
        XCTAssertFalse(summary.mostlyFailed)
        summary.failed = 40
        XCTAssertTrue(summary.mostlyFailed)
        summary.uploaded = 500
        XCTAssertFalse(summary.mostlyFailed)
    }
}
