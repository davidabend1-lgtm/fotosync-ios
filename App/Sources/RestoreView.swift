import FotoSyncCore
import ImageIO
import Photos
import SwiftUI
import UIKit

/// „Wiederherstellen“: Fotos und Videos auf dem NAS durchblättern und ausgewählte
/// zurück in die Fotos-App holen, z. B. nach „Speicher freigeben“ oder auf einem neuen iPhone.
/// Zurückgeholte Fotos werden als gesichert vermerkt, damit sie nicht doppelt aufs NAS gehen.
@MainActor
@Observable
final class RestoreSession {
    let settings: SyncSettings
    private let storage: SMBRemoteStorage?
    /// Immer nur ein NAS-Auftrag gleichzeitig (eine SMB-Sitzung).
    private let gate = AsyncGate()
    private let thumbnails = NSCache<NSString, UIImage>()

    init() {
        settings = SyncSettings.load()
        if let password = Keychain.loadPassword(), settings.isComplete {
            storage = SMBRemoteStorage(config: settings.storageConfig(password: password))
        } else {
            storage = nil
        }
        thumbnails.countLimit = 400
    }

    /// Ordner der eigenen Fotos auf dem NAS, z. B. "Fotos/Anna".
    var baseFolder: String {
        [settings.pathBuilder.root, settings.pathBuilder.owner].filter { !$0.isEmpty }.joined(separator: "/")
    }

    var isConfigured: Bool { storage != nil }

    func subfolders(of path: String) async throws -> [String] {
        guard let storage else { return [] }
        return try await gate.run { try await storage.subfolders(of: path) }
    }

    func files(in path: String) async throws -> [String: Int64] {
        guard let storage else { return [:] }
        return try await gate.run { try await storage.files(in: path) }
    }

    func download(_ path: String) async throws -> URL {
        guard let storage else { throw CancellationError() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Restore", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = (path as NSString).lastPathComponent
        let local = dir.appendingPathComponent(UUID().uuidString + "-" + name)
        do {
            try await gate.run { try await storage.download(at: path, to: local) }
        } catch {
            try? FileManager.default.removeItem(at: local)
            throw error
        }
        return local
    }

    /// Kleines Vorschaubild eines Fotos auf dem NAS (lädt die Datei, höchstens 40 MB).
    func thumbnail(for path: String, size: Int64) async -> UIImage? {
        if let cached = thumbnails.object(forKey: path as NSString) { return cached }
        guard size > 0, size <= 40_000_000, let local = try? await download(path) else { return nil }
        defer { try? FileManager.default.removeItem(at: local) }
        let image = await Task.detached { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(local as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 300,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
        if let image { thumbnails.setObject(image, forKey: path as NSString) }
        return image
    }

    func disconnect() {
        guard let storage else { return }
        Task { await storage.disconnect() }
    }
}

// MARK: - Ordner wählen

struct RestoreView: View {
    @State private var session = RestoreSession()
    @State private var years: [String] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            if !session.isConfigured {
                Text("Bitte zuerst die NAS-Einstellungen ausfüllen.")
            } else if loading {
                HStack { ProgressView(); Text("Verbinde mit dem NAS …") }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else if years.isEmpty {
                Text("Auf dem NAS liegen noch keine gesicherten Fotos.")
            } else {
                Section {
                    ForEach(years, id: \.self) { year in
                        NavigationLink(year) {
                            RestoreMonthsView(session: session, path: session.baseFolder + "/" + year, title: year)
                        }
                    }
                } footer: {
                    Text("Wähle Fotos und Videos aus, die wieder in die Fotos-App sollen. Live Photos kommen als Live Photos zurück. Was noch auf dem iPhone ist, ist markiert.")
                }
            }
        }
        .navigationTitle("Wiederherstellen")
        .task { await load() }
        .onDisappear { session.disconnect() }
    }

    private func load() async {
        guard session.isConfigured, years.isEmpty else { loading = false; return }
        guard await HomeNetwork.isOnWiFi() else {
            error = String(localized: "Nicht im WLAN. Das NAS ist nur zu Hause erreichbar.")
            loading = false
            return
        }
        do {
            years = try await session.subfolders(of: session.baseFolder)
                .filter { $0.count == 4 && $0.allSatisfy(\.isNumber) }
                .sorted(by: >)
        } catch {
            self.error = String(localized: "NAS nicht erreichbar: \(ErrorText.describe(error))")
        }
        loading = false
    }
}

struct RestoreMonthsView: View {
    let session: RestoreSession
    let path: String
    let title: String
    @State private var months: [String] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            if loading {
                ProgressView()
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                ForEach(months, id: \.self) { month in
                    NavigationLink(month) {
                        RestoreFolderView(session: session, path: path + "/" + month, title: month)
                    }
                }
            }
        }
        .navigationTitle(title)
        .task {
            guard months.isEmpty else { return }
            do {
                months = try await session.subfolders(of: path)
            } catch {
                self.error = String(localized: "NAS nicht erreichbar: \(ErrorText.describe(error))")
            }
            loading = false
        }
    }
}

