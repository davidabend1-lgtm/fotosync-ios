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
    /// Erinnerung, wenn so viele Tage nach der fälligen Sicherung nichts gesichert wurde (0 = aus).
    var reminderDays = 3

    /// Zeitplan der automatischen Sicherung, siehe `BackupSchedule`.
    enum ScheduleKind: String, CaseIterable, Sendable { case days, weekdays, months }
    var scheduleKind = ScheduleKind.days
    var intervalDays = 1
    var intervalMonths = 1
    /// Wochentage wie `Calendar`: 1 = Sonntag … 7 = Samstag.
    var weekdays: Set<Int> = [1, 2, 3, 4, 5, 6, 7]

    /// Was zusätzlich zu den Originalen gesichert wird.
    var includeLiveVideos = true
    var includeEdits = true
    var includeContacts = false
    /// Nur Fotos eines Zeitraums sichern (nach Aufnahmedatum).
    var photoRange = PhotoRange.all
    /// Nur bestimmte Alben, nur Fotos oder Videos, ohne Bildschirmfotos usw.
    var photoFilter = PhotoFilter.everything
    /// Bildschirm bleibt an, solange „Jetzt sichern“ im Vordergrund läuft.
    var keepScreenOnDuringBackup = true
    /// SMB3-Verschlüsselung. Aus = schneller, weil die FRITZ!Box nicht entschlüsseln muss;
    /// das WLAN zu Hause ist ohnehin mit WPA2/WPA3 verschlüsselt.
    var encryptTransfer = true
    /// Monatsordner auf dem NAS: "03", "Mär2027" oder "03_Mär2027".
    var monthFolderStyle = MonthFolderStyle.name
    /// Aufbau der Dateinamen auf dem NAS.
    var fileNameStyle = FileNameStyle.standard
    /// Auch unterwegs sichern, über ein VPN zur FRITZ!Box (z. B. WireGuard).
    var syncAway = false
    /// Unterwegs auch über Mobilfunk (sonst nur in fremden WLANs).
    var awayCellular = false
    /// Höchstens so viele MB pro Sicherung über Mobilfunk (0 = unbegrenzt).
    var awayCellularLimitMB = AwayRules.defaultLimitMB
    /// Nach dem Nachtlauf am Morgen eine Mitteilung zeigen (auch wenn er ausgefallen ist).
    var morningReport = false
    /// Zweites Sicherungsziel (z. B. zweite Festplatte oder NAS bei Verwandten, 3-2-1-Regel).
    var secondEnabled = false
    var secondHost = ""
    var secondShare = ""
    var secondUsername = ""
    var secondRootFolder = "Fotos"
    var secondEncrypt = true
    /// Gleichzeitige Uploads (Verbindungen zum NAS).
    static let parallelUploads = 3

    /// Uhrzeit der Morgen-Meldung.
    static let morningHour = 7

    /// Ist das zweite Ziel eingeschaltet und vollständig ausgefüllt?
    var secondIsComplete: Bool {
        secondEnabled && !secondHost.isEmpty && !secondShare.isEmpty && !secondUsername.isEmpty
            && NASAddress.hostProblem(secondHost) == nil && NASAddress.shareProblem(secondShare) == nil
    }

    /// Zielpfade auf dem zweiten Ziel: gleicher Name, gleiche Ordner- und Dateinamen.
    var secondPathBuilder: RemotePathBuilder {
        RemotePathBuilder(root: secondRootFolder, owner: ownerName, monthStyle: monthFolderStyle,
                          language: AppLanguage.code, nameStyle: fileNameStyle)
    }

    /// Verbindungsdaten zum zweiten Ziel.
    func secondStorageConfig(password: String, reevaluate: Bool = false) -> SMBRemoteStorage.Configuration {
        .init(host: secondHost, share: secondShare, username: secondUsername, password: password,
              encryption: EncryptionSetting.load(second: true), reevaluateEncryption: reevaluate,
              useEncryption: secondEncrypt)
    }

    var awayRules: AwayRules {
        AwayRules(enabled: syncAway, allowCellular: awayCellular, cellularLimitMB: awayCellularLimitMB)
    }

    var schedule: BackupSchedule {
        switch scheduleKind {
        case .days: return .everyDays(intervalDays)
        case .weekdays: return .weekdays(weekdays)
        case .months: return .everyMonths(intervalMonths)
        }
    }

    /// Kurzbeschreibung für die Startseite, z. B. „Alle 3 Tage“ oder „Mo, Do“.
    var scheduleDescription: String {
        switch scheduleKind {
        case .days: return intervalDays == 1 ? String(localized: "Jede Nacht") : String(localized: "Alle \(intervalDays) Tage")
        case .months: return intervalMonths == 1 ? String(localized: "Jeden Monat") : String(localized: "Alle \(intervalMonths) Monate")
        case .weekdays:
            if weekdays.count == 7 || weekdays.isEmpty { return String(localized: "Jede Nacht") }
            return Self.weekdayOrder.filter { weekdays.contains($0) }
                .map { Self.weekdaySymbol($0) }.joined(separator: ", ")
        }
    }

    /// Montag zuerst, wie in der Schweiz und in Deutschland üblich.
    static let weekdayOrder = [2, 3, 4, 5, 6, 7, 1]

    static func weekdaySymbol(_ weekday: Int) -> String {
        // Kurzname in der Sprache der App (Mo, Mon, lun., …), Sonntag = 1 wie bei Calendar.
        Calendar.current.shortWeekdaySymbols[(weekday - 1 + 7) % 7]
    }

    /// Uhrzeit einer vollen Stunde, z. B. "01:00" oder "1:00 AM".
    static func hourText(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Zusatzdateien der Fotos, die gesichert werden.
    var photoVariants: Set<PhotoVariant> {
        // Das RAW eines RAW+JPEG-Fotos gehört immer dazu, sonst fehlte ein Teil des Originals.
        var v: Set<PhotoVariant> = [.original, .raw]
        if includeLiveVideos { v.insert(.live) }
        if includeEdits { v.insert(.edit) }
        if includeLiveVideos && includeEdits { v.insert(.editlive) }
        return v
    }

    /// Zielpfade auf dem NAS, Monatsnamen in der Sprache der App.
    var pathBuilder: RemotePathBuilder {
        RemotePathBuilder(root: rootFolder, owner: ownerName, monthStyle: monthFolderStyle, language: AppLanguage.code,
                          nameStyle: fileNameStyle)
    }

    /// Verbindungsdaten zum NAS.
    func storageConfig(password: String, reevaluate: Bool = false) -> SMBRemoteStorage.Configuration {
        .init(host: host, share: share, username: username, password: password,
              encryption: EncryptionSetting.load(), reevaluateEncryption: reevaluate,
              useEncryption: encryptTransfer)
    }

    var isComplete: Bool {
        !host.isEmpty && !share.isEmpty && !username.isEmpty && !ownerName.isEmpty && addressProblem == nil
    }

    /// Hinweis, falls Adresse oder Freigabe ungültig sind (nach dem Bereinigen), sonst `nil`.
    var addressProblem: String? {
        let s = normalized()
        return NASAddress.hostProblem(s.host) ?? NASAddress.shareProblem(s.share)
    }

    private enum Key {
        static let host = "host", share = "share", username = "username", owner = "ownerName"
        static let root = "rootFolder", hour = "earliestHour", charging = "onlyWhileCharging"
        static let reminder = "reminderDays"
        static let scheduleKind = "scheduleKind", intervalDays = "intervalDays"
        static let intervalMonths = "intervalMonths", weekdays = "scheduleWeekdays"
        static let live = "includeLiveVideos", edits = "includeEdits", contacts = "includeContacts"
        static let keepScreenOn = "keepScreenOnDuringBackup"
        static let encrypt = "encryptTransfer"
        static let photoRange = "photoRange"
        static let photoFilter = "photoFilter"
        static let monthStyle = "monthFolderStyle"
        static let fileNames = "fileNameStyle"
        static let morning = "morningReport"
        static let secondEnabled = "secondEnabled", secondHost = "secondHost", secondShare = "secondShare"
        static let secondUser = "secondUsername", secondRoot = "secondRootFolder", secondEncrypt = "secondEncrypt"
        static let away = "syncAway", awayCellular = "awayCellular", awayLimit = "awayCellularLimitMB"
    }

    static func load(from defaults: UserDefaults = .standard) -> SyncSettings {
        var s = SyncSettings()
        #if DEBUG
        if let screen = defaults.string(forKey: "demoScreen") {
            // Vorführmodus für Bildschirmfotos, nur in Debug-Builds
            if !screen.hasPrefix("onboarding") {
                s.username = "anna"
                s.ownerName = "Anna"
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
        if let kind = defaults.string(forKey: Key.scheduleKind).flatMap(ScheduleKind.init(rawValue:)) {
            s.scheduleKind = kind
        }
        if defaults.object(forKey: Key.intervalDays) != nil {
            s.intervalDays = min(max(defaults.integer(forKey: Key.intervalDays), 1), 31)
        }
        if defaults.object(forKey: Key.intervalMonths) != nil {
            s.intervalMonths = min(max(defaults.integer(forKey: Key.intervalMonths), 1), 12)
        }
        if let days = defaults.array(forKey: Key.weekdays) as? [Int] {
            let valid = Set(days.filter { (1...7).contains($0) })
            if !valid.isEmpty { s.weekdays = valid }
        }
        if defaults.object(forKey: Key.live) != nil { s.includeLiveVideos = defaults.bool(forKey: Key.live) }
        if defaults.object(forKey: Key.edits) != nil { s.includeEdits = defaults.bool(forKey: Key.edits) }
        if defaults.object(forKey: Key.contacts) != nil { s.includeContacts = defaults.bool(forKey: Key.contacts) }
        if defaults.object(forKey: Key.keepScreenOn) != nil { s.keepScreenOnDuringBackup = defaults.bool(forKey: Key.keepScreenOn) }
        if defaults.object(forKey: Key.encrypt) != nil { s.encryptTransfer = defaults.bool(forKey: Key.encrypt) }
        if let range = defaults.string(forKey: Key.photoRange).flatMap(PhotoRange.init(rawValue:)) {
            s.photoRange = range
        }
        s.photoFilter = PhotoFilter.decode(defaults.data(forKey: Key.photoFilter))
        if let style = defaults.string(forKey: Key.monthStyle).flatMap(MonthFolderStyle.init(rawValue:)) {
            s.monthFolderStyle = style
        }
        if let names = defaults.string(forKey: Key.fileNames).flatMap(FileNameStyle.init(rawValue:)) {
            s.fileNameStyle = names
        }
        if defaults.object(forKey: Key.morning) != nil { s.morningReport = defaults.bool(forKey: Key.morning) }
        if defaults.object(forKey: Key.secondEnabled) != nil { s.secondEnabled = defaults.bool(forKey: Key.secondEnabled) }
        s.secondHost = defaults.string(forKey: Key.secondHost) ?? s.secondHost
        s.secondShare = defaults.string(forKey: Key.secondShare) ?? s.secondShare
        s.secondUsername = defaults.string(forKey: Key.secondUser) ?? s.secondUsername
        s.secondRootFolder = defaults.string(forKey: Key.secondRoot) ?? s.secondRootFolder
        if defaults.object(forKey: Key.secondEncrypt) != nil { s.secondEncrypt = defaults.bool(forKey: Key.secondEncrypt) }
        if defaults.object(forKey: Key.away) != nil { s.syncAway = defaults.bool(forKey: Key.away) }
        if defaults.object(forKey: Key.awayCellular) != nil { s.awayCellular = defaults.bool(forKey: Key.awayCellular) }
        if defaults.object(forKey: Key.awayLimit) != nil {
            let limit = defaults.integer(forKey: Key.awayLimit)
            if AwayRules.limitChoices.contains(limit) { s.awayCellularLimitMB = limit }
        }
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
        var second = trim(s.secondHost)
        for prefix in ["smb://", "SMB://", "\\\\"] where second.hasPrefix(prefix) {
            second.removeFirst(prefix.count)
        }
        s.secondHost = second.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        s.secondShare = trim(s.secondShare).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        s.secondUsername = trim(s.secondUsername)
        s.secondRootFolder = trim(s.secondRootFolder).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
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
        defaults.set(scheduleKind.rawValue, forKey: Key.scheduleKind)
        defaults.set(intervalDays, forKey: Key.intervalDays)
        defaults.set(intervalMonths, forKey: Key.intervalMonths)
        defaults.set(weekdays.sorted(), forKey: Key.weekdays)
        defaults.set(includeLiveVideos, forKey: Key.live)
        defaults.set(includeEdits, forKey: Key.edits)
        defaults.set(includeContacts, forKey: Key.contacts)
        defaults.set(keepScreenOnDuringBackup, forKey: Key.keepScreenOn)
        defaults.set(encryptTransfer, forKey: Key.encrypt)
        defaults.set(photoRange.rawValue, forKey: Key.photoRange)
        defaults.set(photoFilter.encoded(), forKey: Key.photoFilter)
        defaults.set(monthFolderStyle.rawValue, forKey: Key.monthStyle)
        defaults.set(fileNameStyle.rawValue, forKey: Key.fileNames)
        defaults.set(morningReport, forKey: Key.morning)
        defaults.set(secondEnabled, forKey: Key.secondEnabled)
        defaults.set(secondHost, forKey: Key.secondHost)
        defaults.set(secondShare, forKey: Key.secondShare)
        defaults.set(secondUsername, forKey: Key.secondUser)
        defaults.set(secondRootFolder, forKey: Key.secondRoot)
        defaults.set(secondEncrypt, forKey: Key.secondEncrypt)
        defaults.set(syncAway, forKey: Key.away)
        defaults.set(awayCellular, forKey: Key.awayCellular)
        defaults.set(awayCellularLimitMB, forKey: Key.awayLimit)
    }

    /// Zeitpunkt der letzten vollständigen Sicherung (setzt `SyncCoordinator`).
    static func lastSuccess(from defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: "lastSuccess") as? Date
    }

    /// Ist die automatische Sicherung jetzt fällig?
    func isDue(at now: Date = Date(), calendar: Calendar = .current) -> Bool {
        schedule.isDue(at: now, lastSuccess: Self.lastSuccess(), calendar: calendar)
    }

    /// Nächste fällige Nacht zur eingestellten Stunde, frühestens in 15 Minuten.
    func nextEarliestStart(after now: Date = Date(), calendar: Calendar = .current) -> Date {
        schedule.nextRun(after: now, lastSuccess: Self.lastSuccess(), hour: earliestHour, calendar: calendar)
    }

    /// Tage ohne Sicherung, nach denen die Erinnerung kommt (0 = aus).
    /// Bei seltenen Sicherungen zählt der Abstand des Zeitplans mit.
    var effectiveReminderDays: Int {
        reminderDays == 0 ? 0 : reminderDays + schedule.longestGapDays - 1
    }
}

/// Merkt sich, ob das NAS nur noch verschlüsselt angesprochen wird (siehe `EncryptionPolicy`).
enum EncryptionSetting {
    private static func key(_ second: Bool) -> String { second ? "smbRequiresEncryption2" : "smbRequiresEncryption" }

    static func load(second: Bool = false, from defaults: UserDefaults = .standard) -> EncryptionPolicy {
        EncryptionPolicy(requiresEncryption: defaults.bool(forKey: key(second)))
    }

    static func save(_ policy: EncryptionPolicy, second: Bool = false, to defaults: UserDefaults = .standard) {
        defaults.set(policy.requiresEncryption, forKey: key(second))
    }
}

/// Minimaler Zugriff auf den Schlüsselbund für das NAS-Passwort.
/// Das Passwort wird nie geloggt und nie in UserDefaults abgelegt.
enum Keychain {
    private static let service = "FotoSync.NAS"
    private static let primaryAccount = "password"
    private static func account(_ second: Bool) -> String { second ? "password-second" : primaryAccount }

    static func loadPassword(second: Bool = false) -> String? {
        let account = account(second)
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

    /// Löscht das gespeicherte Passwort, z. B. wenn ein Einrichtungs-Link auf ein anderes NAS zeigt.
    static func deletePassword(second: Bool = false) {
        let account = account(second)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Speichert das Passwort. Gibt `false` zurück, wenn der Schlüsselbund es ablehnt.
    @discardableResult
    static func savePassword(_ password: String, second: Bool = false) -> Bool {
        let account = account(second)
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

/// Sprache, in der die App gerade läuft (in den iOS-Einstellungen pro App wählbar).
enum AppLanguage {
    static var code: String { Bundle.main.preferredLocalizations.first ?? "de" }

    /// Name der Sprache in ihr selbst, z. B. "Deutsch", "English", "Français".
    static var displayName: String {
        let code = Self.code
        return Locale(identifier: code).localizedString(forLanguageCode: code)?.localizedCapitalized ?? code
    }
}
