import Contacts
import CryptoKit
import FotoSyncCore
import Foundation

// MARK: - Ordner aus der Dateien-App

/// Ordner, die der Nutzer in der Dateien-App freigegeben hat (z. B. „Downloads“ oder ein
/// Ordner in iCloud Drive). iOS erlaubt den Zugriff nur auf so ausgewählte Ordner; die
/// Freigabe wird als Lesezeichen gespeichert und bleibt nach einem Neustart gültig.
struct FolderSource: Codable, Identifiable, Equatable, Sendable {
    /// Kurzer, stabiler Schlüssel, Teil der Eintrags-ID.
    let id: String
    var name: String
    var bookmark: Data
}

enum FolderSources {
    private static let key = "folderSources"

    static func load(from defaults: UserDefaults = .standard) -> [FolderSource] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([FolderSource].self, from: data)) ?? []
    }

    static func save(_ sources: [FolderSource], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(sources) { defaults.set(data, forKey: key) }
    }

    /// Speichert einen Ordner, den der Nutzer im Dateiauswahl-Dialog gewählt hat.
    static func add(_ url: URL) throws -> FolderSource {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var sources = load()
        let name = RemotePathBuilder.sanitize(url.lastPathComponent)
        // Gleicher Name schon vorhanden: Zahl anhängen, damit die Ordner auf dem NAS getrennt bleiben.
        var unique = name
        var n = 2
        while sources.contains(where: { $0.name == unique }) { unique = "\(name) \(n)"; n += 1 }
        let source = FolderSource(id: String(UUID().uuidString.prefix(8)).lowercased(), name: unique, bookmark: bookmark)
        sources.append(source)
        save(sources)
        return source
    }

    static func remove(_ source: FolderSource) {
        save(load().filter { $0.id != source.id })
    }

    /// Löst das Lesezeichen auf und erneuert es, wenn iOS es als veraltet meldet.
    static func resolve(_ source: FolderSource) throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: source.bookmark, options: [], relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        if stale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                var sources = load()
                if let i = sources.firstIndex(where: { $0.id == source.id }) {
                    sources[i].bookmark = fresh
                    save(sources)
                }
            }
        }
        return url
    }

    /// Alle Dateien der freigegebenen Ordner, die noch nicht in der Warteschlange stehen.
    ///
    /// Die ID enthält Grösse und Änderungszeit: Eine geänderte Datei wird erneut gesichert
    /// und ersetzt die alte Fassung auf dem NAS.
    static func newFiles(known: Set<String>) -> (assets: [AssetDescriptor], problems: [String]) {
        var result: [AssetDescriptor] = []
        var problems: [String] = []
        for source in load() {
            guard let root = try? resolve(source) else {
                problems.append(String(localized: "Ordner „\(source.name)“ ist nicht mehr erreichbar. Bitte in den Einstellungen neu wählen."))
                continue
            }
            let accessing = root.startAccessingSecurityScopedResource()
            defer { if accessing { root.stopAccessingSecurityScopedResource() } }
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .isPackageKey]
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                problems.append(String(localized: "Ordner „\(source.name)“ konnte nicht gelesen werden."))
                continue
            }
            let rootPath = root.standardizedFileURL.path
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true else { continue }
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(rootPath + "/") else { continue }
                let relative = String(path.dropFirst(rootPath.count + 1))
                let size = values.fileSize ?? 0
                let modified = values.contentModificationDate ?? Date(timeIntervalSince1970: 0)
                let id = AssetDescriptor.filePrefix
                    + "\(source.id):\(size):\(Int(modified.timeIntervalSince1970)):\(relative)"
                guard !known.contains(id) else { continue }
                result.append(AssetDescriptor(id: id, creationDate: modified,
                                              originalFilename: source.name + "/" + relative))
            }
        }
        return (result, problems)
    }

    /// Zerlegt eine Datei-ID in Ordner-Schlüssel und relativen Pfad.
    static func parse(_ id: String) -> (sourceID: String, relativePath: String)? {
        guard id.hasPrefix(AssetDescriptor.filePrefix) else { return nil }
        let parts = id.dropFirst(AssetDescriptor.filePrefix.count)
            .split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, !parts[3].isEmpty else { return nil }
        return (String(parts[0]), String(parts[3]))
    }
}

