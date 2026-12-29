import CoreGraphics
import FotoSyncCore
import Photos
import SwiftUI
import UIKit

// MARK: - Suche

/// Bildmerkmale der letzten Suche, damit die nächste nur neue und geänderte Fotos ansieht.
/// Liegt im Cache-Ordner: iOS darf die Datei löschen, dann dauert die Suche einmal länger.
struct CleanupCache: Codable {
    struct Entry: Codable {
        let modified: Date?
        let features: ImageFeatures
    }

    var entries: [String: Entry] = [:]

    private static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aufraeumen.plist")
    }

    static func load() -> CleanupCache {
        guard let data = try? Data(contentsOf: url),
              let cache = try? PropertyListDecoder().decode(CleanupCache.self, from: data) else { return CleanupCache() }
        return cache
    }

    func save() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(self).write(to: Self.url, options: .atomic)
    }
}

struct CleanupResult: Sendable {
    var duplicates: [CleanupGroup] = []
    var similar: [CleanupGroup] = []
    var screenshots: [CleanupPhoto] = []
    var videos: [CleanupPhoto] = []

    /// Nur noch, was es auf dem iPhone noch gibt. Gruppen mit einem einzigen Bild fallen weg.
    func keeping(_ existing: Set<String>) -> CleanupResult {
        func groups(_ list: [CleanupGroup]) -> [CleanupGroup] {
            list.compactMap { $0.keeping(existing) }
        }
        return CleanupResult(duplicates: groups(duplicates), similar: groups(similar),
                             screenshots: screenshots.filter { existing.contains($0.id) },
                             videos: videos.filter { existing.contains($0.id) })
    }

    var allIDs: Set<String> {
        Set((duplicates + similar).flatMap { $0.photos.map(\.id) } + (screenshots + videos).map(\.id))
    }
}

/// Durchsucht die Mediathek anhand kleiner Vorschaubilder. Es wird nichts aus iCloud geladen
/// und nichts verändert, alles passiert auf dem iPhone.
enum CleanupScanner {
    /// Videos ab dieser geschätzten Grösse gelten als gross.
    static let largeVideoBytes: Int64 = 50_000_000

    /// So viele Bilder werden auf einmal geladen.
    private static let chunk = 200
    /// Beim genauen Vergleich sind die Bilder grösser, darum weniger auf einmal.
    private static let detailChunk = 16

    enum Progress: Equatable, Sendable {
        /// Vorschaubilder neuer Fotos ansehen.
        case comparing(done: Int, total: Int)
        /// Mögliche Kopien genau vergleichen.
        case confirming(done: Int, total: Int)
    }

    /// `nil`: abgebrochen.
    static func scan(progress: @escaping @Sendable (Progress) -> Void) async -> CleanupResult? {
        let library = loadLibrary()
        let old = CleanupCache.load()
        var cache = CleanupCache()
        var open: [PHAsset] = []
        for asset in library.assets {
            if let entry = old.entries[asset.localIdentifier], entry.modified == asset.modificationDate {
                cache.entries[asset.localIdentifier] = entry
            } else {
                open.append(asset)
            }
        }
        progress(.comparing(done: 0, total: open.count))
        for start in stride(from: 0, to: open.count, by: chunk) {
            if Task.isCancelled { break }
            let part = Array(open[start..<min(start + chunk, open.count)])
            for (asset, features) in zip(part, await loadFeatures(part)) {
                guard let features else { continue }
                cache.entries[asset.localIdentifier] = .init(modified: asset.modificationDate, features: features)
            }
            progress(.comparing(done: start + part.count, total: open.count))
            // Zwischendurch speichern: Beendet iOS die App, geht es beim nächsten Mal hier weiter.
            if (start / chunk + 1).isMultiple(of: 25) { cache.save() }
        }
        // Auch bei Abbruch speichern: Die nächste Suche macht dort weiter.
        cache.save()
        if Task.isCancelled { return nil }

        let features = cache.entries.mapValues(\.features)
        var result = CleanupResult()
        let candidates = CleanupFinder.duplicateCandidates(library.photos, features: features,
                                                           isCancelled: { Task.isCancelled })
        let total = candidates.reduce(0) { $0 + $1.count }
        var done = 0
        for group in candidates {
            var confirmer = DuplicateConfirmer()
            for start in stride(from: 0, to: group.count, by: detailChunk) {
                if Task.isCancelled { return nil }
                let part = Array(group[start..<min(start + detailChunk, group.count)])
                let details = await loadDetails(part.map(\.id))
                for photo in part { confirmer.add(photo, detail: details[photo.id]) }
                done += part.count
                progress(.confirming(done: done, total: total))
            }
            result.duplicates += confirmer.groups
        }
        let reported = Set(result.duplicates.flatMap { $0.photos.map(\.id) })
        result.similar = CleanupFinder.similar(library.photos, features: features, excluding: reported)
        result.screenshots = library.photos.filter(\.isScreenshot)
        result.videos = library.photos.filter { $0.isVideo && $0.estimatedVideoBytes >= largeVideoBytes }
            .sorted { $0.estimatedVideoBytes > $1.estimatedVideoBytes }
        return Task.isCancelled ? nil : result
    }

