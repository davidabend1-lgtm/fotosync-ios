import Foundation

/// Speichert die Warteschlange dauerhaft. In der App: SQLite oder SwiftData.
/// Jede Änderung muss sofort dauerhaft sein, damit ein Abbruch nichts verliert.
public protocol QueueStore: Sendable {
    /// Legt Einträge an, die es noch nicht gibt. Bestehende bleiben unverändert.
    /// Gibt die Zahl der neu angelegten Einträge zurück.
    func insertIfMissing(_ entries: [QueueEntry]) async throws -> Int
    /// Bis zu `limit` Einträge, die jetzt dran sind (offen oder Wartezeit vorbei),
    /// neueste Fotos zuerst.
    func nextBatch(limit: Int, now: Date) async throws -> [QueueEntry]
    func update(_ entry: QueueEntry) async throws
    /// Setzt Einträge, die bei einem Absturz auf `uploading` hängen blieben, zurück.
    func resetInterrupted() async throws -> Int
    func stats() async throws -> QueueStats
}

/// Das NAS. In der App: SMB über AMSMB2 oder SMBClient.
public protocol RemoteStorage: Sendable {
    /// Wirft, wenn das NAS gerade nicht erreichbar ist (z. B. nicht im Heimnetz).
    func checkConnection() async throws
    /// Größe der Datei in Bytes, `nil` wenn sie nicht existiert.
    func fileSize(at path: String) async throws -> Int64?
    func createDirectory(at path: String) async throws
    /// Schreibt die lokale Datei ab `offset` an `path`. Bei `offset == 0` wird
    /// eine vorhandene Datei überschrieben, sonst wird angehängt.
    func write(from localFile: URL, to path: String, offset: Int64) async throws
    func move(from: String, to: String) async throws
    func remove(at path: String) async throws
    /// Namen der Einträge in `path` (leer, wenn es den Ordner nicht gibt), `nil` wenn das
    /// NAS das nicht kann. Spart pro Datei zwei Rückfragen beim NAS.
    func fileNames(inDirectory path: String) async throws -> Set<String>?
    /// Setzt Erstell- und Änderungsdatum der Datei (Aufnahmedatum des Fotos).
    func setFileDate(_ date: Date, at path: String) async throws
    /// Wie `write`, setzt danach das Datei-Datum. Das NAS kann beides in einem Zug erledigen.
    func write(from localFile: URL, to path: String, offset: Int64, fileDate: Date) async throws
}

public extension RemoteStorage {
    func fileNames(inDirectory path: String) async throws -> Set<String>? { nil }
    func setFileDate(_ date: Date, at path: String) async throws {}
    func write(from localFile: URL, to path: String, offset: Int64, fileDate: Date) async throws {
        try await write(from: localFile, to: path, offset: offset)
        try? await setFileDate(fileDate, at: path)
    }
}

/// Fehler, bei denen ein erneuter Versuch sinnlos ist (z. B. Foto gelöscht).
/// Der Eintrag wird dann übersprungen statt immer wieder versucht.
public protocol PermanentAssetError: Error {}

/// Holt die Originaldatei eines Fotos als temporäre Datei.
/// In der App: PHAssetResourceManager.writeData mit Netzwerkzugriff für iCloud.
public protocol AssetExporter: Sendable {
    func exportOriginal(of asset: AssetDescriptor) async throws -> URL
}
