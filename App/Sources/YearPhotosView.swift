import AVKit
import Photos
import SwiftUI
import UIKit

/// Die Fotos und Videos eines Jahres als Raster (in "Speicher freigeben"). Antippen zeigt
/// ein Foto gross; dort lässt es sich einzeln auswählen. Mit „Auswählen“ wählt Antippen
/// direkt aus; die Auswahl lässt sich dann gleich hier prüfen oder ohne Prüfung löschen.
struct YearPhotosView: View {
    let year: Int
    let media: SpaceMedia
    let keepFavorites: Bool
    @Binding var pickedIDs: [String]
    let model: SpaceSaverModel

    @Environment(\.dismiss) private var dismiss
    @State private var assets: [PHAsset] = []
    @State private var loaded = false
    @State private var preview: PreviewItem?
    @State private var selecting = false
    @State private var confirmQuickDelete = false

    private func toggle(_ id: String) {
        if let index = pickedIDs.firstIndex(of: id) {
            pickedIDs.remove(at: index)
        } else {
            pickedIDs.append(id)
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 2)]

    var body: some View {
        let picked = Set(pickedIDs)
        ScrollView {
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(assets, id: \.localIdentifier) { asset in
                    Button {
                        if selecting {
                            toggle(asset.localIdentifier)
                        } else {
                            preview = PreviewItem(asset: asset)
                        }
                    } label: {
                        AssetThumbnail(asset: asset, picked: picked.contains(asset.localIdentifier))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .overlay {
            if !loaded {
                ProgressView()
            } else if assets.isEmpty {
                Text("Keine Fotos gefunden.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(String(year))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if loaded && !assets.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Fertig" : "Auswählen") { selecting.toggle() }
                        .disabled(model.isBusy)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !pickedIDs.isEmpty {
                selectionBar
            }
        }
        .alert("Ohne Prüfung löschen?", isPresented: $confirmQuickDelete) {
            Button("Löschen", role: .destructive) {
                model.startQuickDelete(onlyPicked: true)
                dismiss()
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Gelöscht wird, was SwissPhotoSafe laut eigener Liste vollständig hochgeladen hat. Ob die Dateien noch auf dem NAS liegen und unversehrt sind, wird nicht nachgeschaut. Nicht gesicherte Fotos bleiben auf dem iPhone.")
        }
        .task {
            guard !loaded else { return }
            let year = self.year, media = self.media, keepFavorites = self.keepFavorites
            assets = await Task.detached(priority: .userInitiated) {
                Self.load(year: year, media: media, keepFavorites: keepFavorites)
            }.value
            loaded = true
        }
        .sheet(item: $preview) { item in
            AssetPreview(asset: item.asset, picked: Binding(
                get: { pickedIDs.contains(item.asset.localIdentifier) },
                set: { on in
                    if on {
                        if !pickedIDs.contains(item.asset.localIdentifier) { pickedIDs.append(item.asset.localIdentifier) }
                    } else {
                        pickedIDs.removeAll { $0 == item.asset.localIdentifier }
                    }
                }))
        }
    }

    /// Unten: Zahl der ausgewählten Fotos, prüfen oder direkt löschen. Fortschritt und
    /// Ergebnis erscheinen auf der Seite „Speicher freigeben“.
    private var selectionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(pickedIDs.count) ausgewählt").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Auswahl aufheben") { pickedIDs.removeAll() }
                    .font(.subheadline)
                    .disabled(model.isBusy)
            }
            HStack(spacing: 10) {
                Button {
                    model.startCheck(onlyPicked: true)
                    dismiss()
                } label: {
                    Label("Auswahl prüfen", systemImage: "checkmark.shield")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button(role: .destructive) {
                    confirmQuickDelete = true
                } label: {
                    Label("Ohne Prüfung löschen", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .disabled(model.isBusy)
            .controlSize(.large)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    /// Gleiche Auswahl wie in der Jahresliste (Art, Favoriten, eigene Kopien).
    nonisolated private static func load(year: Int, media: SpaceMedia, keepFavorites: Bool) -> [PHAsset] {
        let copies = ShrunkCopies.load()
        let fetch = SpaceSaverModel.fetchAssets(inYear: year)
        var result: [PHAsset] = []
        result.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in
            guard media.matches(asset), !copies.contains(asset.localIdentifier),
                  !(keepFavorites && asset.isFavorite) else { return }
            result.append(asset)
        }
        return result
    }
}

private struct PreviewItem: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

/// Lädt Vorschaubilder; bereits geladene bleiben im Zwischenspeicher von PhotoKit.
enum PhotoThumbnails {
    static let manager = PHCachingImageManager()

    /// Ein Bild mit etwa dieser Kantenlänge in Pixeln. Lädt bei Bedarf aus iCloud.
    static func image(for asset: PHAsset, pixels: CGFloat) async -> UIImage? {
        let size = CGSize(width: pixels, height: pixels)
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let state = RequestState()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let id = manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill,
                                              options: options) { image, info in
                    if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                    state.resume(continuation, with: image)
                }
                state.requestID = id
            }
        } onCancel: {
            if let id = state.requestID { manager.cancelImageRequest(id) }
        }
    }

    /// Stellt sicher, dass die Fortsetzung genau einmal aufgerufen wird (PhotoKit ruft bei
    /// Abbruch und manchmal mehrfach zurück).
    private final class RequestState: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private var id: PHImageRequestID?
        var requestID: PHImageRequestID? {
            get { lock.withLock { id } }
            set { lock.withLock { id = newValue } }
        }

        func resume(_ continuation: CheckedContinuation<UIImage?, Never>, with image: UIImage?) {
            let first = lock.withLock { () -> Bool in
                defer { done = true }
                return !done
            }
            if first { continuation.resume(returning: image) }
        }
    }
}

/// Ein Feld im Raster: quadratisch, Video mit Dauer, Auswahl mit Haken.
struct AssetThumbnail: View {
    let asset: PHAsset
    let picked: Bool
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video {
                    Text(Duration.seconds(asset.duration.rounded()).formatted(.time(pattern: .minuteSecond)))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if picked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Theme.accent)
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
            .task(id: asset.localIdentifier) {
                image = await PhotoThumbnails.image(for: asset, pixels: 300)
            }
            .accessibilityLabel(Text(asset.creationDate?.formatted(date: .long, time: .shortened) ?? ""))
            .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }
}

/// Ein Foto gross oder ein Video zum Abspielen, mit Auswahl.
struct AssetPreview: View {
    let asset: PHAsset
    @Binding var picked: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let player {
                    VideoPlayer(player: player)
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle(asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        picked.toggle()
                    } label: {
                        Label(picked ? String(localized: "Auswahl aufheben") : String(localized: "Einzeln auswählen"),
                              systemImage: picked ? "checkmark.circle.fill" : "circle")
                    }
                }
            }
        }
        .task {
            if asset.mediaType == .video {
                player = await Self.playerItem(for: asset).map(AVPlayer.init(playerItem:))
            }
            if player == nil {
                // Gross genug für den Bildschirm, ohne 48-MP-Fotos ganz zu laden.
                image = await PhotoThumbnails.image(for: asset, pixels: 2800)
            }
        }
        .onDisappear { player?.pause() }
    }

    private static func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }
}