    /// Alle eigenen Fotos und Videos, neueste zuerst. Ohne Serien (die löscht Picture Nest nie)
    /// und ohne die verkleinerten Kopien, deren Original nur noch auf dem NAS liegt.
    private static func loadLibrary() -> (photos: [CleanupPhoto], assets: [PHAsset]) {
        let copies = ShrunkCopies.load()
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = [.typeUserLibrary]
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var photos: [CleanupPhoto] = []
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image || asset.mediaType == .video, asset.burstIdentifier == nil,
                  !copies.contains(asset.localIdentifier) else { return }
            photos.append(CleanupPhoto(
                id: asset.localIdentifier, date: asset.creationDate, width: asset.pixelWidth, height: asset.pixelHeight,
                duration: asset.duration, isVideo: asset.mediaType == .video,
                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot), isFavorite: asset.isFavorite,
                isEdited: asset.hasAdjustments, isLive: asset.mediaSubtypes.contains(.photoLive)))
            assets.append(asset)
        }
        return (photos, assets)
    }

    /// Merkmale mehrerer Fotos, auf mehreren Kernen. Läuft ausserhalb der Swift-Threads, weil
    /// PhotoKit hier wartet, bis das Bild da ist.
    private static func loadFeatures(_ assets: [PHAsset]) async -> [ImageFeatures?] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let lock = NSLock()
                var result = [ImageFeatures?](repeating: nil, count: assets.count)
                DispatchQueue.concurrentPerform(iterations: assets.count) { index in
                    autoreleasepool {
                        // Gerade erst gespeicherte Fotos haben manchmal noch kein fertiges Vorschaubild:
                        // dann aus dem Foto selbst verkleinern.
                        guard let image = thumbnail(assets[index], side: 120, mode: .fastFormat)
                            ?? thumbnail(assets[index], side: 120, mode: .highQualityFormat) else { return }
                        let features = Self.features(of: image)
                        lock.withLock { result[index] = features }
                    }
                }
                continuation.resume(returning: result)
            }
        }
    }

    private static func loadDetails(_ ids: [String]) async -> [String: ImageDetail] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var assets: [PHAsset] = []
                PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                    assets.append(asset)
                }
                let lock = NSLock()
                var result: [String: ImageDetail] = [:]
                DispatchQueue.concurrentPerform(iterations: assets.count) { index in
                    autoreleasepool {
                        guard let image = thumbnail(assets[index], side: 512, mode: .highQualityFormat) else { return }
                        let detail = Self.detail(of: image)
                        lock.withLock { result[assets[index].localIdentifier] = detail }
                    }
                }
                continuation.resume(returning: result)
            }
        }
    }

    /// Das auf dem iPhone vorhandene Vorschaubild, ohne iCloud.
    private static func thumbnail(_ asset: PHAsset, side: CGFloat, mode: PHImageRequestOptionsDeliveryMode) -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = mode
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        var result: UIImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                              contentMode: .aspectFit, options: options) { image, _ in
            result = image
        }
        return result
    }

    static func features(of image: UIImage) -> ImageFeatures? {
        let side = 96
        return draw(image, side: side, space: CGColorSpaceCreateDeviceRGB(), bytesPerPixel: 4,
                    info: CGImageAlphaInfo.noneSkipLast.rawValue)
            .flatMap { ImageFeatures(rgba: $0, width: side, height: side) }
    }

    static func detail(of image: UIImage) -> ImageDetail? {
        draw(image, side: ImageDetail.side, space: CGColorSpaceCreateDeviceGray(), bytesPerPixel: 1,
             info: CGImageAlphaInfo.none.rawValue)
            .flatMap(ImageDetail.init(gray:))
    }

    /// Zeichnet das Bild (richtig gedreht) verzerrt in ein Quadrat und gibt die Punkte zurück.
    private static func draw(_ image: UIImage, side: Int, space: CGColorSpace, bytesPerPixel: Int, info: UInt32) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: side * side * bytesPerPixel)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * bytesPerPixel, space: space, bitmapInfo: info) else { return false }
            context.interpolationQuality = .high
            UIGraphicsPushContext(context)
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            UIGraphicsPopContext()
            return true
        }
        return drawn ? pixels : nil
    }

    static func existing(_ ids: Set<String>) -> Set<String> {
        var result = Set<String>()
        PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil).enumerateObjects { asset, _, _ in
            result.insert(asset.localIdentifier)
        }
        return result
    }
}

