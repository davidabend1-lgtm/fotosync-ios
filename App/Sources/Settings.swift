import FotoSyncCore
import Foundation
import Security

/// Einstellungen der App. Das Passwort liegt im Schlüsselbund, alles andere in UserDefaults.
struct SyncSettings: Equatable, Sendable {
    var host = "fritz.nas"
    var share = "FRITZ.NAS"
    var username = ""
    /// Name des Familienmitglieds, wird zum Unterordner auf dem NAS.
    var ownerName = ""
    var rootFolder = "Fotos"
    /// Nachtlauf frühestens ab dieser Stunde (0–23).
    var earliestHour = 1
    /// Nachtlauf nur, wenn das iPhone am Strom hängt.
    var onlyWhileCharging = true
    /// Erinnerung, wenn so viele Tage nichts gesichert wurde (0 = aus).
    var reminderDays = 3

    var isComplete: Bool {
        !host.isEmpty && !share.isEmpty && !username.isEmpty && !ownerName.isEmpty
    }

    private enum Key {
        static let host = "host", share = "share", username = "username", owner = "ownerName"
        static let root = "rootFolder", hour = "earliestHour", charging = "onlyWhileCharging"
        static let reminder = "reminderDays"
    }

    static func load(from defaults: UserDefaults = .standard) -> SyncSettings {
        var s = SyncSettings()
        #if DEBUG
        if let screen = defaults.string(forKey: "demoScreen") {
            // Vorführmodus für Bildschirmfotos, nur in Debug-Builds
            if screen != "onboarding" {
                s.username = "david"
                s.ownerName = "David"
            }
            return s
        }
        #endif
        s.host = defaults.string(forKey: Key.host) ?? s.host
        s.share = defaults.string(forKey: Key.share) ?? s.share
        s.username = defaults.string(forKey: Key.username) ?? s.username
        s.ownerName = defaults.string(forKey: Key.owner) ?? s.ownerName
        s.rootFolder = defaults.string(forKey: Key.root) ?? s.rootFolder
        if defaults.object(forKey: Key.hour) != nil { s.earliestHour = defaults.integer(forKey: Key.hour) }
        if defaults.object(forKey: Key.charging) != nil { s.onlyWhileCharging = defaults.bool(forKey: Key.charging) }
        if defaults.object(forKey: Key.reminder) != nil { s.reminderDays = defaults.integer(forKey: Key.reminder) }
        return s
    }

    /// Entfernt Leerzeichen und typische Tippvarianten wie "smb://fritz.nas/".
    func normalized() -> SyncSettings {
        var s = self
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var host = trim(s.host)
        for prefix in ["smb://", "SMB://", "\\\\"] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
        }
        s.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        s.share = trim(s.share).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        s.username = trim(s.username)
        s.ownerName = trim(s.ownerName)
        s.rootFolder = trim(s.rootFolder).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        return s
    }

    func save(to defaults: UserDefaults = .standard) {
        let s = normalized()
        s.write(to: defaults)
    }

    private func write(to defaults: UserDefaults) {
        defaults.set(host, forKey: Key.host)
        defaults.set(share, forKey: Key.share)
        defaults.set(username, forKey: Key.username)
        defaults.set(ownerName, forKey: Key.owner)
        defaults.set(rootFolder, forKey: Key.root)
        defaults.set(earliestHour, forKey: Key.hour)
        defaults.set(onlyWhileCharging, forKey: Key.charging)
        defaults.set(reminderDays, forKey: Key.reminder)
    }

    /// Nächster Zeitpunkt mit der eingestellten Stunde, frühestens in 15 Minuten.
    func nextEarliestStart(after now: Date = Date(), calendar: Calendar = .current) -> Date {
        let minimum = now.addingTimeInterval(15 * 60)
        let next = calendar.nextDate(after: now,
                                     matching: DateComponents(hour: earliestHour, minute: 0),
                                     matchingPolicy: .nextTime) ?? minimum
        return max(next, minimum)
    }
}

/// Merkt sich, ob das NAS nur noch verschlüsselt angesprochen wird (siehe `EncryptionPolicy`).
enum EncryptionSetting {
    private static let key = "smbRequiresEncryption"

    static func load(from defaults: UserDefaults = .standard) -> EncryptionPolicy {
        EncryptionPolicy(requiresEncryption: defaults.bool(forKey: key))
    }

    static func save(_ policy: EncryptionPolicy, to defaults: UserDefaults = .standard) {
        defaults.set(policy.requiresEncryption, forKey: key)
    }
}

/// Minimaler Zugriff auf den Schlüsselbund für das NAS-Passwort.
/// Das Passwort wird nie geloggt und nie in UserDefaults abgelegt.
enum Keychain {
    private static let service = "FotoSync.NAS"
    private static let account = "password"

    static func loadPassword() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Speichert das Passwort. Gibt `false` zurück, wenn der Schlüsselbund es ablehnt.
    @discardableResult
    static func savePassword(_ password: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        // Auch bei gesperrtem Gerät lesbar (nach dem ersten Entsperren), damit der Nachtlauf
        // funktioniert. "ThisDeviceOnly": wandert nicht in Backups oder auf andere Geräte.
        let attributes: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        let add = base.merging(attributes) { _, new in new }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
