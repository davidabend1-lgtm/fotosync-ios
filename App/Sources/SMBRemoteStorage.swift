import AMSMB2
import FotoSyncCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking // URLCredential unter Linux (Integrationstests)
#endif

/// Das FRITZ!NAS per SMB. Pfade sind relativ zur Freigabe (z. B. "FRITZ.NAS").
actor SMBRemoteStorage: RemoteStorage {
    struct Configuration: Sendable {
        var host: String
        var share: String
        var username: String
        var password: String
        /// Ob die Verbindung verschlüsselt sein muss, siehe `EncryptionPolicy`.
        var encryption: EncryptionPolicy
        /// `true` beim ausdrücklichen Verbindungstest: Verschlüsselung neu bestimmen.
        var reevaluateEncryption = false
        /// `false`: bewusst unverschlüsselt (schneller, die FRITZ!Box muss nichts entschlüsseln).
        var useEncryption = true
    }

    enum SMBError: LocalizedError {
        case invalidHost(String)
        case encryptionRequired(underlying: Error)
        case timedOut(seconds: Int)
        case incompleteDownload
        var errorDescription: String? {
            switch self {
            case .timedOut(let seconds): return String(localized: "Das NAS hat \(seconds) Sekunden lang nicht geantwortet.")
            case .incompleteDownload: return String(localized: "Die Datei kam nicht vollständig vom NAS an. Bitte nochmals versuchen.")
            case .invalidHost(let host): return String(localized: "Ungültige NAS-Adresse: \(host)")
            case .encryptionRequired(let error):
                return String(localized: "Verschlüsselte Verbindung zum NAS fehlgeschlagen (\(error.localizedDescription)). Aus Sicherheitsgründen wird nicht unverschlüsselt verbunden. Falls du das NAS gewechselt hast: in den Einstellungen „Verbindung testen“.")
            }
        }
    }

    /// Grösse der Stücke beim Fortsetzen eines Uploads.
    private static let chunkSize = 4 * 1024 * 1024
    /// Zeitlimit pro SMB-Vorgang.
    static let operationTimeout: TimeInterval = 30

    private let config: Configuration
    private var client: SMB2Manager?
    /// Ob die zuletzt aufgebaute Verbindung verschlüsselt war (`nil` = noch keine).
    private(set) var lastConnectionEncrypted: Bool?

    /// Festlegung zur Verschlüsselung nach den bisherigen Verbindungen. Zum Speichern.
    var updatedEncryptionPolicy: EncryptionPolicy {
        guard let encrypted = lastConnectionEncrypted, config.useEncryption else { return config.encryption }
        return config.encryption.after(successWithEncryption: encrypted,
                                       reevaluating: config.reevaluateEncryption)
    }

    init(config: Configuration) {
        self.config = config
    }

    // MARK: - Verbindung

    /// Baut die Verbindung auf. AMSMB2/libsmb2 spricht nur SMB2 und SMB3 (nie SMB1),
    /// meldet sich per NTLMv2 an und signiert, wenn das NAS es anbietet. Zusätzlich wird
    /// SMB3-Verschlüsselung verwendet, wenn das NAS sie kann (siehe `EncryptionPolicy`).
    private func connected() async throws -> SMB2Manager {
        if let client { return client }
        // Nur echte Rechnernamen oder IP-Adressen, damit niemand über die Adresse einen
        // anderen Server, Benutzer oder Pfad in die URL schmuggeln kann.
        guard NASAddress.isValidHost(config.host), NASAddress.shareProblem(config.share) == nil,
              let url = URL(string: "smb://\(config.host)"), url.host != nil, url.user == nil,
              url.path.isEmpty || url.path == "/" else {
            throw SMBError.invalidHost(config.host)
        }
        let credential = URLCredential(user: config.username, password: config.password,
                                       persistence: .none)
        let attempts = config.useEncryption
            ? config.encryption.attempts(reevaluating: config.reevaluateEncryption)
            : [false]
        var lastError: Error = SMBError.invalidHost(config.host)
        for encrypted in attempts {
            guard let manager = SMB2Manager(url: url, credential: credential) else {
                throw SMBError.invalidHost(config.host)
            }
            // Antwortet das NAS so lange nicht, gilt der Vorgang als gescheitert, statt
            // den Lauf endlos festzuhalten. Grosse Dateien werden in Teilen geschrieben,
            // jeder Teil hat dieses Zeitlimit.
            manager.timeout = Self.operationTimeout
            do {
                try await manager.connectShare(name: config.share, encrypted: encrypted)
                client = manager
                lastConnectionEncrypted = encrypted
                return manager
            } catch {
                lastError = error
            }
        }
        if attempts == [true] && !Self.isConnectionError(lastError) { throw SMBError.encryptionRequired(underlying: lastError) }
        throw lastError
    }

    func disconnect() async {
        // Nicht "gracefully": bei einer toten Verbindung würde das bis zum Zeitlimit warten.
        let current = client
        client = nil
        try? await current?.disconnectShare(gracefully: false)
    }

    /// Verbindung neu aufbauen, falls sie zwischendurch abgerissen ist.
    private func withClient<T>(_ body: (SMB2Manager) async throws -> T) async throws -> T {
        do {
            return try await body(try await connected())
        } catch let error where Self.isConnectionError(error) {
            client = nil
            return try await body(try await connected())
        }
    }

    /// Für Lese-Anfragen: Bei einem unklaren Fehler (nicht "gibt es nicht") die Verbindung
    /// verwerfen, damit die nächste Anfrage sie neu aufbaut. Nach einer Pause im Hintergrund
    /// meldet libsmb2 oft nur "Error code 1" statt eines Verbindungsfehlers, und jede weitere
    /// Anfrage über dieselbe Verbindung schlüge ebenso fehl.
    private func reading<T>(_ body: (SMB2Manager) async throws -> T) async throws -> T {
        do {
            return try await withClient(body)
        } catch where !(error is CancellationError) && !Self.isNotFound(error) {
            abandonClient()
            throw error
        }
    }

    /// Verbindung verwerfen, ohne zu warten. Hängt auf ihr noch ein Vorgang, würde ein
    /// wartendes Trennen mit hängen (AMSMB2 arbeitet die Aufträge einer Verbindung
    /// nacheinander ab). Die nächste Anfrage baut eine neue Verbindung auf.
    private func abandonClient() {
        guard let old = client else { return }
        client = nil
        Task.detached { try? await old.disconnectShare(gracefully: false) }
    }

    /// Protokoll für die Diagnose (von der App gesetzt). Nie mit Zugangsdaten.
    nonisolated(unsafe) static var trace: (@Sendable (String) -> Void)?

    /// Zeitlimit für ein 4-MiB-Stück beim Zurücklesen. Normal dauert eines unter einer
    /// Sekunde. Greift auch dann, wenn libsmb2 selbst nicht abbricht.
    static let chunkDeadline: Double = 20

    /// Führt `op` aus, gibt aber nach `seconds` mit `SMBError.timedOut` auf, auch wenn `op`
    /// nicht reagiert (der hängende Vorgang wird zurückgelassen, seine Verbindung verworfen).
    static func withDeadline<T: Sendable>(seconds: Double,
                                          _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = ContinuationOnce<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.set(continuation)
                let work = Task { () -> Void in
                    do { once.resume(.success(try await op())) } catch { once.resume(.failure(error)) }
                }
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    if once.resume(.failure(SMBError.timedOut(seconds: Int(seconds)))) { work.cancel() }
                }
            }
        } onCancel: {
            once.resume(.failure(CancellationError()))
        }
    }

    /// Prüft Adresse, Zugangsdaten und Freigabe. Für "Verbindung testen".
    /// Gibt zurück, ob die Verbindung verschlüsselt ist.
    @discardableResult
    func testConnection() async throws -> Bool {
        // connectShare prüft Adresse, Benutzer, Passwort und Freigabe.
        _ = try await connected()
        return lastConnectionEncrypted ?? false
    }

    // MARK: - RemoteStorage

    func checkConnection() async throws {
        // Ein kurzer Blick in die Freigabe: klappt das, steht die Verbindung wirklich.
        _ = try await withClient { try await $0.contentsOfDirectory(atPath: "/") }
    }

    func fileSize(at path: String) async throws -> Int64? {
        do {
            let attrs = try await reading { try await $0.attributesOfItem(atPath: path) }
            if let size = attrs[.fileSizeKey] as? Int64 { return size }
            if let size = attrs[.fileSizeKey] as? Int { return Int64(size) }
            if let size = attrs[.fileSizeKey] as? NSNumber { return size.int64Value }
            return 0
        } catch where Self.isNotFound(error) {
            return nil
        }
    }

    func createDirectory(at path: String) async throws {
        var current = ""
        for component in path.split(separator: "/") {
            current = current.isEmpty ? String(component) : current + "/" + component
            let dir = current
            do {
                try await withClient { try await $0.createDirectory(atPath: dir) }
            } catch {
                // Existiert schon? Dann ist alles gut.
                if try await directoryExists(dir) { continue }
                throw error
            }
        }
    }

    func write(from localFile: URL, to path: String, offset: Int64) async throws {
        try await write(from: localFile, to: path, offset: offset, date: nil)
    }

    func write(from localFile: URL, to path: String, offset: Int64, fileDate: Date) async throws {
        try await write(from: localFile, to: path, offset: offset, date: fileDate)
    }

    private func write(from localFile: URL, to path: String, offset: Int64, date: Date?) async throws {
        if offset == 0 {
            do {
                try await uploadNew(from: localFile, to: path, fileDate: date)
            } catch where Self.isAlreadyExists(error) {
                // Reste eines früheren Versuchs: ersetzen. (Nur in diesem seltenen Fall
                // nachfragen, spart sonst eine Rückfrage beim NAS pro Datei.)
                try await remove(at: path)
                try await uploadNew(from: localFile, to: path, fileDate: date)
            }
            return
        }

        // Fortsetzen: den Rest in Stücken anhängen, ohne die ganze Datei in den Speicher zu laden.
        let handle = try FileHandle(forReadingFrom: localFile)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var position = offset
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty else { break }
            let at = position
            try await withClient { try await $0.append(data: chunk, toPath: path, offset: at, progress: nil) }
            position += Int64(chunk.count)
        }
        if let date { try? await setFileDate(date, at: path) }
    }

    /// Lädt eine Datei neu hoch; scheitert mit EEXIST, wenn es sie schon gibt.
    private func uploadNew(from localFile: URL, to path: String, fileDate: Date?) async throws {
        // Bei Abbruch durch iOS den laufenden Upload sofort stoppen (wichtig bei grossen Videos).
        // Gesendete Stücke werden noch abgewartet, die Datei auf dem NAS bleibt lückenlos;
        // der Sync-Kern setzt beim nächsten Mal ab dem angekommenen Stand fort.
        let flag = CancelFlag()
        do {
            try await withTaskCancellationHandler {
                try await withClient {
                    try await $0.uploadItem(at: localFile, toPath: path, fileDate: fileDate, progress: { _ in !flag.isSet })
                }
            } onCancel: {
                flag.set()
            }
        } catch {
            if flag.isSet { throw CancellationError() }
            throw error
        }
        if flag.isSet { throw CancellationError() }
    }

    func fileNames(inDirectory path: String) async throws -> Set<String>? {
        do {
            let items = try await reading { try await $0.contentsOfDirectory(atPath: path.isEmpty ? "/" : path) }
            return Set(items.compactMap { $0[.nameKey] as? String })
        } catch where Self.isNotFound(error) {
            return []
        }
    }

    func setFileDate(_ date: Date, at path: String) async throws {
        try await withClient {
            try await $0.setAttributes(attributes: [.creationDateKey: date, .contentModificationDateKey: date],
                                       ofItemAtPath: path)
        }
    }

    /// Änderungsdatum einer Datei (für Tests und Prüfungen).
    func modificationDate(at path: String) async throws -> Date? {
        try await withClient { try await $0.attributesOfItem(atPath: path) }[.contentModificationDateKey] as? Date
    }

    func move(from: String, to: String) async throws {
        try await withClient { try await $0.moveItem(atPath: from, toPath: to) }
    }

    func remove(at path: String) async throws {
        try await withClient { try await $0.removeFile(atPath: path) }
    }

    // MARK: - Geschwindigkeit und Prüfung

    /// Misst die Upload-Geschwindigkeit mit einer 8-MB-Testdatei in `folder` (Bytes pro Sekunde).
    /// Die Testdatei wird danach wieder gelöscht.
    func measureUploadSpeed(in folder: String, bytes: Int = 8 * 1024 * 1024) async throws -> Double {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("speedtest-\(UUID().uuidString)")
        // Zufällige Daten, damit eine Komprimierung unterwegs das Ergebnis nicht schönt.
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { raw in
            var x: UInt64 = 0x9E37_79B9_7F4A_7C15
            for i in 0..<raw.count {
                x ^= x << 13; x ^= x >> 7; x ^= x << 17
                raw[i] = UInt8(truncatingIfNeeded: x)
            }
        }
        try data.write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        let remotePath = (folder.isEmpty ? "" : folder + "/") + ".picturenest-speedtest.tmp"
        _ = try await connected()
        let start = Date()
        try await write(from: local, to: remotePath, offset: 0)
        let seconds = max(Date().timeIntervalSince(start), 0.001)
        try? await remove(at: remotePath)
        return Double(bytes) / seconds
    }

    /// SHA-256 einer Datei auf dem NAS, in Stücken von 8 MiB gelesen (wenig Speicher, auch
    /// bei grossen Videos). Für die Prüfung vor dem Löschen vom iPhone.
    func sha256(at path: String) async throws -> String? {
        // In 4-MiB-Stücken lesen: jedes Stück ist ein eigener, kurzer Auftrag mit eigenem
        // Zeitlimit. Das Lesen am Stück (ein Auftrag für die ganze Datei) hing bei grossen
        // Videos auf der FRITZ!Box minutenlang und brach dann ab.
        let chunk: UInt64 = 4 << 20
        var checksum = Checksum()
        var offset: UInt64 = 0
        let started = Date()
        var lastTrace = started
        while true {
            try Task.checkCancellation()
            let start = offset
            // Bricht ein Stück ab (z. B. nach einer Pause im Hintergrund), wird nur dieses
            // Stück über eine neue Verbindung wiederholt, nicht die ganze Datei.
            let data = try await readChunk(path, range: start..<(start + chunk))
            checksum.update(data)
            offset += UInt64(data.count)
            if Date().timeIntervalSince(lastTrace) >= 10 {
                lastTrace = Date()
                let seconds = max(1, Int(lastTrace.timeIntervalSince(started)))
                Self.trace?("… \(offset >> 20) MB gelesen in \(seconds) s (\((offset >> 20) / UInt64(seconds)) MB/s)")
            }
            if UInt64(data.count) < chunk { break }
        }
        return checksum.finalize()
    }

    private func readChunk(_ path: String, range: Range<UInt64>) async throws -> Data {
        var attempt = 0
        while true {
            let started = Date()
            do {
                let client = try await connected()
                return try await Self.withDeadline(seconds: Self.chunkDeadline) {
                    try await client.contents(atPath: path, range: range, progress: nil)
                }
            } catch where !(error is CancellationError) && !Self.isNotFound(error) {
                abandonClient()
                let seconds = Int(Date().timeIntervalSince(started))
                let mb = range.lowerBound >> 20
                Self.trace?("Stück ab \(mb) MB fehlgeschlagen nach \(seconds) s (Versuch \(attempt + 1)): \(error.localizedDescription)")
                guard attempt < 2 else { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            }
        }
    }

    /// Lädt eine Datei vom NAS in `local`, in 4-MiB-Stücken mit Zeitlimit (wie `sha256`).
    /// Für „Wiederherstellen“ und Vorschaubilder.
    func download(at path: String, to local: URL) async throws {
        let chunk: UInt64 = 4 << 20
        FileManager.default.createFile(atPath: local.path, contents: nil)
        let handle = try FileHandle(forWritingTo: local)
        defer { try? handle.close() }
        var offset: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let data = try await readChunk(path, range: offset..<(offset + chunk))
            try handle.write(contentsOf: data)
            offset += UInt64(data.count)
            if UInt64(data.count) < chunk { break }
        }
        // Nie eine abgeschnittene Datei als wiederhergestellt ausgeben.
        if let expected = try await fileSize(at: path), expected != Int64(offset) {
            throw SMBError.incompleteDownload
        }
    }

    /// Dateien (keine Ordner) in `path` mit Grösse in Bytes.
    func files(in path: String) async throws -> [String: Int64] {
        let items = try await reading { try await $0.contentsOfDirectory(atPath: path.isEmpty ? "/" : path) }
        var result: [String: Int64] = [:]
        for item in items {
            let isDirectory = (item[.isDirectoryKey] as? Bool)
                ?? ((item[.fileResourceTypeKey] as? URLFileResourceType) == .directory)
            guard !isDirectory, let name = item[.nameKey] as? String else { continue }
            let size = item[.fileSizeKey]
            result[name] = (size as? Int64) ?? (size as? Int).map(Int64.init) ?? (size as? NSNumber)?.int64Value ?? 0
        }
        return result
    }

    /// Liest eine ganze Datei vom NAS (für Prüfungen und Tests; nicht für grosse Dateien gedacht).
    func readAll(at path: String) async throws -> Data {
        try await withClient { try await $0.contents(atPath: path, range: Range<UInt64>?.none, progress: nil) }
    }

    // MARK: - Speicherplatz und kleine Dateien

    /// Freier und gesamter Speicher des Laufwerks, auf dem `path` liegt (bei der FRITZ!Box
    /// kann jeder USB-Speicher anders voll sein). `nil`, wenn das NAS es nicht meldet.
    func space(at path: String) async -> (free: Int64, total: Int64)? {
        let candidates = path.isEmpty ? ["/"] : [path, "/"]
        for candidate in candidates {
            guard let attrs = try? await withClient({ try await $0.attributesOfFileSystem(forPath: candidate) }),
                  let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value,
                  let total = (attrs[.systemSize] as? NSNumber)?.int64Value, total > 0 else { continue }
            return (free, total)
        }
        return nil
    }

    /// Schreibt eine kleine Datei in einem Zug (erst als .partial, dann umbenennen),
    /// z. B. den Familienstatus. Der Ordner muss existieren.
    func writeSmallFile(_ data: Data, to path: String) async throws {
        let partial = path + ".partial"
        try await withClient { try await $0.write(data: data, toPath: partial, progress: nil) }
        try? await withClient { try await $0.removeFile(atPath: path) }
        try await withClient { try await $0.moveItem(atPath: partial, toPath: path) }
    }

    // MARK: - Ordner durchsuchen (Ordnerwahl in den Einstellungen)

    /// Namen der Unterordner von `path` (relativ zur Freigabe, "" = oberste Ebene),
    /// ohne versteckte Ordner, alphabetisch sortiert.
    func subfolders(of path: String) async throws -> [String] {
        let dir = path.isEmpty ? "/" : path
        let items = try await withClient { try await $0.contentsOfDirectory(atPath: dir) }
        return items.compactMap { item -> String? in
            let isDirectory = (item[.isDirectoryKey] as? Bool)
                ?? ((item[.fileResourceTypeKey] as? URLFileResourceType) == .directory)
            guard isDirectory, let name = item[.nameKey] as? String,
                  !name.isEmpty, !name.hasPrefix("."), name != "$RECYCLE.BIN" else { return nil }
            return name
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Hilfen

    private func directoryExists(_ path: String) async throws -> Bool {
        do {
            let attrs = try await withClient { try await $0.attributesOfItem(atPath: path) }
            return (attrs[.isDirectoryKey] as? Bool) ?? true
        } catch where Self.isNotFound(error) {
            return false
        }
    }

    static func isNotFound(_ error: Error) -> Bool {
        if let posix = error as? POSIXError, posix.code == .ENOENT { return true }
        let ns = error as NSError
        return ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT)
    }

    static func isAlreadyExists(_ error: Error) -> Bool {
        if let posix = error as? POSIXError, posix.code == .EEXIST { return true }
        let ns = error as NSError
        return ns.domain == NSPOSIXErrorDomain && ns.code == Int(EEXIST)
    }

    static func isConnectionError(_ error: Error) -> Bool {
        let codes: Set<POSIXErrorCode> = [.ENOTCONN, .ECONNRESET, .EPIPE, .ETIMEDOUT, .ENETDOWN, .ENETUNREACH]
        if let posix = error as? POSIXError { return codes.contains(posix.code) }
        let ns = error as NSError
        guard ns.domain == NSPOSIXErrorDomain, let code = POSIXErrorCode(rawValue: Int32(ns.code)) else {
            return false
        }
        return codes.contains(code)
    }
}

/// Threadsicherer Merker für "abbrechen", lesbar aus dem Fortschritts-Callback von AMSMB2.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock(); value = true; lock.unlock()
    }
}



/// Setzt eine Continuation genau einmal fort (Ergebnis, Zeitlimit oder Abbruch).
final class ContinuationOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pending: Result<T, Error>?
    private var done = false

    func set(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let pending {
            lock.unlock()
            continuation.resume(with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// `true`, wenn dies das erste Ergebnis war.
    @discardableResult
    func resume(_ result: Result<T, Error>) -> Bool {
        lock.lock()
        guard !done else { lock.unlock(); return false }
        done = true
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: result)
        } else {
            pending = result
            lock.unlock()
        }
        return true
    }
}
