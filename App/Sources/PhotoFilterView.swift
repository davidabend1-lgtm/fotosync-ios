import FotoSyncCore
import Photos
import SwiftUI

/// Auswahl, welche Fotos gesichert werden: Alben, nur Fotos oder Videos, ohne Bildschirmfotos.
struct PhotoFilterView: View {
    @Binding var filter: PhotoFilter
    @State private var albums: [(id: String, title: String)] = []
    @State private var loaded = false
    @State private var showExcluded = false

    /// Kurzfassung für die Einstellungen, z. B. „Alle“ oder „2 Alben, nur Fotos“.
    static func summary(_ filter: PhotoFilter) -> String {
        if filter.isEverything { return String(localized: "Alle") }
        var parts: [String] = []
        switch filter.albumIDs.count {
        case 0: break
        case 1: parts.append(String(localized: "1 Album"))
        default: parts.append(String(localized: "\(filter.albumIDs.count) Alben"))
        }
        if filter.media != .all { parts.append(filter.media.title) }
        if filter.skipScreenshots || filter.skipHidden || !filter.excludedAlbumIDs.isEmpty { parts.append(String(localized: "mit Ausnahmen")) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        List {
            Section {
                Picker("Was", selection: $filter.media) {
                    ForEach(PhotoFilter.Media.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Bildschirmfotos auslassen", isOn: $filter.skipScreenshots)
                Toggle("Ausgeblendete Fotos auslassen", isOn: $filter.skipHidden)
            } footer: {
                Text("Von Hand mit „Fotos auswählen“ gewählte Fotos werden immer gesichert.")
            }

            Section {
                Button {
                    filter.albumIDs = []
                } label: {
                    row(String(localized: "Ganze Mediathek"), selected: filter.albumIDs.isEmpty)
                }
                ForEach(albums, id: \.id) { album in
                    Button {
                        toggle(album.id, in: \.albumIDs)
                    } label: {
                        row(album.title.isEmpty ? String(localized: "Ohne Namen") : album.title,
                            selected: filter.albumIDs.contains(album.id))
                    }
                }
                if loaded && albums.isEmpty {
                    Text("Keine Alben gefunden.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Alben")
            } footer: {
                Text("Mit gewählten Alben werden nur deren Fotos gesichert. Schon gesicherte Fotos bleiben auf dem NAS. Noch nicht gesicherte, die nicht mehr dazugehören, werden beim nächsten Lauf aus der Warteschlange genommen.")
            }

            if !albums.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showExcluded) {
                        ForEach(albums, id: \.id) { album in
                            Button {
                                toggle(album.id, in: \.excludedAlbumIDs)
                            } label: {
                                row(album.title.isEmpty ? String(localized: "Ohne Namen") : album.title,
                                    selected: filter.excludedAlbumIDs.contains(album.id))
                            }
                        }
                    } label: {
                        LabeledContent("Alben auslassen") {
                            Text(filter.excludedAlbumIDs.count.formatted())
                        }
                    }
                } footer: {
                    Text("Fotos in diesen Alben werden nicht gesichert, z. B. ein Album mit WhatsApp-Bildern. Ein Foto, das auch in einem gewählten Album liegt, wird trotzdem ausgelassen.")
                }
            }
        }
        .navigationTitle("Alben und Filter")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !loaded else { return }
            let found = await Task.detached { PhotoLibrary.selectableAlbums() }.value
            albums = found
            showExcluded = !filter.excludedAlbumIDs.isEmpty
            loaded = true
        }
    }

    private func row(_ title: String, selected: Bool) -> some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toggle(_ id: String, in list: WritableKeyPath<PhotoFilter, [String]>) {
        if let index = filter[keyPath: list].firstIndex(of: id) {
            filter[keyPath: list].remove(at: index)
        } else {
            filter[keyPath: list].append(id)
        }
    }
}
