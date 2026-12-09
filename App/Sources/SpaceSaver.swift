import AVFoundation
import FotoSyncCore
import Photos
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Auswahl

/// Was mit gesicherten Fotos auf dem iPhone geschehen soll.
enum SpaceAction: String, CaseIterable, Identifiable {
    /// Vom iPhone löschen (Original bleibt auf dem NAS).
    case delete
    /// Durch eine kleinere Kopie ersetzen (Original bleibt auf dem NAS).
    case shrink

    var id: String { rawValue }
    var title: String {
        switch self {
        case .delete: return String(localized: "Löschen")
        case .shrink: return String(localized: "Kleinere Kopie behalten")
        }
    }
}

enum SpaceMedia: String, CaseIterable, Identifiable {
    case all, photos, videos, screenshots, largeVideos

    /// Ab dieser Grösse gilt ein Video als gross.
    static let largeVideoBytes: Int64 = 100_000_000

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return String(localized: "Fotos und Videos")
        case .photos: return String(localized: "Nur Fotos")
        case .videos: return String(localized: "Nur Videos")
        case .screenshots: return String(localized: "Bildschirmfotos")
        case .largeVideos: return String(localized: "Grosse Videos (ab 100 MB)")
        }
    }

    /// Grobe Auswahl ohne Dateigrösse (die ist teuer und folgt erst bei der Prüfung).
    func matches(_ asset: PHAsset) -> Bool {
        switch self {
        case .all: return asset.mediaType == .image || asset.mediaType == .video
        case .photos: return asset.mediaType == .image
        case .videos, .largeVideos: return asset.mediaType == .video
        case .screenshots: return asset.mediaType == .image && asset.mediaSubtypes.contains(.photoScreenshot)
        }
    }

    /// Feine Auswahl mit der Grösse des Originals.
    func matches(_ candidate: DeletionCandidate) -> Bool {
        guard self == .largeVideos else { return true }
        return (candidate.files.first?.size ?? 0) >= Self.largeVideoBytes
    }
}

/// Kopien, die FotoNest selbst erstellt hat. Sie werden nicht noch einmal gesichert
/// (das Original liegt schon auf dem NAS) und nicht noch einmal verkleinert.
enum ShrunkCopies {
    private static let key = "shrunkCopies"

    static func load() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func add(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        UserDefaults.standard.set(Array(load().union(ids)), forKey: key)
    }
}

// MARK: - Ablauf

struct YearCount: Identifiable, Equatable {
    let year: Int
    let count: Int
    var id: Int { year }
}

@MainActor
@Observable
final class SpaceSaverModel {
    enum Step: Equatable {
        case choosing
        case checking(done: Int, total: Int)
        case checked
        case working(done: Int, total: Int)
        case finished(String)
        case failed(String)
    }

    var action: SpaceAction = .delete
    var media: SpaceMedia = .all
    var selectedYears: Set<Int> = []
    /// Favoriten nie löschen oder verkleinern.
    var keepFavorites = true
    var pickedIDs: [String] = []
    var step: Step = .choosing
    private(set) var yearCounts: [YearCount] = []
    private(set) var report: DeletionReport?
    private var checkedAction: SpaceAction = .delete
    private var checkedAt = Date()

    var hasSelection: Bool { !selectedYears.isEmpty || !pickedIDs.isEmpty }
    var isBusy: Bool {
        switch step {
        case .checking, .working: return true
        default: return false
        }
    }

