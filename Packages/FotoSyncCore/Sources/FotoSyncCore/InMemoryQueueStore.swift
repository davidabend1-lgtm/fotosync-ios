import Foundation

/// Warteschlange im Arbeitsspeicher. Für Tests und als Vorlage für die
/// dauerhafte Variante (SQLite) in der App.
public actor InMemoryQueueStore: QueueStore {
    private var entries: [String: QueueEntry] = [:]
    private var prints: [String: Fingerprint] = [:]

    public func recordFingerprint(_ fingerprint: Fingerprint) async throws {
        prints[fingerprint.id] = fingerprint
    }

    public func fingerprints(for ids: [String]) async throws -> [String: Fingerprint] {
        var result: [String: Fingerprint] = [:]
        for id in ids { result[id] = prints[id] }
        return result
    }

    public init() {}

    public func insertIfMissing(_ newEntries: [QueueEntry]) async throws -> Int {
        var inserted = 0
        for entry in newEntries where entries[entry.asset.id] == nil {
            entries[entry.asset.id] = entry
            inserted += 1
        }
        return inserted
    }

    public func nextBatch(limit: Int, now: Date) async throws -> [QueueEntry] {
        let due = entries.values.filter { entry in
            switch entry.state {
            case .pending: return true
            case .failed(let retryAfter): return retryAfter <= now
            case .uploading, .done, .skipped: return false
            }
        }
        let sorted = due.sorted { a, b in
            if a.asset.creationDate != b.asset.creationDate {
                return a.asset.creationDate > b.asset.creationDate
            }
            return a.asset.id < b.asset.id
        }
        return Array(sorted.prefix(limit))
    }

    public func update(_ entry: QueueEntry) async throws {
        entries[entry.asset.id] = entry
    }

    public func resetInterrupted() async throws -> Int {
        var count = 0
        for (id, entry) in entries where entry.state == .uploading {
            var e = entry
            e.state = .pending
            entries[id] = e
            count += 1
        }
        return count
    }

    public func stats() async throws -> QueueStats {
        var s = QueueStats()
        for entry in entries.values {
            switch entry.state {
            case .pending: s.pending += 1
            case .uploading: s.uploading += 1
            case .done: s.done += 1
            case .failed: s.failed += 1
            case .skipped: s.skipped += 1
            }
        }
        return s
    }

    @discardableResult
    public func removeUnsentPhotos(createdBefore date: Date) async throws -> Int {
        let ids = entries.values.filter { entry in
            guard case .photo = entry.asset.kind, entry.asset.creationDate < date else { return false }
            switch entry.state {
            case .pending, .failed: return true
            default: return false
            }
        }.map(\.asset.id)
        for id in ids { entries[id] = nil }
        return ids.count
    }

    /// Siehe `SQLiteQueueStore.removeUnsentPhotos(notIn:)`.
    @discardableResult
    public func removeUnsentPhotos(notIn allowed: Set<String>) async throws -> Int {
        let ids = entries.values.filter { entry in
            guard case .photo = entry.asset.kind, !allowed.contains(entry.asset.baseID) else { return false }
            switch entry.state {
            case .pending, .failed: return true
            default: return false
            }
        }.map(\.asset.id)
        for id in ids { entries[id] = nil }
        return ids.count
    }

    public func entry(for id: String) -> QueueEntry? {
        entries[id]
    }
}