// MARK: - Ablauf

enum CleanupCategory: String, CaseIterable, Identifiable {
    case duplicates, similar, screenshots, videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .duplicates: return String(localized: "Doppelte")
        case .similar: return String(localized: "Ähnliche Fotos")
        case .screenshots: return String(localized: "Bildschirmfotos")
        case .videos: return String(localized: "Grosse Videos")
        }
    }

    var detail: String {
        switch self {
        case .duplicates: return String(localized: "Dasselbe Bild oder Video mehrmals gespeichert")
        case .similar: return String(localized: "Mehrere Aufnahmen kurz nacheinander")
        case .screenshots: return String(localized: "Neueste zuerst")
        case .videos: return String(localized: "Grösste zuerst")
        }
    }

    var symbol: String {
        switch self {
        case .duplicates: return "square.on.square"
        case .similar: return "rectangle.stack"
        case .screenshots: return "camera.viewfinder"
        case .videos: return "video"
        }
    }

    var tint: Color {
        switch self {
        case .duplicates: return .orange
        case .similar: return .indigo
        case .screenshots: return .teal
        case .videos: return .pink
        }
    }
}

@MainActor
@Observable
final class CleanupModel {
    enum Phase: Equatable {
        case idle
        case scanning(CleanupScanner.Progress)
        case ready
    }

    private(set) var phase: Phase = .idle
    private(set) var result = CleanupResult()
    /// Beim Sichern gemerkte Dateigrössen der grossen Videos.
    private(set) var sizes: [String: Int64] = [:]
    /// Prüfen und Löschen wie bei „Speicher freigeben“.
    let space = SpaceSaverModel()
    private var scanTask: Task<Void, Never>?

    var isScanning: Bool { if case .scanning = phase { return true } else { return false } }

