import CFNetwork
import FotoSyncCore
import Foundation
import Network

/// Prüft, ob das iPhone gerade im WLAN ist. Gesichert wird im WLAN, über Mobilfunk nur,
/// wenn «Auch unterwegs per VPN» und «Auch über Mobilfunk» eingeschaltet sind.
enum HomeNetwork {
    /// Aktueller Netzzustand (WLAN, Mobilfunk, Datensparmodus, VPN).
    static func snapshot(timeout: TimeInterval = 2) async -> NetworkSnapshot {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "FotoSync.HomeNetwork.snapshot")
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: snapshot(of: path))
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: NetworkSnapshot(kind: .none))
            }
        }
    }

    static func snapshot(of path: NWPath) -> NetworkSnapshot {
        let kind: NetworkKind
        if path.status != .satisfied {
            kind = .none
        } else if path.usesInterfaceType(.wifi) {
            kind = .wifi
        } else if path.usesInterfaceType(.wiredEthernet) {
            kind = .wired
        } else if path.usesInterfaceType(.cellular) || path.isExpensive {
            kind = .cellular
        } else {
            // Nur ein VPN-Tunnel sichtbar und nicht teuer: wie WLAN behandeln.
            kind = .wifi
        }
        return NetworkSnapshot(kind: kind, isConstrained: path.isConstrained, vpnActive: isVPNActive)
    }

    /// Ist gerade ein VPN verbunden (z. B. WireGuard)? iOS meldet aktive Tunnel als
    /// eigene Schnittstellen (utun, ipsec, ppp) in den Proxy-Einstellungen.
    static var isVPNActive: Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        return scoped.keys.contains { key in
            ["utun", "tun", "tap", "ipsec", "ppp"].contains { key.hasPrefix($0) }
        }
    }

    /// Beobachtet das Netz während einer Sicherung und meldet jeden Wechsel.
    final class Watcher: @unchecked Sendable {
        private let monitor = NWPathMonitor()
        private let queue = DispatchQueue(label: "FotoSync.HomeNetwork.watch")

        init(onChange: @escaping @Sendable (NetworkSnapshot) -> Void) {
            monitor.pathUpdateHandler = { path in onChange(HomeNetwork.snapshot(of: path)) }
            monitor.start(queue: queue)
        }

        func stop() { monitor.cancel() }
        deinit { monitor.cancel() }
    }

    /// WLAN oder Kabel (Ethernet-Adapter), wie bei der Sicherung (`NetworkRules.block`).
    static func isOnWiFi(timeout: TimeInterval = 2) async -> Bool {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "FotoSync.HomeNetwork")
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied
                    && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)))
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: false)
            }
        }
    }
}

/// Sorgt dafür, dass eine Continuation genau einmal fortgesetzt wird.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
