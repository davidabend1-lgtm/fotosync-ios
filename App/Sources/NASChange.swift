import FotoSyncCore
import SwiftUI

/// Merkt sich, zu welchem NAS die Liste der gesicherten Fotos gehört.
///
/// Trägt man ein anderes NAS ein, gelten sonst alle Fotos weiter als gesichert, und das neue
/// NAS bliebe leer. Weil dieselbe FRITZ!Box aber auch unter einer anderen Adresse erreichbar
/// ist (fritz.nas oder 192.168.178.1), entscheidet das der Mensch, nicht die App.
enum BackupTarget {
    private static func key(_ second: Bool) -> String { second ? "backupTargetSecond" : "backupTarget" }

    static func signature(_ settings: SyncSettings, second: Bool = false) -> String {
        second ? settings.secondHost.lowercased() + "|" + settings.secondShare.lowercased()
            : settings.host.lowercased() + "|" + settings.share.lowercased()
    }

    /// Adresse oder Freigabe wurden geändert und noch niemand hat gesagt, ob es ein anderes NAS ist.
    static func isUnresolved(_ settings: SyncSettings, second: Bool = false, defaults: UserDefaults = .standard) -> Bool {
        guard let stored = defaults.string(forKey: key(second)) else { return false }
        return stored != signature(settings, second: second)
    }

    static func adopt(_ settings: SyncSettings, second: Bool = false, defaults: UserDefaults = .standard) {
        defaults.set(signature(settings, second: second), forKey: key(second))
    }

    static func adoptIfUnknown(_ settings: SyncSettings, defaults: UserDefaults = .standard) {
        if defaults.string(forKey: key(false)) == nil { adopt(settings, defaults: defaults) }
    }

    /// Zeigen beide Ziele auf denselben Ordner? Dann gäbe es keine zweite Kopie.
    static func sameTarget(_ settings: SyncSettings) -> Bool {
        !settings.secondHost.isEmpty
            && signature(settings) == signature(settings, second: true)
            && RemotePathBuilder.sanitizePath(settings.rootFolder).lowercased()
                == RemotePathBuilder.sanitizePath(settings.secondRootFolder).lowercased()
    }
}

/// Fragt nach einer geänderten NAS-Adresse, ob alles neu gesichert werden soll.
struct NASChangePrompt: ViewModifier {
    /// Ändert sich, wenn die Einstellungen geschlossen wurden.
    let revision: Int
    @State private var isAsking = false

    func body(content: Content) -> some View {
        content
            .task(id: revision) { await check() }
            .alert("Ist das ein anderes NAS?", isPresented: $isAsking) {
                Button("Anderes NAS, alles neu sichern") { Task { await startOver() } }
                Button("Dasselbe NAS, neue Adresse") { BackupTarget.adopt(SyncSettings.load()) }
            } message: {
                Text("Du hast die Adresse oder Freigabe geändert. Bei einem anderen NAS sichert Picture Nest alle Fotos noch einmal dorthin. Ist es dasselbe NAS unter neuer Adresse, geht es einfach weiter.")
            }
    }

    private func check() async {
        guard !SyncCoordinator.Demo.isActive else { return }
        let settings = SyncSettings.load()
        guard settings.isComplete else { return }
        guard let store = try? SyncCoordinator.shared.queueStore(), let stats = try? await store.stats() else { return }
        guard stats.done > 0 else {
            // Noch nichts gesichert: es gibt nichts zu fragen.
            BackupTarget.adopt(settings)
            return
        }
        BackupTarget.adoptIfUnknown(settings)
        isAsking = BackupTarget.isUnresolved(settings)
    }

    private func startOver() async {
        let sync = SyncCoordinator.shared
        do {
            try await sync.queueStore().requeueAllDone()
            BackupTarget.adopt(SyncSettings.load())
            await sync.refreshStats()
            sync.show(message: String(localized: "Beim nächsten Mal werden alle Fotos auf das neue NAS gesichert."))
        } catch {
            sync.show(message: ErrorText.describe(error))
        }
    }
}