// MARK: - Fotos eines Monats

struct RestoreFolderView: View {
    let session: RestoreSession
    let path: String
    let title: String

    @State private var items: [RestoreItem] = []
    /// Fotos, die noch auf dem iPhone sind (Hauptdatei).
    @State private var onDevice: Set<String> = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var error: String?
    @State private var progress: (done: Int, total: Int)?
    @State private var result: String?
    @State private var work: Task<Void, Never>?

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 4)]

    var body: some View {
        ScrollView {
            if loading {
                ProgressView().padding()
            } else if let error {
                Text(error).foregroundStyle(.red).padding()
            } else if items.isEmpty {
                Text("In diesem Ordner liegen keine Fotos oder Videos.").padding()
            } else {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(items) { item in
                        RestoreTile(session: session, folder: path, item: item,
                                    isSelected: selected.contains(item.id),
                                    isOnDevice: onDevice.contains(item.id))
                            .onTapGesture { toggle(item) }
                    }
                }
                .padding(4)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(allMissingSelected ? String(localized: "Keine") : String(localized: "Fehlende")) {
                        selected = allMissingSelected ? [] : Set(items.map(\.id)).subtracting(onDevice)
                    }
                    .disabled(progress != nil)
                    .accessibilityHint(Text("Wählt alle Fotos aus, die nicht mehr auf dem iPhone sind."))
                }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .task { await load() }
        .onDisappear { work?.cancel() }
    }

    private var allMissingSelected: Bool {
        let missing = Set(items.map(\.id)).subtracting(onDevice)
        return !missing.isEmpty && selected == missing
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let progress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                    Text("\(progress.done) von \(progress.total) zurückgeholt")
                }
                Button("Abbrechen", role: .cancel) { work?.cancel() }
            } else {
                if let result {
                    Text(result).font(.callout)
                }
                Button {
                    restore()
                } label: {
                    Text(selected.count == 1 ? String(localized: "1 Foto zurück aufs iPhone")
                                             : String(localized: "\(selected.count) Fotos zurück aufs iPhone"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty)
            }
        }
        .padding()
        .background(.bar)
    }

    private func toggle(_ item: RestoreItem) {
        guard progress == nil else { return }
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    private func load() async {
        guard items.isEmpty else { return }
        do {
            let files = try await session.files(in: path)
            items = RestoreCatalog.items(from: files)
            onDevice = await Self.stillOnDevice(items: items, folder: path)
        } catch {
            self.error = String(localized: "NAS nicht erreichbar: \(ErrorText.describe(error))")
        }
        loading = false
    }

    /// Welche Fotos des Ordners sind laut Warteschlange von diesem iPhone und noch da?
    private static func stillOnDevice(items: [RestoreItem], folder: String) async -> Set<String> {
        guard let store = try? SyncCoordinator.shared.queueStore(),
              let byName = try? await store.doneIdentifiers(inRemoteFolder: folder) else { return [] }
        var idForItem: [String: String] = [:]
        for item in items {
            if let id = byName[item.mainFile] {
                idForItem[item.id] = AssetDescriptor(id: id, creationDate: Date(), originalFilename: "").baseID
            }
        }
        guard !idForItem.isEmpty else { return [] }
        return await Task.detached {
            let options = PHFetchOptions()
            options.includeHiddenAssets = true
            var present = Set<String>()
            PHAsset.fetchAssets(withLocalIdentifiers: Array(Set(idForItem.values)), options: options)
                .enumerateObjects { asset, _, _ in present.insert(asset.localIdentifier) }
            return Set(idForItem.filter { present.contains($0.value) }.keys)
        }.value
    }

    private func restore() {
        let chosen = items.filter { selected.contains($0.id) }
        guard !chosen.isEmpty else { return }
        result = nil
        progress = (0, chosen.count)
        UIApplication.shared.isIdleTimerDisabled = true
        work = Task {
            var done = 0
            var failed = 0
            for item in chosen {
                if Task.isCancelled { break }
                do {
                    try await PhotoRestorer.restore(item, folder: path, session: session)
                    done += 1
                    selected.remove(item.id)
                    onDevice.insert(item.id)
                } catch is CancellationError {
                    break
                } catch {
                    failed += 1
                    Diagnostics.shared.note("Wiederherstellen fehlgeschlagen: \(ErrorText.describe(error))")
                }
                progress = (done + failed, chosen.count)
            }
            progress = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if failed > 0 {
                result = String(localized: "\(done) zurückgeholt, \(failed) fehlgeschlagen.")
            } else {
                result = done == 1 ? String(localized: "1 Foto ist wieder in der Fotos-App.")
                                   : String(localized: "\(done) Fotos sind wieder in der Fotos-App.")
            }
        }
    }
}

