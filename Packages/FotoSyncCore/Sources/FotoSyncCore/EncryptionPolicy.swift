/// Entscheidet, ob die SMB-Verbindung zum NAS verschlüsselt sein muss (SMB3-Verschlüsselung).
///
/// Prinzip „beim ersten Mal vertrauen, dann festhalten“:
/// - Solange noch keine verschlüsselte Verbindung geklappt hat, wird zuerst
///   verschlüsselt versucht und nur bei Misserfolg unverschlüsselt.
/// - Hat eine verschlüsselte Verbindung einmal geklappt, wird ab dann nur noch
///   verschlüsselt verbunden. Ein Angreifer im WLAN kann die Verbindung dann
///   nicht mehr unbemerkt auf „unverschlüsselt“ herabstufen.
/// - Nur der Knopf „Verbindung testen“ darf die Festlegung neu bestimmen, z. B.
///   nach einem Wechsel auf ein anderes NAS.
public struct EncryptionPolicy: Equatable, Sendable {
    /// `true`, sobald einmal eine verschlüsselte Verbindung geklappt hat.
    public var requiresEncryption: Bool

    public init(requiresEncryption: Bool) {
        self.requiresEncryption = requiresEncryption
    }

    /// Reihenfolge der Verbindungsversuche (`true` = verschlüsselt).
    /// - Parameter reevaluating: `true` beim ausdrücklichen Verbindungstest.
    public func attempts(reevaluating: Bool = false) -> [Bool] {
        if requiresEncryption && !reevaluating { return [true] }
        return [true, false]
    }

    /// Neue Festlegung nach einer erfolgreichen Verbindung.
    /// - Parameters:
    ///   - encrypted: ob die erfolgreiche Verbindung verschlüsselt war.
    ///   - reevaluating: `true` beim ausdrücklichen Verbindungstest.
    public func after(successWithEncryption encrypted: Bool, reevaluating: Bool = false) -> EncryptionPolicy {
        if reevaluating { return EncryptionPolicy(requiresEncryption: encrypted) }
        return EncryptionPolicy(requiresEncryption: requiresEncryption || encrypted)
    }
}
