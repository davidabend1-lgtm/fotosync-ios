import AMSMB2
import FotoSyncCore
import Foundation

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
    }

    enum SMBError: LocalizedError {
        case invalidHost(String)
        case encryptionRequired(underlying: Error)
        var errorDescription: String? {
            switch self {
            case .invalidHost(let host): return "Ungültige NAS-Adresse: \(host)"
            case .encryptionRequired(let error):
                return "Verschlüsselte Verbindung zum NAS fehlgeschlagen (\(error.localizedDescription)). "
                    + "Aus Sicherheitsgründen wird nicht unverschlüsselt verbunden. "
                    + "Falls du das NAS gewechselt hast: in den Einstellungen „Verbindung testen“."
            }
        }
    }

    /// Größe der Stücke beim Fortsetzen eines Uploads.
    private static let chunkSize = 4 * 1024 * 1024

    private let config: Configuration
    private var client: SMB2Manager?
    /// Ob die zuletzt aufgebaute Verbindung verschlüsselt war (`nil` = noch keine).
    private(set) var lastConnectionEncrypted: Bool?

    /// Festlegung zur Verschlüsselung nach den bisherigen Verbindungen. Zum Speichern.
    var updatedEncryptionPolicy: EncryptionPolicy {
        guard let encrypted = lastConnectionEncrypted else { return config.encryption }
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
        guard let url = URL(string: "smb://\(config.host)"), url.host != nil else {
            throw SMBError.invalidHost(config.host)
        }
        let credential = URLCredential(user: config.username, password: config.password,
                                       persistence: .none)
        let attempts = config.encryption.attempts(reevaluating: config.reevaluateEncryption)
        var lastError: Error = SMBError.invalidHost(config.host)
        for encrypted in attempts {
            guard let manager = SMB2Manager(url: url, credential: credential) else {
                throw SMBError.invalidHost(config.host)
            }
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
        try? await client?.disconnectShare(gracefully: true)
        client = nil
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
            let attrs = try await withClient { try await $0.attributesOfItem(atPath: path) }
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
        if offset == 0 {
            if try await fileSize(at: path) != nil {
                try await remove(at: path)
            }
            // Bei Abbruch durch iOS den laufenden Upload sofort stoppen (wichtig bei großen Videos).
            let flag = CancelFlag()
            do {
                try await withTaskCancellationHandler {
                    try await withClient {
                        try await $0.uploadItem(at: localFile, toPath: path, progress: { _ in !flag.isSet })
                    }
                } onCancel: {
                    flag.set()
                }
            } catch {
                if flag.isSet { throw CancellationError() }
                throw error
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
    }

    func move(from: String, to: String) async throws {
        try await withClient { try await $0.moveItem(atPath: from, toPath: to) }
    }

    func remove(at path: String) async throws {
        try await withClient { try await $0.removeFile(atPath: path) }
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
