#if canImport(SQLite3)
import Foundation
import SQLite3

/// Dauerhafte Warteschlange in einer SQLite-Datei. Jede Änderung wird sofort
/// geschrieben, damit ein Abbruch durch iOS nichts verliert.
public actor SQLiteQueueStore: QueueStore {
    public enum StoreError: Error, CustomStringConvertible {
        case sqlite(code: Int32, message: String)
        public var description: String {
            switch self {
            case let .sqlite(code, message): return "SQLite-Fehler \(code): \(message)"
            }
        }
    }

    // Zustände in der Datenbank
    private enum StateCode: Int32 { case pending = 0, uploading = 1, done = 2, failed = 3, skipped = 4 }

    private let db: OpaquePointer

    public init(url: URL) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open"
            sqlite3_close(handle)
            throw StoreError.sqlite(code: -1, message: message)
        }
        db = handle
        try Self.exec(handle, """
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS entries (
                id TEXT PRIMARY KEY,
                creation REAL NOT NULL,
                filename TEXT NOT NULL,
                remote_path TEXT NOT NULL,
                state INTEGER NOT NULL,
                retry_after REAL,
                attempts INTEGER NOT NULL DEFAULT 0,
                last_error TEXT
            );
            CREATE INDEX IF NOT EXISTS entries_state_creation ON entries(state, creation);
            CREATE TABLE IF NOT EXISTS fingerprints (
                id TEXT PRIMARY KEY,
                size INTEGER NOT NULL,
                sha256 TEXT NOT NULL
            );
            """)
    }

    deinit {
        sqlite3_close(db)
    }

    public func insertIfMissing(_ entries: [QueueEntry]) async throws -> Int {
        guard !entries.isEmpty else { return 0 }
        try Self.exec(db, "BEGIN IMMEDIATE")
        do {
            let stmt = try prepare("""
                INSERT OR IGNORE INTO entries (id, creation, filename, remote_path, state, retry_after, attempts, last_error)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """)
            defer { sqlite3_finalize(stmt) }
            var inserted = 0
            for entry in entries {
                sqlite3_reset(stmt)
                bind(entry, to: stmt)
                try step(stmt)
                inserted += Int(sqlite3_changes(db))
            }
            try Self.exec(db, "COMMIT")
            return inserted
        } catch {
            try? Self.exec(db, "ROLLBACK")
            throw error
        }
    }

    public func nextBatch(limit: Int, now: Date) async throws -> [QueueEntry] {
        let stmt = try prepare("""
            SELECT id, creation, filename, remote_path, state, retry_after, attempts, last_error
            FROM entries
            WHERE state = 0 OR (state = 3 AND retry_after <= ?)
            ORDER BY creation DESC, id ASC
            LIMIT ?
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, Int64(limit))

        var result: [QueueEntry] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            result.append(readEntry(stmt))
        }
        return result
    }

    public func update(_ entry: QueueEntry) async throws {
        let stmt = try prepare("""
            INSERT OR REPLACE INTO entries (id, creation, filename, remote_path, state, retry_after, attempts, last_error)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(stmt) }
        bind(entry, to: stmt)
        try step(stmt)
    }

    public func resetInterrupted() async throws -> Int {
        try Self.exec(db, "UPDATE entries SET state = 0 WHERE state = 1")
        return Int(sqlite3_changes(db))
    }

    /// Fehlgeschlagene Einträge sofort wieder fällig machen, z. B. bei „Jetzt sichern“.
    @discardableResult
    public func retryFailedNow() async throws -> Int {
        try Self.exec(db, "UPDATE entries SET retry_after = 0 WHERE state = 3")
        return Int(sqlite3_changes(db))
    }

    /// Entfernt noch nicht gesicherte Fotos (offen oder mit Fehler), die vor `date`
    /// aufgenommen wurden, z. B. wenn der Zeitraum auf „Letzte Woche“ verkleinert wird.
    /// Dateien aus Ordnern und Kontakte bleiben. Gibt die Zahl der entfernten Einträge zurück.
    @discardableResult
    public func removeUnsentPhotos(createdBefore date: Date) async throws -> Int {
        let stmt = try prepare("""
            DELETE FROM entries WHERE state IN (0, 3) AND creation < ?
            AND id NOT LIKE 'file:%' AND id NOT LIKE 'contacts:%'
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        try step(stmt)
        return Int(sqlite3_changes(db))
    }

    /// Entfernt noch nicht gesicherte Fotos (offen oder mit Fehler), deren Foto nicht in
    /// `allowed` (PhotoKit-IDs ohne Zusatz) steht, z. B. wenn nur noch bestimmte Alben
    /// gesichert werden. Dateien aus Ordnern und Kontakte bleiben.
    @discardableResult
    public func removeUnsentPhotos(notIn allowed: Set<String>) async throws -> Int {
        let select = try prepare("""
            SELECT id FROM entries WHERE state IN (0, 3)
            AND id NOT LIKE 'file:%' AND id NOT LIKE 'contacts:%'
            """)
        var drop: [String] = []
        while sqlite3_step(select) == SQLITE_ROW {
            guard let c = sqlite3_column_text(select, 0) else { continue }
            let id = String(cString: c)
            let base = AssetDescriptor(id: id, creationDate: Date(), originalFilename: "").baseID
            if !allowed.contains(base) { drop.append(id) }
        }
        sqlite3_finalize(select)
        guard !drop.isEmpty else { return 0 }
        let delete = try prepare("DELETE FROM entries WHERE id = ?")
        defer { sqlite3_finalize(delete) }
        try Self.exec(db, "BEGIN")
        do {
            for id in drop {
                sqlite3_reset(delete)
                sqlite3_bind_text(delete, 1, id, -1, Self.transient)
                try step(delete)
            }
            try Self.exec(db, "COMMIT")
        } catch {
            try? Self.exec(db, "ROLLBACK")
            throw error
        }
        return drop.count
    }

    public func stats() async throws -> QueueStats {
        let stmt = try prepare("SELECT state, COUNT(*) FROM entries GROUP BY state")
        defer { sqlite3_finalize(stmt) }
        var stats = QueueStats()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let count = Int(sqlite3_column_int64(stmt, 1))
            switch StateCode(rawValue: sqlite3_column_int(stmt, 0)) {
            case .pending: stats.pending = count
            case .uploading: stats.uploading = count
            case .done: stats.done = count
            case .failed: stats.failed = count
            case .skipped: stats.skipped = count
            case nil: break
            }
        }
        return stats
    }

    /// Alle Dateien der Warteschlange ausser übersprungenen (gelöschten), für das zweite
    /// Sicherungsziel: Es bekommt dieselben Dateien wie das erste.
    public func allAssets() throws -> [AssetDescriptor] {
        let stmt = try prepare("SELECT id, creation, filename FROM entries WHERE state != 4")
        defer { sqlite3_finalize(stmt) }
        var result: [AssetDescriptor] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            guard let id = sqlite3_column_text(stmt, 0), let name = sqlite3_column_text(stmt, 2) else { continue }
            result.append(AssetDescriptor(id: String(cString: id),
                                          creationDate: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                                          originalFilename: String(cString: name)))
        }
        return result
    }

    /// IDs aller bekannten Fotos, damit die Durchsuchung der Mediathek sie überspringen kann.
    public func allIdentifiers() throws -> Set<String> {
        let stmt = try prepare("SELECT id FROM entries")
        defer { sqlite3_finalize(stmt) }
        var ids = Set<String>()
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            if let c = sqlite3_column_text(stmt, 0) { ids.insert(String(cString: c)) }
        }
        return ids
    }

    /// Dauerhaft übersprungene Einträge (Foto war gelöscht, nicht freigegeben oder ausgeblendet).
    /// Ist das Foto wieder da, nimmt der nächste Lauf es mit `requeue` erneut auf.
    public func skippedIdentifiers() throws -> Set<String> {
        let stmt = try prepare("SELECT id FROM entries WHERE state = 4")
        defer { sqlite3_finalize(stmt) }
        var ids = Set<String>()
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            if let c = sqlite3_column_text(stmt, 0) { ids.insert(String(cString: c)) }
        }
        return ids
    }

    /// Setzt gesicherte oder übersprungene Einträge wieder auf offen, z. B. wenn ein Foto
    /// erneut bearbeitet wurde. Liegt die Datei unverändert auf dem NAS, wird sie nicht noch
    /// einmal übertragen. Gibt die Zahl der geänderten Einträge zurück.
    @discardableResult
    public func requeue(_ ids: [String]) async throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let stmt = try prepare("""
            UPDATE entries SET state = 0, attempts = 0, retry_after = NULL, last_error = NULL
            WHERE id = ? AND state IN (2, 4)
            """)
        defer { sqlite3_finalize(stmt) }
        var changed = 0
        try Self.exec(db, "BEGIN IMMEDIATE")
        do {
            for id in ids {
                sqlite3_reset(stmt)
                sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
                try step(stmt)
                changed += Int(sqlite3_changes(db))
            }
            try Self.exec(db, "COMMIT")
        } catch {
            try? Self.exec(db, "ROLLBACK")
            throw error
        }
        return changed
    }

    /// Setzt alles Gesicherte wieder auf offen, z. B. nach dem Wechsel auf ein anderes NAS.
    @discardableResult
    public func requeueAllDone() async throws -> Int {
        try Self.exec(db, """
            UPDATE entries SET state = 0, attempts = 0, retry_after = NULL, last_error = NULL WHERE state = 2
            """)
        return Int(sqlite3_changes(db))
    }

    public func recordFingerprint(_ fingerprint: Fingerprint) async throws {
        let stmt = try prepare("INSERT OR REPLACE INTO fingerprints (id, size, sha256) VALUES (?, ?, ?)")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, fingerprint.id, -1, Self.transient)
        sqlite3_bind_int64(stmt, 2, fingerprint.size)
        sqlite3_bind_text(stmt, 3, fingerprint.sha256, -1, Self.transient)
        try step(stmt)
    }

    public func fingerprints(for ids: [String]) async throws -> [String: Fingerprint] {
        let stmt = try prepare("SELECT size, sha256 FROM fingerprints WHERE id = ?")
        defer { sqlite3_finalize(stmt) }
        var result: [String: Fingerprint] = [:]
        for id in ids {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
            if sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 1) {
                result[id] = Fingerprint(id: id, size: sqlite3_column_int64(stmt, 0), sha256: String(cString: c))
            }
        }
        return result
    }

    /// Die IDs, die laut Warteschlange fertig auf das NAS hochgeladen wurden
    /// (für "Ohne Prüfung löschen": kein Zugriff aufs NAS).
    public func doneIDs(among ids: [String]) throws -> Set<String> {
        let stmt = try prepare("SELECT 1 FROM entries WHERE id = ? AND state = \(StateCode.done.rawValue)")
        defer { sqlite3_finalize(stmt) }
        var result = Set<String>()
        for id in ids {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
            if sqlite3_step(stmt) == SQLITE_ROW { result.insert(id) }
        }
        return result
    }

    /// Zielpfade der Einträge mit diesen IDs (für die Prüfung vor dem Löschen vom iPhone).
    public func remotePaths(for ids: [String]) throws -> [String: String] {
        let stmt = try prepare("SELECT remote_path FROM entries WHERE id = ?")
        defer { sqlite3_finalize(stmt) }
        var result: [String: String] = [:]
        for id in ids {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
            if sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
                result[id] = String(cString: c)
            }
        }
        return result
    }

    /// Alle gesicherten Fotos und Videos (samt Zusatzdateien) mit Pfad und Prüfsumme, für
    /// „Sicherung prüfen“. Ohne Dateien aus Ordnern und Kontakte: davon ersetzt eine neuere
    /// Fassung die ältere am selben Ort.
    public func doneAuditEntries() throws -> [AuditEntry] {
        let stmt = try prepare("""
            SELECT e.id, e.creation, e.filename, e.remote_path, f.size, f.sha256
            FROM entries e LEFT JOIN fingerprints f ON f.id = e.id
            WHERE e.state = \(StateCode.done.rawValue)
              AND substr(e.id, 1, length(?1)) <> ?1
              AND substr(e.id, 1, length(?2)) <> ?2
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, AssetDescriptor.filePrefix, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, AssetDescriptor.contactsPrefix, -1, Self.transient)
        var result: [AuditEntry] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            guard let i = sqlite3_column_text(stmt, 0), let n = sqlite3_column_text(stmt, 2),
                  let p = sqlite3_column_text(stmt, 3) else { continue }
            let id = String(cString: i)
            let print = sqlite3_column_text(stmt, 5).map {
                Fingerprint(id: id, size: sqlite3_column_int64(stmt, 4), sha256: String(cString: $0))
            }
            result.append(AuditEntry(
                asset: AssetDescriptor(id: id, creationDate: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                                       originalFilename: String(cString: n)),
                remotePath: String(cString: p), fingerprint: print))
        }
        return result
    }

    /// Gesicherte Einträge in einem NAS-Ordner: Dateiname → ID (für „Wiederherstellen“,
    /// um zu zeigen, welche Fotos noch auf dem iPhone sind).
    public func doneIdentifiers(inRemoteFolder folder: String) throws -> [String: String] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        let stmt = try prepare("SELECT id, remote_path FROM entries WHERE state = 2 AND substr(remote_path, 1, length(?1)) = ?1")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, prefix, -1, Self.transient)
        var result: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let i = sqlite3_column_text(stmt, 0), let p = sqlite3_column_text(stmt, 1) else { continue }
            let name = String(String(cString: p).dropFirst(prefix.count))
            guard !name.contains("/") else { continue }
            result[name] = String(cString: i)
        }
        return result
    }

    /// Die neuesten gesicherten Fotos und Videos (nach Aufnahmedatum), für die Vorschau
    /// „Sicher im Nest“ auf der Startseite. Nur Originale, keine Zusatzdateien
    /// (`#live`, `#edit`), keine Dateien aus Ordnern und keine Kontakte.
    public func recentDonePhotoIDs(limit: Int = 12) throws -> [String] {
        let stmt = try prepare("""
            SELECT id FROM entries
            WHERE state = \(StateCode.done.rawValue)
              AND instr(id, '#') = 0
              AND substr(id, 1, length(?2)) <> ?2
              AND substr(id, 1, length(?3)) <> ?3
            ORDER BY creation DESC LIMIT ?1
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))
        sqlite3_bind_text(stmt, 2, AssetDescriptor.filePrefix, -1, Self.transient)
        sqlite3_bind_text(stmt, 3, AssetDescriptor.contactsPrefix, -1, Self.transient)
        var result: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) { result.append(String(cString: c)) }
        }
        return result
    }

    /// Alle gesicherten Fotos und Videos (nur Originale, wie `recentDonePhotoIDs`),
    /// für die „Zeitreise“: welche Jahre vollständig gesichert sind.
    public func doneOriginalPhotoIDs() throws -> Set<String> {
        let stmt = try prepare("""
            SELECT id FROM entries
            WHERE state = \(StateCode.done.rawValue)
              AND instr(id, '#') = 0
              AND substr(id, 1, length(?1)) <> ?1
              AND substr(id, 1, length(?2)) <> ?2
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, AssetDescriptor.filePrefix, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, AssetDescriptor.contactsPrefix, -1, Self.transient)
        var result = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) { result.insert(String(cString: c)) }
        }
        return result
    }

    /// Die zuletzt fehlgeschlagenen Einträge, für die Fehlerliste in der App.
    public func failedEntries(limit: Int = 100) throws -> [QueueEntry] {
        let stmt = try prepare("""
            SELECT id, creation, filename, remote_path, state, retry_after, attempts, last_error
            FROM entries WHERE state = 3 ORDER BY creation DESC LIMIT ?
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))
        var result: [QueueEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW { result.append(readEntry(stmt)) }
        return result
    }

    // MARK: - SQLite-Hilfen

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "exec"
            sqlite3_free(errorMessage)
            throw StoreError.sqlite(code: rc, message: message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc) }
        return stmt
    }

    private func step(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw error(rc) }
    }

    private func error(_ rc: Int32) -> StoreError {
        .sqlite(code: rc, message: String(cString: sqlite3_errmsg(db)))
    }

    private func bind(_ entry: QueueEntry, to stmt: OpaquePointer) {
        sqlite3_bind_text(stmt, 1, entry.asset.id, -1, Self.transient)
        sqlite3_bind_double(stmt, 2, entry.asset.creationDate.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 3, entry.asset.originalFilename, -1, Self.transient)
        sqlite3_bind_text(stmt, 4, entry.remotePath, -1, Self.transient)
        switch entry.state {
        case .pending:
            sqlite3_bind_int(stmt, 5, StateCode.pending.rawValue)
            sqlite3_bind_null(stmt, 6)
        case .uploading:
            sqlite3_bind_int(stmt, 5, StateCode.uploading.rawValue)
            sqlite3_bind_null(stmt, 6)
        case .done:
            sqlite3_bind_int(stmt, 5, StateCode.done.rawValue)
            sqlite3_bind_null(stmt, 6)
        case .failed(let retryAfter):
            sqlite3_bind_int(stmt, 5, StateCode.failed.rawValue)
            sqlite3_bind_double(stmt, 6, retryAfter.timeIntervalSince1970)
        case .skipped:
            sqlite3_bind_int(stmt, 5, StateCode.skipped.rawValue)
            sqlite3_bind_null(stmt, 6)
        }
        sqlite3_bind_int64(stmt, 7, Int64(entry.attempts))
        if let lastError = entry.lastError {
            sqlite3_bind_text(stmt, 8, lastError, -1, Self.transient)
        } else {
            sqlite3_bind_null(stmt, 8)
        }
    }

    private func readEntry(_ stmt: OpaquePointer) -> QueueEntry {
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: c)
        }
        let asset = AssetDescriptor(
            id: text(0) ?? "",
            creationDate: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
            originalFilename: text(2) ?? "")
        let state: EntryState
        switch StateCode(rawValue: sqlite3_column_int(stmt, 4)) {
        case .uploading: state = .uploading
        case .done: state = .done
        case .failed: state = .failed(retryAfter: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)))
        case .skipped: state = .skipped
        default: state = .pending
        }
        return QueueEntry(asset: asset,
                          remotePath: text(3) ?? "",
                          state: state,
                          attempts: Int(sqlite3_column_int64(stmt, 6)),
                          lastError: text(7))
    }
}
#endif