private struct RestoreTile: View {
    let session: RestoreSession
    let folder: String
    let item: RestoreItem
    let isSelected: Bool
    let isOnDevice: Bool
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: item.kind == .video ? "video" : "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    switch item.kind {
                    case .video: Image(systemName: "video.fill")
                    case .livePhoto: Image(systemName: "livephoto")
                    case .photo: EmptyView()
                    }
                    if item.isEdited { Image(systemName: "slider.horizontal.3") }
                }
                .font(.caption)
                .foregroundStyle(.white)
                .shadow(radius: 2)
                .padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(4)
                } else if isOnDevice {
                    Image(systemName: "iphone")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.4), in: Circle())
                        .padding(4)
                }
            }
            .opacity(isOnDevice && !isSelected ? 0.6 : 1)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityText))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .task(id: item.id) {
                guard image == nil, item.kind != .video else { return }
                let size = item.pairedVideo == nil ? item.size : 0
                image = await session.thumbnail(for: folder + "/" + item.mainFile, size: size > 0 ? size : 40_000_000)
            }
    }

    private var accessibilityText: String {
        var text = item.displayName
        if let date = item.captureDate { text += ", " + date.formatted(date: .abbreviated, time: .shortened) }
        if isOnDevice { text += ", " + String(localized: "noch auf dem iPhone") }
        return text
    }
}

// MARK: - Zurück in die Fotos-App

enum PhotoRestorer {
    enum RestoreError: LocalizedError {
        case notAuthorized
        case importFailed

        var errorDescription: String? {
            switch self {
            case .notAuthorized: return String(localized: "Kein Zugriff auf die Fotos. Bitte in den Einstellungen erlauben.")
            case .importFailed: return String(localized: "Die Fotos-App hat die Datei nicht übernommen.")
            }
        }
    }

    /// Lädt ein Foto (mit Live-Video) vom NAS und legt es in der Fotos-App an.
    @MainActor
    static func restore(_ item: RestoreItem, folder: String, session: RestoreSession) async throws {
        guard PhotoLibrary.isAuthorized else { throw RestoreError.notAuthorized }
        let main = try await session.download(folder + "/" + item.mainFile)
        var paired: URL?
        defer {
            try? FileManager.default.removeItem(at: main)
            if let paired { try? FileManager.default.removeItem(at: paired) }
        }
        if let video = item.pairedVideo {
            paired = try await session.download(folder + "/" + video)
        }
        try Task.checkCancellation()

        let box = PlaceholderBox()
        let displayName = item.displayName
        let pairedName = item.pairedVideo.map { video in
            (displayName as NSString).deletingPathExtension + "." + (video as NSString).pathExtension
        }
        let kind = item.kind
        let date = item.captureDate
        let pairedURL = paired
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = displayName
            switch kind {
            case .video:
                request.addResource(with: .video, fileURL: main, options: options)
            case .photo:
                request.addResource(with: .photo, fileURL: main, options: options)
            case .livePhoto:
                request.addResource(with: .photo, fileURL: main, options: options)
                if let pairedURL {
                    let videoOptions = PHAssetResourceCreationOptions()
                    videoOptions.originalFilename = pairedName
                    request.addResource(with: .pairedVideo, fileURL: pairedURL, options: videoOptions)
                }
            }
            if let date { request.creationDate = date }
            box.id = request.placeholderForCreatedAsset?.localIdentifier
        }
        guard let newID = box.id else { throw RestoreError.importFailed }
        await markBackedUp(newID: newID, item: item, folder: folder, settings: session.settings)
    }

    /// Das zurückgeholte Foto liegt schon auf dem NAS: als gesichert vermerken,
    /// sonst würde der nächste Lauf es als neues Foto ein zweites Mal hochladen.
    @MainActor
    private static func markBackedUp(newID: String, item: RestoreItem, folder: String, settings: SyncSettings) async {
        let variants = settings.photoVariants
        let descriptors = await Task.detached { PhotoLibrary().descriptors(for: [newID], variants: variants) }.value
        let entries: [QueueEntry] = descriptors.compactMap { asset in
            guard case .photo(let variant) = asset.kind else { return nil }
            switch variant {
            case .original: return QueueEntry(asset: asset, remotePath: folder + "/" + item.mainFile, state: .done)
            case .live: return item.pairedVideo.map { QueueEntry(asset: asset, remotePath: folder + "/" + $0, state: .done) }
            default: return nil
            }
        }
        guard let store = try? SyncCoordinator.shared.queueStore() else { return }
        _ = try? await store.insertIfMissing(entries)
        await SyncCoordinator.shared.refreshStats()
    }
}

private final class PlaceholderBox: @unchecked Sendable {
    var id: String?
}