    /// Zahl der Fotos und Videos je Aufnahmejahr, neueste zuerst.
    func loadYears() async {
        let media = self.media
        let keepFavorites = self.keepFavorites
        let counts = await Task.detached { () -> [(Int, Int)] in
            guard PhotoLibrary.isAuthorized else { return [] }
            let copies = ShrunkCopies.load()
            var byYear: [Int: Int] = [:]
            let calendar = Calendar.current
            PHAsset.fetchAssets(with: nil).enumerateObjects { asset, _, _ in
                guard media.matches(asset), !copies.contains(asset.localIdentifier),
                      !(keepFavorites && asset.isFavorite), let date = asset.creationDate else { return }
                if media == .largeVideos,
                   let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .video }),
                   (PhotoLibrary.fileSize(of: resource) ?? 0) < SpaceMedia.largeVideoBytes { return }
                byYear[calendar.component(.year, from: date), default: 0] += 1
            }
            return byYear.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
        }.value
        yearCounts = counts.map { YearCount(year: $0.0, count: $0.1) }
        selectedYears = selectedYears.filter { year in counts.contains { $0.0 == year } }
    }

    /// Prüft für jedes ausgewählte Foto, ob es vollständig auf dem NAS liegt.
    func check() async {
        let sync = SyncCoordinator.shared
        guard !sync.isRunning else {
            step = .failed(String(localized: "Es läuft gerade eine Sicherung. Bitte warten, bis sie fertig ist."))
            return
        }
        let settings = SyncSettings.load()
        guard settings.isComplete, let password = Keychain.loadPassword() else {
            step = .failed(String(localized: "Bitte zuerst die NAS-Einstellungen ausfüllen."))
            return
        }
        guard await HomeNetwork.isOnWiFi() else {
            step = .failed(String(localized: "Nicht im WLAN. Ob die Fotos auf dem NAS liegen, lässt sich nur zu Hause prüfen."))
            return
        }
        let years = selectedYears
        let picked = pickedIDs
        let media = self.media
        let keepFavorites = self.keepFavorites
        let variants = settings.photoVariants
        checkedAction = action
        checkedAt = Date()
        step = .checking(done: 0, total: 0)
        report = nil

        let candidates = await Task.detached {
            Self.candidates(years: years, picked: picked, media: media, keepFavorites: keepFavorites,
                            variants: variants)
        }.value
        guard !candidates.isEmpty else {
            step = .failed(String(localized: "Keine passenden Fotos oder Videos ausgewählt."))
            return
        }
        step = .checking(done: 0, total: candidates.count)

        let remote = SMBRemoteStorage(config: settings.storageConfig(password: password))
        defer { Task { await remote.disconnect() } }
        do {
            let ids = candidates.flatMap { $0.files.map(\.asset.id) }
            let recorded = (try? await sync.queueStore().remotePaths(for: ids)) ?? [:]
            let verifier = DeletionVerifier(remote: remote, pathBuilder: settings.pathBuilder)
            let total = candidates.count
            let result = try await verifier.verify(candidates, recordedPaths: recorded) { done in
                Task { @MainActor in
                    if case .checking = self.step { self.step = .checking(done: done, total: total) }
                }
            }
            report = result
            step = .checked
        } catch {
            step = .failed(String(localized: "Prüfung nicht möglich: \(ErrorText.describe(error))"))
        }
    }

    nonisolated private static func candidates(years: Set<Int>, picked: [String], media: SpaceMedia,
                                               keepFavorites: Bool,
                                               variants: Set<PhotoVariant>) -> [DeletionCandidate] {
        let copies = ShrunkCopies.load()
        var seen = Set<String>()
        var assets: [PHAsset] = []
        // Von Hand ausgewählte Fotos gelten auch, wenn sie Favoriten sind.
        let pickedSet = Set(picked)
        let calendar = Calendar.current
        if !years.isEmpty {
            PHAsset.fetchAssets(with: nil).enumerateObjects { asset, _, _ in
                guard let date = asset.creationDate, years.contains(calendar.component(.year, from: date)) else { return }
                assets.append(asset)
            }
        }
        if !picked.isEmpty {
            PHAsset.fetchAssets(withLocalIdentifiers: picked, options: nil).enumerateObjects { asset, _, _ in
                assets.append(asset)
            }
        }
        return assets.compactMap { asset in
            guard media.matches(asset), !copies.contains(asset.localIdentifier),
                  !(keepFavorites && asset.isFavorite && !pickedSet.contains(asset.localIdentifier)),
                  seen.insert(asset.localIdentifier).inserted else { return nil }
            let candidate = PhotoLibrary.deletionCandidate(for: asset, variants: variants)
            return media.matches(candidate) ? candidate : nil
        }
    }

    /// Löscht die geprüften Fotos oder ersetzt sie durch kleinere Kopien. iOS fragt vorher nach.
    func perform() async {
        guard let report, !report.safeIDs.isEmpty else { return }
        // Seit der Prüfung bearbeitete Fotos (neue Fassung noch nicht auf dem NAS) bleiben.
        let ids = Self.unchanged(report.safeIDs, since: checkedAt)
        guard !ids.isEmpty else {
            step = .failed(String(localized: "Die Fotos wurden seit der Prüfung geändert. Bitte zuerst sichern und erneut prüfen."))
            return
        }
        do {
            switch checkedAction {
            case .delete:
                step = .working(done: 0, total: ids.count)
                try await Self.delete(ids)
                step = .finished(String(localized: "\(ids.count) Fotos und Videos gelöscht. Sie liegen 30 Tage unter „Zuletzt gelöscht“ in der Fotos-App und bleiben auf dem NAS."))
            case .shrink:
                let replaced = try await shrink(ids)
                step = .finished(String(localized: "\(replaced) Fotos und Videos durch kleinere Kopien ersetzt. Die Originale liegen 30 Tage unter „Zuletzt gelöscht“ in der Fotos-App und bleiben auf dem NAS."))
            }
            self.report = nil
            pickedIDs = []
            await loadYears()
        } catch {
            step = .failed(Self.describe(error))
        }
    }

    private static func unchanged(_ ids: [String], since date: Date) -> [String] {
        var result: [String] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            if (asset.modificationDate ?? .distantPast) <= date { result.append(asset.localIdentifier) }
        }
        return result
    }

    private static func describe(_ error: Error) -> String {
        if let photosError = error as? PHPhotosError, photosError.code == .userCancelled {
            return String(localized: "Abgebrochen. Es wurde nichts gelöscht.")
        }
        let ns = error as NSError
        if ns.domain == "PHPhotosErrorDomain" && ns.code == 3072 {
            return String(localized: "Abgebrochen. Es wurde nichts gelöscht.")
        }
        return String(localized: "Fehlgeschlagen: \(error.localizedDescription)")
    }

    private static func delete(_ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }

    /// Erstellt für jedes Foto eine kleinere Kopie und löscht in einem Schritt (eine
    /// Rückfrage von iOS) die Originale. Lehnt man ab, bleibt alles, wie es war.
    private func shrink(_ ids: [String]) async throws -> Int {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Verkleinert", isDirectory: true)
        try? FileManager.default.removeItem(at: temp)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        var prepared: [(asset: PHAsset, file: URL, isVideo: Bool)] = []
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var list: [PHAsset] = []
        assets.enumerateObjects { asset, _, _ in list.append(asset) }
        step = .working(done: 0, total: list.count)
        for (index, asset) in list.enumerated() {
            try Task.checkCancellation()
            let target = temp.appendingPathComponent(UUID().uuidString)
            // Einzelne Fehler (z. B. Original nicht aus iCloud ladbar): Foto bleibt unverändert.
            if asset.mediaType == .video {
                if let file = try? await Self.smallVideo(asset, to: target.appendingPathExtension("mp4")) {
                    prepared.append((asset, file, true))
                }
            } else if let file = try? await Self.smallPhoto(asset, to: target.appendingPathExtension("heic")) {
                prepared.append((asset, file, false))
            }
            step = .working(done: index + 1, total: list.count)
        }
        guard !prepared.isEmpty else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "Es konnte keine kleinere Kopie erstellt werden.")])
        }

        // Alben, in denen die Originale liegen, damit die Kopien dort wieder auftauchen.
        var albums: [String: [PHAssetCollection]] = [:]
        for item in prepared {
            var found: [PHAssetCollection] = []
            PHAssetCollection.fetchAssetCollectionsContaining(item.asset, with: .album, options: nil)
                .enumerateObjects { collection, _, _ in
                    if collection.canPerform(.addContent) { found.append(collection) }
                }
            albums[item.asset.localIdentifier] = found
        }

        var newIDs: [String] = []
        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [String] = []
            for item in prepared {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                request.addResource(with: item.isVideo ? .video : .photo, fileURL: item.file, options: options)
                request.creationDate = item.asset.creationDate
                request.location = item.asset.location
                request.isFavorite = item.asset.isFavorite
                request.isHidden = item.asset.isHidden
                if let placeholder = request.placeholderForCreatedAsset {
                    placeholders.append(placeholder.localIdentifier)
                    for album in albums[item.asset.localIdentifier] ?? [] {
                        PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
                    }
                }
            }
            PHAssetChangeRequest.deleteAssets(prepared.map(\.asset) as NSArray)
            newIDs = placeholders
        }
        // Die Kopien nicht noch einmal aufs NAS sichern: das Original liegt schon dort.
        ShrunkCopies.add(newIDs)
        return prepared.count
    }

    /// Längste Kante der Kopie in Pixeln (etwa 4 Megapixel bei 4:3).
    static let photoEdge: CGFloat = 2400

    private static func smallPhoto(_ asset: PHAsset, to target: URL) async throws -> URL {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.resizeMode = .exact
        options.version = .current
        let longest = CGFloat(max(asset.pixelWidth, asset.pixelHeight))
        let scale = longest > photoEdge ? photoEdge / longest : 1
        let size = CGSize(width: CGFloat(asset.pixelWidth) * scale, height: CGFloat(asset.pixelHeight) * scale)
        let image: UIImage = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit,
                                                  options: options) { image, info in
                guard !resumed else { return }
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                resumed = true
                if let image { continuation.resume(returning: image) } else {
                    continuation.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? CocoaError(.fileReadUnknown))
                }
            }
        }
        guard let data = image.heicData() else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: target)
        return target
    }

    private static func smallVideo(_ asset: PHAsset, to target: URL) async throws -> URL {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        let session: AVAssetExportSession = try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestExportSession(forVideo: asset, options: options,
                                                          exportPreset: AVAssetExportPresetHEVC1920x1080) { session, info in
                if let session { continuation.resume(returning: session) } else {
                    continuation.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? CocoaError(.fileReadUnknown))
                }
            }
        }
        try await session.export(to: target, as: .mp4)
        return target
    }
}

