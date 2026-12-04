import Foundation
import Network

/// Prüft, ob das iPhone gerade im WLAN ist. Gesichert wird nur im WLAN,
/// damit keine mobilen Daten verbraucht werden.
enum HomeNetwork {
    static func isOnWiFi(timeout: TimeInterval = 2) async -> Bool {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "FotoSync.HomeNetwork")
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied && path.usesInterfaceType(.wifi))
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
