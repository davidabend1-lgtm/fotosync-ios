import FotoSyncCore
import Foundation
import MetricKit
import UIKit

/// Kleines Diagnoseprotokoll für Abstürze, das man aus der App teilen kann.
///
/// - Spuren (`note`): jede Zeile wird sofort in die Datei geschrieben (ohne Puffer), damit
///   nach einem Absturz der letzte Schritt samt Speicherverbrauch darin steht.
/// - Absturzberichte von iOS (MetricKit) werden beim nächsten Start angehängt.
/// - `begin`/`end` markieren eine laufende Prüfung. Fehlt beim nächsten Start das Ende,
///   wurde die App währenddessen beendet (`interruptedRun`).
final class Diagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Diagnostics()

    private let lock = NSLock()
    private let maxBytes = 400_000
    private let markerKey = "diagnosticsRunningTask"

    let logURL: URL = {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("SwissPhotoSafe-Diagnose.txt")
    }()

    /// Name der Aufgabe, die beim letzten Mal nicht zu Ende kam (z. B. "Prüfung"), sonst nil.
    private(set) var interruptedRun: String?

    /// Beim App-Start aufrufen.
    func start() {
        if let running = UserDefaults.standard.string(forKey: markerKey) {
            interruptedRun = running
            UserDefaults.standard.removeObject(forKey: markerKey)
            note("Neustart: \(running) wurde beim letzten Mal unerwartet beendet.")
        }
        MXMetricManager.shared.add(self)
        SMBRemoteStorage.trace = { [weak self] in self?.note($0) }
        // Wechsel in den Hintergrund und zurück: erklärt Pausen im Protokoll.
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.note("App im Hintergrund")
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.note("App wieder im Vordergrund")
        }
    }

    var hasLog: Bool { FileManager.default.fileExists(atPath: logURL.path) }

    func clearInterrupted() { interruptedRun = nil }

    func begin(_ name: String) {
        UserDefaults.standard.set(name, forKey: markerKey)
        note("Start: \(name)")
    }

    func end(_ name: String) {
        UserDefaults.standard.removeObject(forKey: markerKey)
        note("Ende: \(name)")
    }

    /// Eine Zeile mit Uhrzeit und Speicherverbrauch der App.
    func note(_ message: String) {
        let line = "\(Self.timestamp()) [\(Self.memoryMB()) MB] \(message)\n"
        append(Data(line.utf8))
    }

    private func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forUpdating: logURL) else { return }
        defer { try? handle.close() }
        if let size = try? handle.seekToEnd(), size > UInt64(maxBytes) {
            // Nur die zweite Hälfte behalten.
            try? handle.seek(toOffset: size / 2)
            let tail = (try? handle.readToEnd()) ?? Data()
            try? handle.truncate(atOffset: 0)
            try? handle.write(contentsOf: tail)
        }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    // MARK: - MetricKit

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                let meta = crash.metaData
                note("Absturzbericht von iOS: Signal \(crash.signal.map(String.init(describing:)) ?? "?"), "
                     + "Ausnahme \(crash.exceptionType.map(String.init(describing:)) ?? "?"), "
                     + "Grund \(crash.terminationReason ?? "?"), Version \(meta.applicationBuildVersion)")
                append(crash.jsonRepresentation())
                append(Data("\n".utf8))
            }
            for hang in payload.hangDiagnostics ?? [] {
                note("Hänger von iOS gemeldet: \(hang.hangDuration)")
            }
            for disk in payload.diskWriteExceptionDiagnostics ?? [] {
                note("Zu viele Schreibzugriffe gemeldet: \(disk.totalWritesCaused)")
            }
        }
    }

    // MARK: - Hilfen

    private static func timestamp() -> String {
        Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
    }

    /// Speicher, den iOS der App anrechnet (phys_footprint, darauf achtet das Speicherlimit).
    static func memoryMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(info.phys_footprint / 1_048_576)
    }
}

/// Reicht alles an das NAS weiter und schreibt die Prüfschritte ins Diagnoseprotokoll.
struct LoggingRemoteStorage: RemoteStorage {
    let base: RemoteStorage

    private func traced<T>(_ what: String, _ body: () async throws -> T) async throws -> T {
        do {
            let value = try await body()
            return value
        } catch {
            Diagnostics.shared.note("NAS-Fehler bei \(what): \(error.localizedDescription)")
            throw error
        }
    }

    func checkConnection() async throws { try await traced("Verbindung") { try await base.checkConnection() } }
    func fileSize(at path: String) async throws -> Int64? { try await base.fileSize(at: path) }
    func createDirectory(at path: String) async throws { try await base.createDirectory(at: path) }
    func write(from localFile: URL, to path: String, offset: Int64) async throws {
        try await base.write(from: localFile, to: path, offset: offset)
    }
    func write(from localFile: URL, to path: String, offset: Int64, fileDate: Date) async throws {
        try await base.write(from: localFile, to: path, offset: offset, fileDate: fileDate)
    }
    func move(from: String, to: String) async throws { try await base.move(from: from, to: to) }
    func remove(at path: String) async throws { try await base.remove(at: path) }
    func fileNames(inDirectory path: String) async throws -> Set<String>? {
        try await traced("Ordner \(path)") { try await base.fileNames(inDirectory: path) }
    }
    func setFileDate(_ date: Date, at path: String) async throws { try await base.setFileDate(date, at: path) }
    func sha256(at path: String) async throws -> String? {
        Diagnostics.shared.note("NAS lesen: Datei .\((path as NSString).pathExtension.lowercased())")
        let start = Date()
        let result = try await traced("Lesen \(path)") { try await base.sha256(at: path) }
        let seconds = Date().timeIntervalSince(start)
        if seconds >= 5 {
            Diagnostics.shared.note("NAS gelesen in \(Int(seconds)) s")
        }
        return result
    }
}