    func startScan() {
        guard !isScanning, !space.isBusy else { return }
        if SyncCoordinator.Demo.isActive {
            result = Self.demoResult
            space.pickedIDs = result.duplicates.flatMap(\.suggestedDeletions)
            phase = .ready
            return
        }
        guard PhotoLibrary.isAuthorized else { return }
        space.onFinished = { [weak self] in self?.removeDeleted() }
        space.pickedIDs = []
        space.step = .choosing
        phase = .scanning(.comparing(done: 0, total: 0))
        scanTask = Task {
            // Sonst sperrt das iPhone bei einer langen ersten Suche und hält sie an.
            let screenWasKeptOn = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = screenWasKeptOn }
            let scan = Task.detached(priority: .userInitiated) {
                await CleanupScanner.scan { progress in
                    Task { @MainActor in
                        if self.isScanning { self.phase = .scanning(progress) }
                    }
                }
            }
            let found = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            scanTask = nil
            guard let found else {
                phase = .idle
                return
            }
            await loadSizes(found.videos)
            result = found
            space.pickedIDs = found.duplicates.flatMap(\.suggestedDeletions)
            phase = .ready
        }
    }

    func cancelScan() { scanTask?.cancel() }

    /// Echte Grösse, wo Picture Nest sie vom Sichern kennt.
    private func loadSizes(_ videos: [CleanupPhoto]) async {
        guard let store = try? SyncCoordinator.shared.queueStore(),
              let prints = try? await store.fingerprints(for: videos.map(\.id)) else { return }
        sizes = prints.mapValues(\.size)
    }

    func count(_ category: CleanupCategory) -> Int {
        switch category {
        case .duplicates: return result.duplicates.count
        case .similar: return result.similar.count
        case .screenshots: return result.screenshots.count
        case .videos: return result.videos.count
        }
    }

    func toggle(_ id: String) {
        guard !space.isBusy else { return }
        if let index = space.pickedIDs.firstIndex(of: id) {
            space.pickedIDs.remove(at: index)
        } else {
            space.pickedIDs.append(id)
        }
        space.step = .choosing
    }

    /// Ersetzt die Auswahl innerhalb von `ids` durch `selected`; der Rest bleibt, wie er ist.
    func select(_ selected: [String], among ids: [String]) {
        guard !space.isBusy else { return }
        let affected = Set(ids)
        space.pickedIDs = space.pickedIDs.filter { !affected.contains($0) } + selected
        space.step = .choosing
    }

    /// Nach dem Löschen: verschwundene Fotos aus den Listen nehmen.
    private func removeDeleted() {
        result = result.keeping(CleanupScanner.existing(result.allIDs))
    }

    private static var demoResult: CleanupResult {
        func photo(_ n: Int, hours: Double, video: Bool = false, screenshot: Bool = false) -> CleanupPhoto {
            CleanupPhoto(id: "demo-\(n)", date: Date(timeIntervalSince1970: 1_781_000_000 - hours * 3600),
                         width: 3840, height: 2160, duration: video ? 95 : 0, isVideo: video, isScreenshot: screenshot)
        }
        let duplicates = (0..<6).map { n in
            CleanupGroup([photo(n, hours: Double(n) * 700), photo(n + 80, hours: Double(n) * 700 - 40)], preferNewest: false)
        }
        let similar = (0..<9).map { n in
            CleanupGroup((0..<4).map { photo(n + 100 + $0 * 80, hours: Double(n) * 300) }, preferNewest: true)
        }
        return CleanupResult(duplicates: duplicates, similar: similar,
                             screenshots: (0..<146).map { photo($0 + 1000, hours: Double($0) * 20, screenshot: true) },
                             videos: (0..<23).map { photo($0 + 2000, hours: Double($0) * 90, video: true) })
    }
}

// MARK: - Übersicht

struct CleanupView: View {
    @State private var model = CleanupModel()

