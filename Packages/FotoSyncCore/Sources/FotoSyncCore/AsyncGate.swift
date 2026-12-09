/// Lässt immer nur eine Aufgabe gleichzeitig durch, in der Reihenfolge des Eintreffens.
/// Für das NAS: Die SMB-Verbindung ist eine einzige Sitzung; gleichzeitige Anfragen von
/// mehreren Aufgaben bringen nichts und sind ein unnötiges Risiko.
public actor AsyncGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func run<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        await enter()
        defer { leave() }
        return try await body()
    }

    private func enter() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
