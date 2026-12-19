import Foundation

/// Über welches Netz das iPhone gerade verbunden ist.
public enum NetworkKind: String, Sendable, Equatable {
    case wifi, wired, cellular, none
}

/// Zustand des Netzes zu einem Zeitpunkt (aus `NWPathMonitor`).
public struct NetworkSnapshot: Sendable, Equatable {
    public var kind: NetworkKind
    /// iOS-Datensparmodus («Wenig Daten») ist für dieses Netz an.
    public var isConstrained: Bool
    /// Ein VPN (z. B. WireGuard zur FRITZ!Box) ist verbunden.
    public var vpnActive: Bool

    public init(kind: NetworkKind, isConstrained: Bool = false, vpnActive: Bool = false) {
        self.kind = kind
        self.isConstrained = isConstrained
        self.vpnActive = vpnActive
    }
}

/// Regeln für die Sicherung ausserhalb des eigenen WLANs (über VPN zur FRITZ!Box).
public struct AwayRules: Sendable, Equatable {
    /// «Auch unterwegs per VPN sichern». Aus = wie bisher nur im WLAN.
    public var enabled: Bool
    /// Auch über Mobilfunk (sonst nur in fremden WLANs, z. B. Hotel oder Ferienwohnung).
    public var allowCellular: Bool
    /// Höchstens so viele MB pro Sicherung über Mobilfunk (0 = unbegrenzt).
    public var cellularLimitMB: Int

    /// Auswahl in den Einstellungen; 0 = unbegrenzt.
    public static let limitChoices = [100, 250, 500, 1000, 2000, 5000, 0]
    public static let defaultLimitMB = 500

    public init(enabled: Bool = false, allowCellular: Bool = false, cellularLimitMB: Int = AwayRules.defaultLimitMB) {
        self.enabled = enabled
        self.allowCellular = allowCellular
        self.cellularLimitMB = max(0, cellularLimitMB)
    }

    /// Limit in Bytes, `nil` = unbegrenzt.
    public var cellularLimitBytes: Int64? {
        cellularLimitMB > 0 ? Int64(cellularLimitMB) * 1_000_000 : nil
    }
}

/// Warum gerade nicht gesichert wird.
public enum NetworkBlock: Sendable, Equatable {
    /// Gar keine Verbindung.
    case offline
    /// Nicht im WLAN und «unterwegs sichern» ist aus.
    case wifiOnly
    /// Mobilfunk, aber «Auch über Mobilfunk» ist aus.
    case cellularNotAllowed
    /// Mobilfunk mit eingeschaltetem Datensparmodus.
    case lowDataMode
    /// Das Mobilfunk-Limit dieser Sicherung ist erreicht.
    case cellularLimitReached
}

public enum NetworkRules {
    /// Darf über dieses Netz gesichert werden? `nil` = ja.
    /// WLAN und Kabel sind immer erlaubt: zu Hause ist das NAS direkt erreichbar,
    /// in einem fremden WLAN nur über VPN, das prüft dann die Verbindung zum NAS.
    public static func block(for snapshot: NetworkSnapshot, rules: AwayRules) -> NetworkBlock? {
        switch snapshot.kind {
        case .none: return .offline
        case .wifi, .wired: return nil
        case .cellular:
            guard rules.enabled else { return .wifiOnly }
            guard rules.allowCellular else { return .cellularNotAllowed }
            guard !snapshot.isConstrained else { return .lowDataMode }
            return nil
        }
    }

    /// Hinweis, wenn das NAS nicht erreichbar war.
    public enum UnreachableHint: Sendable, Equatable {
        /// Zu Hause: FRITZ!Box an, richtiges WLAN (kein Gastnetz)?
        case home
        /// Über Mobilfunk ohne VPN: das NAS ist so nie erreichbar.
        case needsVPN
        /// WLAN ohne VPN, unterwegs sichern ist an: zu Hause oder VPN fehlt.
        case homeOrVPN
        /// VPN ist verbunden, trotzdem keine Antwort.
        case vpnNoAnswer
    }

    public static func unreachableHint(for snapshot: NetworkSnapshot, rules: AwayRules) -> UnreachableHint {
        if snapshot.vpnActive { return .vpnNoAnswer }
        if snapshot.kind == .cellular { return .needsVPN }
        return rules.enabled ? .homeOrVPN : .home
    }
}

/// Wacht während einer Sicherung über das Netz. Wechselt das iPhone z. B. beim Verlassen
/// des Hauses vom WLAN auf Mobilfunk, wird pausiert, wenn das nicht erlaubt ist, und über
/// Mobilfunk höchstens das eingestellte Limit übertragen. Thread-sicher.
public final class NetworkGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let rules: AwayRules
    private var snapshot: NetworkSnapshot
    /// Übertragene Bytes, als das iPhone auf Mobilfunk wechselte (`nil` = gerade kein Mobilfunk).
    private var cellularStartBytes: Int64?
    private var cellularBytesBefore: Int64 = 0
    private var lastBytes: Int64 = 0
    private var reason: NetworkBlock?

    public init(rules: AwayRules, snapshot: NetworkSnapshot) {
        self.rules = rules
        self.snapshot = snapshot
        if snapshot.kind == .cellular { cellularStartBytes = 0 }
    }

    /// Neuer Netzzustand (aus dem Pfad-Monitor).
    public func update(_ new: NetworkSnapshot) {
        lock.lock(); defer { lock.unlock() }
        let wasCellular = snapshot.kind == .cellular
        snapshot = new
        if new.kind == .cellular, !wasCellular {
            cellularStartBytes = lastBytes
        } else if new.kind != .cellular, wasCellular, let start = cellularStartBytes {
            cellularBytesBefore += lastBytes - start
            cellularStartBytes = nil
        }
    }

    /// Über Mobilfunk übertragene Bytes in diesem Lauf (ungefähr).
    public var cellularBytes: Int64 {
        lock.lock(); defer { lock.unlock() }
        return cellularBytesLocked
    }

    private var cellularBytesLocked: Int64 {
        cellularBytesBefore + (cellularStartBytes.map { lastBytes - $0 } ?? 0)
    }

    /// Für `SyncEngine.run(pauseWhen:)`: `true` = anhalten.
    public func shouldPause(bytesTransferred: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        lastBytes = bytesTransferred
        if let block = NetworkRules.block(for: snapshot, rules: rules) {
            reason = block
            return true
        }
        if snapshot.kind == .cellular, let limit = rules.cellularLimitBytes, cellularBytesLocked >= limit {
            reason = .cellularLimitReached
            return true
        }
        return false
    }

    /// Grund der letzten Pause, `nil` = nicht pausiert.
    public var pauseReason: NetworkBlock? {
        lock.lock(); defer { lock.unlock() }
        return reason
    }
}
