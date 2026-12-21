import XCTest
@testable import FotoSyncCore

final class BackupAuditTests: XCTestCase {
    private struct NASDown: Error {}

    private let builder = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: TimeZone(identifier: "UTC")!, monthStyle: .name, language: "de")

    private func entry(_ i: Int, size: Int64? = 10, sha: String = "ok") -> AuditEntry {
        let asset = AssetDescriptor(id: "id-\(i)", creationDate: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)),
                                    originalFilename: "IMG_\(i).HEIC")
        return AuditEntry(asset: asset, remotePath: builder.path(for: asset),
                          fingerprint: size.map { Fingerprint(id: asset.id, size: $0, sha256: sha) })
    }

    /// NAS mit diesen Dateien (Pfad → Grösse); der Hauptordner existiert immer, wenn `root`.
    private func auditor(_ files: [String: Int64], root: Bool = true, sha: String = "ok") -> BackupAuditor {
        BackupAuditor(pathBuilder: builder, list: { folder in
            var found: [String: Int64] = [:]
            var exists = root && folder == "Fotos"
            for (path, size) in files where path.hasPrefix(folder + "/") {
                exists = true
                let rest = String(path.dropFirst(folder.count + 1))
                if !rest.contains("/") { found[rest] = size }
            }
            return exists ? found : nil
        }, checksum: { _ in sha })
    }

    func testHealthyBackup() async throws {
        let entries = (0..<120).map { entry($0) }
        // Gross-/Kleinschreibung der Dateinamen ist egal; Ordner fragt die Prüfung wie gespeichert ab.
        let lowered = Dictionary(uniqueKeysWithValues: entries.map { e -> (String, Int64) in
            let dir = (e.remotePath as NSString).deletingLastPathComponent
            return (dir + "/" + (e.remotePath as NSString).lastPathComponent.lowercased(), 10)
        })
        let report = try await auditor(lowered).run(entries, sampleSize: 5)
        XCTAssertTrue(report.isHealthy)
        XCTAssertEqual(report.checked, 120)
        XCTAssertEqual(report.intact, 120)
        XCTAssertEqual(report.contentChecked, 5)
    }

    func testMissingEmptyAndChanged() async throws {
        let e = (0..<5).map { entry($0) } + [entry(5, size: nil), entry(6, size: nil)]
        let files: [String: Int64] = [
            e[0].remotePath: 10,  // gut
            e[2].remotePath: 0,   // leer: neu sichern
            e[3].remotePath: 11,  // verändert: nie überschreiben
            e[4].remotePath: 10,
            e[5].remotePath: 99,  // Grösse unbekannt: vorhanden genügt
        ]
        let report = try await auditor(files).run(e, sampleSize: 0)
        XCTAssertEqual(Set(report.missing.map(\.asset.id)), ["id-1", "id-2", "id-6"])
        XCTAssertEqual(report.changed.map(\.asset.id), ["id-3"])
        XCTAssertEqual(report.intact, 3)
    }

    func testFindsFileUnderOtherFolderStyle() async throws {
        let e = entry(0)
        let other = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: TimeZone(identifier: "UTC")!, monthStyle: .number, language: "de")
        let report = try await auditor([other.path(for: e.asset): 10]).run([e], sampleSize: 0)
        XCTAssertTrue(report.isHealthy)
    }

    func testSampleDetectsDamagedContent() async throws {
        let e = entry(0)
        let report = try await auditor([e.remotePath: 10], sha: "kaputt").run([e], sampleSize: 3)
        XCTAssertEqual(report.changed, [e])
        XCTAssertEqual(report.intact, 0)
        XCTAssertTrue(report.missing.isEmpty)
    }

    /// USB-Speicher abgezogen: nicht alles als fehlend melden.
    func testMissingRootIsAnError() async throws {
        do {
            _ = try await auditor([:], root: false).run([entry(0)])
            XCTFail("Fehler erwartet")
        } catch {
            XCTAssertEqual(error as? AuditError, .rootMissing("Fotos"))
        }
    }

    /// NAS antwortet mit einem Fehler: Prüfung endet, nichts gilt als fehlend.
    func testListingErrorIsNotMissing() async throws {
        let broken = BackupAuditor(pathBuilder: builder, list: { folder in
            if folder == "Fotos" { return [:] }
            throw NASDown()
        }, checksum: { _ in nil })
        do {
            _ = try await broken.run([entry(0)])
            XCTFail("Fehler erwartet")
        } catch { XCTAssertTrue(error is NASDown) }
    }

    func testHistoryKeepsNewestAndRoundTrips() {
        var history = BackupHistory()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<(BackupHistory.limit + 5) {
            let d = base.addingTimeInterval(Double(i) * 60)
            history.add(BackupRecord(trigger: "nightly", start: d, end: d.addingTimeInterval(30),
                                     outcome: .complete, uploaded: 1, bytes: 100))
        }
        XCTAssertEqual(history.records.count, BackupHistory.limit)
        XCTAssertGreaterThan(history.records[0].start, history.records[1].start)
        XCTAssertEqual(BackupHistory.decode(history.encoded()), history)
        XCTAssertEqual(BackupHistory.decode(Data("x".utf8)).records.count, 0)
        let totals = history.totals(since: history.records[9].end)
        XCTAssertEqual(totals.uploaded, 10)
        XCTAssertEqual(totals.bytes, 1000)
    }
}