// MARK: - Ansicht

struct SpaceSaverView: View {
    @State private var model = SpaceSaverModel()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var confirmShrink = false

    var body: some View {
        Form {
            Section {
                Picker("Was soll passieren?", selection: $model.action) {
                    ForEach(SpaceAction.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Art", selection: $model.media) {
                    ForEach(SpaceMedia.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Favoriten behalten", isOn: $model.keepFavorites)
            } footer: {
                Text(model.action == .delete
                     ? LocalizedStringKey("Gelöscht wird nur, was vollständig auf dem NAS liegt (Datei vorhanden, gleiche Grösse). Alles andere bleibt auf dem iPhone. Achtung: Fotos in einer geteilten iCloud-Mediathek verschwinden auch für die anderen Teilnehmer.")
                     : LocalizedStringKey("Fotos werden durch eine Kopie mit etwa 4 Megapixeln ersetzt, Videos durch eine Fassung in Full HD. Aufnahmedatum, Ort, Favorit und Alben bleiben. Live Photos werden zu normalen Fotos, Bearbeitungen werden fest übernommen. Ersetzt wird nur, was vollständig auf dem NAS liegt."))
            }

            Section("Jahre") {
                if model.yearCounts.isEmpty {
                    Text("Keine Fotos gefunden.").foregroundStyle(.secondary)
                } else {
                    let all = Set(model.yearCounts.map(\.year))
                    Button(model.selectedYears == all ? String(localized: "Keine Jahre") : String(localized: "Alle Jahre")) {
                        model.selectedYears = model.selectedYears == all ? [] : all
                        model.step = .choosing
                    }
                }
                ForEach(model.yearCounts) { entry in
                    Toggle(isOn: Binding(
                        get: { model.selectedYears.contains(entry.year) },
                        set: { on in
                            if on { model.selectedYears.insert(entry.year) } else { model.selectedYears.remove(entry.year) }
                            model.step = .choosing
                        })) {
                        LabeledContent(String(entry.year), value: entry.count.formatted())
                    }
                }
            }

            Section {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: nil, selectionBehavior: .ordered,
                             matching: pickerFilter, preferredItemEncoding: .current, photoLibrary: .shared()) {
                    Label(model.pickedIDs.isEmpty ? String(localized: "Einzelne Fotos auswählen …")
                          : String(localized: "\(model.pickedIDs.count) einzeln ausgewählt"),
                          systemImage: "checkmark.circle")
                }
                if !model.pickedIDs.isEmpty {
                    Button("Einzelauswahl leeren", role: .destructive) {
                        model.pickedIDs = []
                        model.step = .choosing
                    }
                }
            } header: {
                Text("Einzelne Fotos")
            }

            Section {
                stepContent
            }
        }
        .navigationTitle("Speicher freigeben")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadYears() }
        .onChange(of: model.media) { _, _ in
            model.step = .choosing
            Task { await model.loadYears() }
        }
        .onChange(of: model.action) { _, _ in model.step = .choosing }
        .onChange(of: model.keepFavorites) { _, _ in
            model.step = .choosing
            Task { await model.loadYears() }
        }
        .onChange(of: pickerItems) { _, items in
            let ids = items.compactMap(\.itemIdentifier)
            guard !ids.isEmpty else { return }
            model.pickedIDs = Array(Set(model.pickedIDs).union(ids))
            pickerItems = []
            model.step = .choosing
        }
        .alert("Kleinere Kopien erstellen?", isPresented: $confirmShrink) {
            Button("Ersetzen", role: .destructive) { Task { await model.perform() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Die Originale verschwinden vom iPhone und bleiben auf dem NAS. iOS fragt gleich noch einmal nach.")
        }
        .interactiveDismissDisabled(model.isBusy)
    }

    private var pickerFilter: PHPickerFilter {
        switch model.media {
        case .all: return .any(of: [.images, .videos, .livePhotos])
        case .photos: return .any(of: [.images, .livePhotos])
        case .videos, .largeVideos: return .videos
        case .screenshots: return .screenshots
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch model.step {
        case .choosing:
            Button {
                Task { await model.check() }
            } label: {
                Label("Auf dem NAS prüfen", systemImage: "checkmark.shield")
            }
            .disabled(!model.hasSelection)
        case .checking(let done, let total):
            ProgressView(value: total == 0 ? 0 : Double(done), total: Double(max(total, 1))) {
                Text(total == 0 ? String(localized: "Fotos werden gesucht …") : String(localized: "Prüfe \(done) von \(total) …"))
            }
        case .checked:
            if let report = model.report {
                reportView(report)
            }
        case .working(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text("Kleinere Kopien: \(done) von \(total)")
            }
        case .finished(let message):
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Button("Weitere auswählen") { model.step = .choosing }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Button("Erneut prüfen") { Task { await model.check() } }
                .disabled(!model.hasSelection)
        }
    }

    @ViewBuilder
    private func reportView(_ report: DeletionReport) -> some View {
        let bytes = ByteCountFormatter.string(fromByteCount: report.safeBytes, countStyle: .file)
        if report.safeIDs.isEmpty {
            Label("Keines der ausgewählten Fotos liegt schon vollständig auf dem NAS. Zuerst sichern.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
        } else {
            Label("\(report.safeIDs.count) Fotos und Videos liegen vollständig auf dem NAS (\(bytes) auf dem iPhone).",
                  systemImage: "checkmark.shield.fill")
                .foregroundStyle(Theme.success)
        }
        if !report.notBackedUp.isEmpty {
            Text("\(report.notBackedUp.count) sind noch nicht vollständig gesichert und bleiben auf dem iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if !report.safeIDs.isEmpty {
            if model.action == .delete {
                Button(role: .destructive) {
                    Task { await model.perform() }
                } label: {
                    Label("\(report.safeIDs.count) vom iPhone löschen", systemImage: "trash")
                }
                Text("iOS fragt vor dem Löschen nach. Gelöschtes liegt danach noch 30 Tage unter „Zuletzt gelöscht“ in der Fotos-App.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button(role: .destructive) {
                    confirmShrink = true
                } label: {
                    Label("\(report.safeIDs.count) durch kleinere Kopien ersetzen", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                Text("Spart erfahrungsgemäss etwa 60 bis 80 Prozent. Die Originale liegen danach noch 30 Tage unter „Zuletzt gelöscht“; erst wenn sie dort weg sind, ist der Speicher frei.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