// MARK: - Kontakte

/// Sichert alle Kontakte als eine vCard-Datei. Eine neue Datei entsteht nur, wenn sich
/// die Kontakte geändert haben.
enum ContactsBackup {
    static var isAuthorized: Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        return status == .authorized || status == .limited
    }

    static func requestAccess() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    static func vCardData() throws -> Data {
        let store = CNContactStore()
        let keys = [CNContactVCardSerialization.descriptorForRequiredKeys()]
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .familyName
        var contacts: [CNContact] = []
        try store.enumerateContacts(with: request) { contact, _ in contacts.append(contact) }
        return try CNContactVCardSerialization.data(with: contacts)
    }

    /// Ein Eintrag für den aktuellen Stand, falls er noch nicht gesichert ist.
    static func newEntry(known: Set<String>, now: Date = Date()) -> AssetDescriptor? {
        guard isAuthorized, let data = try? vCardData(), !data.isEmpty else { return nil }
        let hash = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let id = AssetDescriptor.contactsPrefix + hash
        guard !known.contains(id) else { return nil }
        let stamp = now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        return AssetDescriptor(id: id, creationDate: now, originalFilename: "\(FolderNames.contacts(AppLanguage.code))_\(stamp).vcf")
    }
}

// MARK: - Exporter für alle Arten

/// Leitet den Export je nach Art an die Fotomediathek, die Ordner oder die Kontakte weiter.
/// Liefert immer eine eigene temporäre Kopie, denn der Sync-Kern löscht die Datei danach.
final class CombinedExporter: AssetExporter, @unchecked Sendable {
    enum FileError: LocalizedError, PermanentAssetError {
        case sourceRemoved
        case fileGone

        var errorDescription: String? {
            switch self {
            case .sourceRemoved: return String(localized: "Der Ordner wird nicht mehr gesichert.")
            case .fileGone: return String(localized: "Datei wurde inzwischen gelöscht oder verschoben.")
            }
        }
    }

    private let photos: PhotoLibrary
    private let tempDirectory: URL

    init(photos: PhotoLibrary) {
        self.photos = photos
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    func exportOriginal(of asset: AssetDescriptor) async throws -> URL {
        switch asset.kind {
        case .photo: return try await photos.exportOriginal(of: asset)
        case .contacts: return try exportContacts()
        case .file: return try await exportFile(asset)
        }
    }

    private func exportContacts() throws -> URL {
        let data = try ContactsBackup.vCardData()
        let target = tempDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: target, options: [.completeFileProtectionUntilFirstUserAuthentication])
        return target
    }

    private func exportFile(_ asset: AssetDescriptor) async throws -> URL {
        guard let parsed = FolderSources.parse(asset.id),
              let source = FolderSources.load().first(where: { $0.id == parsed.sourceID }) else {
            throw FileError.sourceRemoved
        }
        let relative = parsed.relativePath
        let root = try FolderSources.resolve(source)
        let target = tempDirectory.appendingPathComponent(UUID().uuidString)
        let task = Task.detached { () throws -> Void in
            let accessing = root.startAccessingSecurityScopedResource()
            defer { if accessing { root.stopAccessingSecurityScopedResource() } }
            let file = root.appendingPathComponent(relative)
            // Nur innerhalb des freigegebenen Ordners (kein „..“ im Pfad).
            // Auch symbolische Links auflösen: ein Link im Ordner darf nicht nach aussen zeigen.
            let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            guard file.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
                  file.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(base) else {
                throw FileError.fileGone
            }
            var coordinationError: NSError?
            var copyError: Error?
            // Der Koordinator lädt Dateien aus iCloud Drive bei Bedarf herunter.
            NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordinationError) { url in
                do { try FileManager.default.copyItem(at: url, to: target) } catch { copyError = error }
            }
            if let error = coordinationError ?? copyError {
                if !FileManager.default.fileExists(atPath: file.path) { throw FileError.fileGone }
                throw error
            }
        }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }
}