    var body: some View {
        List {
            Section {
                Text("Picture Nest sucht auf deinem iPhone nach Fotos und Videos, die Platz wegnehmen. Gelöscht wird nur, was du auswählst und was auf dem NAS gesichert ist.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            switch model.phase {
            case .idle:
                Section {
                    if PhotoLibrary.isAuthorized {
                        Button("Suche starten", systemImage: "sparkle.magnifyingglass") { model.startScan() }
                    } else {
                        Button("Zugriff erlauben", systemImage: "hand.raised.fill") {
                            Task { if await PhotoAccess.requestOrOpenSettings() { model.startScan() } }
                        }
                    }
                }
            case .scanning(let progress):
                Section {
                    scanProgress(progress)
                    Button("Abbrechen", role: .cancel) { model.cancelScan() }
                } footer: {
                    Text("Beim ersten Mal kann das bei vielen Fotos einige Minuten dauern. Danach werden nur noch neue Fotos angeschaut.")
                }
            case .ready:
                Section {
                    ForEach(CleanupCategory.allCases) { category in
                        NavigationLink {
                            CleanupCategoryView(model: model, category: category)
                        } label: {
                            row(category)
                        }
                        .disabled(model.count(category) == 0)
                    }
                } footer: {
                    Text("Bei doppelten Fotos ist die überzählige Kopie schon ausgewählt. Favoriten wählt Picture Nest nie von selbst aus. Achtung: Fotos in einer geteilten iCloud-Mediathek verschwinden auch für die anderen Teilnehmer.")
                }
            }
        }
        .navigationTitle("Aufräumen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.phase == .ready {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Neu suchen", systemImage: "arrow.clockwise") { model.startScan() }
                        .disabled(model.space.isBusy)
                }
            }
        }
        .modifier(CleanupBar(model: model, visible: model.phase == .ready))
        .task { if model.phase == .idle { model.startScan() } }
        // Beim Verlassen aufhören. Was schon verglichen ist, bleibt für die nächste Suche gemerkt.
        .onDisappear { model.cancelScan() }
    }

    @ViewBuilder
    private func scanProgress(_ progress: CleanupScanner.Progress) -> some View {
        switch progress {
        case .comparing(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text(total == 0 ? String(localized: "Fotos werden gesucht …")
                     : String(localized: "Fotos werden verglichen: \(done) von \(total) …"))
            }
        case .confirming(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text("Mögliche Kopien werden genau geprüft: \(done) von \(total) …")
            }
        }
    }

    private func row(_ category: CleanupCategory) -> some View {
        HStack(spacing: 14) {
            Image(systemName: category.symbol)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(category.tint.gradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title).font(.headline)
                Text(category.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(model.count(category).formatted())
                .font(.headline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Vorführmodus `-demoScreen cleanup-duplicates`: die Seite mit den doppelten Fotos.
struct CleanupDuplicatesDemo: View {
    @State private var model = CleanupModel()

    var body: some View {
        CleanupCategoryView(model: model, category: .duplicates)
            .task { model.startScan() }
    }
}

/// Leiste am unteren Rand: Zahl der ausgewählten, prüfen, löschen.
private struct CleanupBar: ViewModifier {
    let model: CleanupModel
    var visible = true

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            if visible {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.space.pickedIDs.isEmpty {
                        Text("\(model.space.pickedIDs.count) ausgewählt")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                    }
                    SpaceStepView(model: model.space, hint: String(localized: "Fotos oder Videos auswählen, dann prüfen und löschen."),
                                  offersShrink: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.bar)
            }
        }
    }
}

// MARK: - Eine Kategorie

private struct CleanupCategoryView: View {
    let model: CleanupModel
    let category: CleanupCategory
    @State private var preview: CleanupPreview?

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 2)]

    var body: some View {
        let picked = Set(model.space.pickedIDs)
        ScrollView {
            switch category {
            case .duplicates: groupList(model.result.duplicates, picked)
            case .similar: groupList(model.result.similar, picked)
            case .screenshots: grid(model.result.screenshots, picked)
            case .videos: grid(model.result.videos, picked)
            }
        }
        .background(Theme.background)
        .overlay {
            if model.count(category) == 0 {
                ContentUnavailableView("Alles aufgeräumt", systemImage: "sparkles")
            }
        }
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.count(category) > 0 {
                ToolbarItem(placement: .topBarTrailing) { selectionMenu(picked) }
            }
        }
        .modifier(CleanupBar(model: model))
        .sheet(item: $preview) { item in
            AssetPreview(asset: item.asset, picked: Binding(
                get: { model.space.pickedIDs.contains(item.id) },
                set: { on in if on != model.space.pickedIDs.contains(item.id) { model.toggle(item.id) } }))
        }
    }

    private var groups: [CleanupGroup] {
        category == .duplicates ? model.result.duplicates : category == .similar ? model.result.similar : []
    }

    private var ids: [String] {
        switch category {
        case .duplicates, .similar: return groups.flatMap { $0.photos.map(\.id) }
        case .screenshots: return model.result.screenshots.map(\.id)
        case .videos: return model.result.videos.map(\.id)
        }
    }

    private func selectionMenu(_ picked: Set<String>) -> some View {
        Menu("Auswählen") {
            if category == .duplicates || category == .similar {
                Button("Vorschlag für alle übernehmen", systemImage: "wand.and.stars") {
                    model.select(groups.flatMap(\.suggestedDeletions), among: ids)
                }
            } else {
                Button("Alle ausser Favoriten auswählen", systemImage: "checkmark.circle") {
                    let list = category == .screenshots ? model.result.screenshots : model.result.videos
                    model.select(list.filter { !$0.isFavorite }.map(\.id), among: ids)
                }
            }
            Button("Auswahl aufheben", systemImage: "circle") { model.select([], among: ids) }
        }
        .disabled(model.space.isBusy)
    }

    private func groupList(_ groups: [CleanupGroup], _ picked: Set<String>) -> some View {
        LazyVStack(spacing: 14) {
            ForEach(groups) { group in
                groupCard(group, picked)
            }
        }
        .padding()
    }

    private func groupCard(_ group: CleanupGroup, _ picked: Set<String>) -> some View {
        let ids = group.photos.map(\.id)
        let count = ids.filter(picked.contains).count
        return Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(group.photos[0].date?.formatted(date: .abbreviated, time: .shortened) ?? "")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(count == 0 ? String(localized: "Vorschlag übernehmen") : String(localized: "Auswahl aufheben")) {
                        model.select(count == 0 ? group.suggestedDeletions : [], among: ids)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .disabled(model.space.isBusy || (count == 0 && group.suggestedDeletions.isEmpty))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(group.photos) { photo in
                            VStack(spacing: 4) {
                                tile(photo, picked)
                                    .frame(width: 132, height: 132)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                Text(photo.id == group.keeper ? String(localized: "Vorschlag: behalten")
                                     : "\(photo.width) × \(photo.height)")
                                    .font(.caption2)
                                    .foregroundStyle(photo.id == group.keeper ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.secondary))
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if count == ids.count {
                    Label("Alle ausgewählt: Auf dem iPhone bleibt keines davon.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func grid(_ photos: [CleanupPhoto], _ picked: Set<String>) -> some View {
        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(photos) { tile($0, picked) }
        }
    }

    /// Antippen wählt aus, die Lupe zeigt das Foto gross.
    private func tile(_ photo: CleanupPhoto, _ picked: Set<String>) -> some View {
        Button {
            model.toggle(photo.id)
        } label: {
            CleanupThumbnail(photo: photo, picked: picked.contains(photo.id))
                .overlay(alignment: .topLeading) {
                    if let size = model.sizes[photo.id] {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(5)
                    }
                }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomLeading) {
            Button {
                preview = CleanupPreview(id: photo.id)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(.black.opacity(0.45), in: Circle())
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Gross ansehen")
        }
    }
}

private struct CleanupPreview: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }

    init?(id: String) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        self.asset = asset
    }
}

/// Vorschaubild zu einer Foto-ID; im Vorführmodus ein gezeichneter Platzhalter.
private struct CleanupThumbnail: View {
    let photo: CleanupPhoto
    let picked: Bool
    @State private var asset: PHAsset?

    var body: some View {
        if SyncCoordinator.Demo.isActive {
            DemoPhoto(seed: Int(photo.id.dropFirst(5)) ?? 0)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    if picked {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Theme.accent)
                            .padding(4)
                    }
                }
        } else if let asset {
            AssetThumbnail(asset: asset, picked: picked)
        } else {
            Color(.secondarySystemBackground)
                .aspectRatio(1, contentMode: .fit)
                .task(id: photo.id) {
                    asset = PHAsset.fetchAssets(withLocalIdentifiers: [photo.id], options: nil).firstObject
                }
        }
    }
}
