import SwiftUI

/// Ordnerwahl auf dem NAS: Ordner antippen zum Öffnen, „Hier sichern“ zum Auswählen.
/// Neue Ordner lassen sich direkt anlegen.
struct NASFolderPicker: View {
    let storage: SMBRemoteStorage
    let shareName: String
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stack: [String] = []

    var body: some View {
        NavigationStack(path: $stack) {
            FolderList(storage: storage, folder: "", shareName: shareName, pick: pick)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Abbrechen") { dismiss() }
                    }
                }
                .navigationDestination(for: String.self) { folder in
                    FolderList(storage: storage, folder: folder, shareName: shareName, pick: pick)
                }
        }
        .onDisappear {
            Task { await storage.disconnect() }
        }
    }

    private func pick(_ folder: String) {
        onPick(folder)
        dismiss()
    }
}

private struct FolderList: View {
    let storage: SMBRemoteStorage
    let folder: String
    let shareName: String
    let pick: (String) -> Void

    enum LoadState { case loading, loaded([String]), failed(String) }
    @State private var state = LoadState.loading
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    var body: some View {
        List {
            Section {
                switch state {
                case .loading:
                    HStack { ProgressView(); Text("Ordner werden geladen …").foregroundStyle(.secondary) }
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Button("Erneut versuchen") { Task { await load() } }
                case .loaded(let names) where names.isEmpty:
                    Text("Keine Unterordner.").foregroundStyle(.secondary)
                case .loaded(let names):
                    ForEach(names, id: \.self) { name in
                        NavigationLink(value: join(folder, name)) {
                            Label(name, systemImage: "folder.fill")
                        }
                    }
                }
            } header: {
                Text(shareName + (folder.isEmpty ? "" : "/" + folder))
                    .textCase(nil)
            } footer: {
                Text("Ordner antippen zum Öffnen. „Hier sichern“ wählt den angezeigten Ordner. Darin legt SwissPhotoSafe pro Person einen Unterordner an.")
            }
        }
        .navigationTitle(folder.isEmpty ? shareName : String(folder.split(separator: "/").last ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .accessibilityLabel("Neuer Ordner")
            }
            ToolbarItem(placement: .bottomBar) {
                Button {
                    pick(folder)
                } label: {
                    Label("Hier sichern", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .alert("Neuer Ordner", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Anlegen") { Task { await createFolder() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Wird in \(folder.isEmpty ? shareName : folder) angelegt.")
        }
        .task { await load() }
    }

    private func load() async {
        state = .loading
        do {
            state = .loaded(try await storage.subfolders(of: folder))
        } catch {
            state = .failed(String(localized: "Ordner konnten nicht geladen werden: \(error.localizedDescription)"))
        }
    }

    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        guard !name.isEmpty else { return }
        do {
            try await storage.createDirectory(at: join(folder, name))
            await load()
        } catch {
            state = .failed(String(localized: "Ordner konnte nicht angelegt werden: \(error.localizedDescription)"))
        }
    }

    private func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }
}
