import Foundation

/// Ein Foto oder Video aus der Fotomediathek, so wie der Sync-Kern es sieht.
/// In der App kommt das aus PhotoKit (PHAsset + PHAssetResource).
public struct AssetDescriptor: Hashable, Sendable {
    /// PHAsset.localIdentifier
    public let id: String
    public let creationDate: Date
    /// Originaler Dateiname, z. B. "IMG_1234.HEIC"
    public let originalFilename: String

    public init(id: String, creationDate: Date, originalFilename: String) {
        self.id = id
        self.creationDate = creationDate
        self.originalFilename = originalFilename
    }
}

public enum EntryState: Equatable, Sendable {
    case pending
    case uploading
    case done
    /// Fehlgeschlagen, wird ab `retryAfter` erneut versucht.
    case failed(retryAfter: Date)
    /// Dauerhaft übersprungen, z. B. weil das Foto inzwischen gelöscht wurde.
    case skipped
}

/// Ein Eintrag der Warteschlange. Wird nach jeder Datei gespeichert.
public struct QueueEntry: Equatable, Sendable {
    public let asset: AssetDescriptor
    public let remotePath: String
    public var state: EntryState
    public var attempts: Int
    public var lastError: String?

    public init(asset: AssetDescriptor, remotePath: String,
                state: EntryState = .pending, attempts: Int = 0, lastError: String? = nil) {
        self.asset = asset
        self.remotePath = remotePath
        self.state = state
        self.attempts = attempts
        self.lastError = lastError
    }
}

public struct RunSummary: Equatable, Sendable {
    public var uploaded = 0
    public var skippedAlreadyOnNAS = 0
    public var resumed = 0
    public var failed = 0
    /// Dauerhaft übersprungen (Foto gelöscht o. Ä.).
    public var skipped = 0
    /// true, wenn der Lauf wegen Zeitablauf oder Abbruch vorzeitig endete.
    public var stoppedEarly = false
    /// Tatsächlich übertragene Bytes (für die Geschwindigkeitsanzeige).
    public var bytesTransferred: Int64 = 0

    /// Bearbeitete Einträge, egal mit welchem Ergebnis.
    public var processed: Int { uploaded + skippedAlreadyOnNAS + failed + skipped }

    public init() {}
}

public struct QueueStats: Equatable, Sendable {
    public var pending = 0
    public var uploading = 0
    public var done = 0
    public var failed = 0
    public var skipped = 0

    public init() {}

    /// Alles, was (noch) gesichert werden soll; übersprungene zählen nicht.
    public var relevantTotal: Int { pending + uploading + done + failed }
}
