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
    }

    enum SMBError: LocalizedError {
        case invalidHost(String)
        var errorDescription: String? {
            switch self {
            case .invalidHost(let host): return "Ungültige NAS-Adresse: \(host)"
            }
        }
    }

    /// Größe der Stücke beim Fortsetzen eines Uploads.
    private static let chunkSize = 4 * 1024 * 1024

    private let config: Configuration
    private var client: SMB2Manager?

    init(config: Configuration) {
        self.config = config
    }

    // MARK: - Verbindung

    private func connected() async throws -> SMB2Manager {
        if let client { return client }
        guard let url = URL(string: "smb://\(config.host)") else {
            throw SMBError.invalidHost(config.host)
        }
        let credential = URLCredential(user: config.username, password: config.password,
                                       persistence: .forSession)
        guard let manager = SMB2Manager(url: url, credential: credential) else {
            throw SMBError.invalidHost(config.host)
        }
        try await manager.connectShare(name: config.share)
        client = manager
        return manager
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
    func testConnection() async throws {
        // connectShare prüft Adresse, Benutzer, Passwort und Freigabe.
        _ = try await connected()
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
