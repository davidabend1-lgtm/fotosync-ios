import FotoSyncCore
import Photos
import SwiftUI
import UIKit
import XCTest
@testable import FotoSync

/// Aufräumen mit echten Fotos in der Mediathek des Simulators. Gelöscht wird nichts.
final class CleanupTests: XCTestCase {
    func testScanFindsCopiesAndRetakesInThePhotoLibrary() async throws {
        // Im CI vorher erlaubt (tests.yml). Sonst würde der Test auf die iOS-Frage warten.
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized else {
            if ProcessInfo.processInfo.environment["CI"] != nil { XCTFail("Kein Fotozugriff (Stand \(status.rawValue))") }
            throw XCTSkip("Kein Fotozugriff")
        }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let original = scene(seed: 1, width: 1600)
        let ids = try await add([
            (original, 0.95, start),
            (scene(seed: 1, width: 800), 0.6, start.addingTimeInterval(90_000)), // kleinere Kopie, später gespeichert
            (scene(seed: 2, width: 1600), 0.95, start.addingTimeInterval(200_000)),
            (scene(seed: 2, width: 1600, shift: 12), 0.95, start.addingTimeInterval(200_004)), // gleich noch einmal
            (scene(seed: 3, width: 1600), 0.95, start.addingTimeInterval(400_000)),
        ])

        let scanned = await CleanupScanner.scan { _ in }
        let result = try XCTUnwrap(scanned)
        let mine = Set(ids)
        let duplicates = result.duplicates.filter { $0.photos.contains { mine.contains($0.id) } }
        XCTAssertEqual(duplicates.map { Set($0.photos.map(\.id)) }, [[ids[0], ids[1]]])
        XCTAssertEqual(duplicates.first?.keeper, ids[0], "Das grössere, ältere Bild bleibt")
        XCTAssertEqual(duplicates.first?.suggestedDeletions, [ids[1]])
        let similar = result.similar.filter { $0.photos.contains { mine.contains($0.id) } }
        XCTAssertEqual(similar.map { Set($0.photos.map(\.id)) }, [[ids[2], ids[3]]])
        XCTAssertEqual(CleanupCache.load().entries.keys.filter(mine.contains).count, 5)

        // Zweite Suche aus dem Zwischenspeicher: gleiches Ergebnis.
        let again = await CleanupScanner.scan { _ in }
        XCTAssertEqual(again?.duplicates, result.duplicates)
        XCTAssertEqual(again?.similar, result.similar)
    }

    /// Belastungstest, nur in cleanup-load.yml (CLEANUP_PHOTOS = Zahl der Fotos): Dauer,
    /// Speicher, Abbrechen und Weitermachen. Darin eine Gruppe mit sehr vielen gleichen Bildern.
    func testLargeLibrary() async throws {
        guard let count = ProcessInfo.processInfo.environment["CLEANUP_PHOTOS"].flatMap(Int.init) else {
            throw XCTSkip("Nur im Belastungstest")
        }
        XCTAssertEqual(PHPhotoLibrary.authorizationStatus(for: .readWrite), .authorized)
        let copies = count / 10
        var clock = Date()
        func lap(_ name: String) {
            print("LAST \(name): \(String(format: "%.1f", Date().timeIntervalSince(clock))) s, \(Self.memoryMB()) MB")
            clock = Date()
        }
        let start = Date(timeIntervalSince1970: 1_300_000_000)
        let same = scene(seed: 999_999, width: 1200).jpegData(compressionQuality: 0.8)!
        for first in stride(from: 0, to: count, by: 250) {
            var batch: [(Data, Date)] = []
            for index in first..<min(first + 250, count) {
                let date = start.addingTimeInterval(Double(index) * 7200)
                // Jedes 50. Foto so gross wie aus der Kamera.
                let width: CGFloat = index.isMultiple(of: 50) ? 4032 : 1200
                batch.append((index < copies ? same : autoreleasepool {
                    scene(seed: index, width: width).jpegData(compressionQuality: 0.8)!
                }, date))
            }
            _ = try await add(batch)
        }
        lap("\(count) Fotos anlegen")

        let peak = PeakMemory()
        let base = Self.memoryMB()
        // Mitten in der Suche abbrechen.
        let canceled = Task.detached { await CleanupScanner.scan { _ in } }
        try await Task.sleep(for: .seconds(5))
        clock = Date()
        canceled.cancel()
        let nothing = await canceled.value
        XCTAssertNil(nothing)
        XCTAssertLessThan(Date().timeIntervalSince(clock), 10, "Abbrechen dauert zu lange")
        lap("Abbrechen, \(CleanupCache.load().entries.count) schon gemerkt")

        let scanned = await CleanupScanner.scan { _ in }
        lap("Erste Suche")
        let result = try XCTUnwrap(scanned)
        let largest = result.duplicates.map(\.photos.count).max() ?? 0
        print("LAST Gruppen: \(result.duplicates.count) doppelt (grösste \(largest)), \(result.similar.count) ähnlich")
        XCTAssertGreaterThanOrEqual(CleanupCache.load().entries.count, count)
        XCTAssertEqual(largest, copies)
        // Ausser den gewollten Kopien (und denen des anderen Tests) darf nichts gemeldet werden.
        XCTAssertLessThanOrEqual(result.duplicates.count, 2)
        clock = Date()
        let again = await CleanupScanner.scan { _ in }
        lap("Zweite Suche")
        XCTAssertEqual(again?.duplicates, result.duplicates)
        let highest = peak.stop()
        print("LAST Speicher: vorher \(base) MB, höchstens \(highest) MB")
        XCTAssertLessThan(highest - base, 300, "Die Suche braucht zu viel Speicher")
    }

    /// Speicher der App, wie iOS ihn zählt.
    fileprivate static func memoryMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }

    /// Misst zehnmal pro Sekunde und merkt sich den höchsten Wert.
    private final class PeakMemory: @unchecked Sendable {
        private let lock = NSLock()
        private var highest = 0
        private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))

        init() {
            timer.schedule(deadline: .now(), repeating: 0.1)
            timer.setEventHandler { [weak self] in
                let now = CleanupTests.memoryMB()
                self?.lock.withLock { self?.highest = max(self?.highest ?? 0, now) }
            }
            timer.resume()
        }

        func stop() -> Int {
            timer.cancel()
            return lock.withLock { highest }
        }
    }

    /// Die Seiten zeichnen sich mit Beispieldaten und blockieren die App nicht.
    @MainActor
    func testPagesRenderWithDemoData() async throws {
        UserDefaults.standard.set("cleanup", forKey: "demoScreen")
        defer { UserDefaults.standard.removeObject(forKey: "demoScreen") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        for page in [AnyView(CleanupView()), AnyView(CleanupDuplicatesDemo())] {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: PushedPage(page: page))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .seconds(4))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            XCTAssertGreaterThan(colors(in: image), 30, "Die Seite ist leer")
        }
    }

    /// Wie in der App: die Seite wird in einen NavigationStack geschoben.
    private struct PushedPage: View {
        let page: AnyView
        @State private var shown = true

        var body: some View {
            NavigationStack {
                Color.white.navigationDestination(isPresented: $shown) { page }
            }
        }
    }

    private func colors(in image: UIImage) -> Int {
        let side = 100
        var pixels = [UInt32](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            context?.draw(image.cgImage!, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return Set(pixels).count
    }

    private func add(_ photos: [(UIImage, CGFloat, Date)]) async throws -> [String] {
        try await add(photos.map { ($0.jpegData(compressionQuality: $1)!, $2) })
    }

    private func add(_ photos: [(Data, Date)]) async throws -> [String] {
        var ids: [String] = []
        try await PHPhotoLibrary.shared().performChanges {
            for (data, date) in photos {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
                request.creationDate = date
                ids.append(request.placeholderForCreatedAsset!.localIdentifier)
            }
        }
        return ids
    }

    /// Gezeichnetes Motiv aus Kreisen und Balken, je `seed` ein anderes.
    private func scene(seed: Int, width: CGFloat, shift: CGFloat = 0) -> UIImage {
        let size = CGSize(width: width, height: width * 0.75)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15
            func next() -> CGFloat {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return CGFloat(state >> 40) / CGFloat(1 << 24)
            }
            UIColor(white: 0.5, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for index in 0..<40 {
                UIColor(hue: next(), saturation: 0.6, brightness: next(), alpha: 1).setFill()
                let side = (0.08 + next() * 0.25) * width
                let frame = CGRect(x: next() * width - side / 2 + shift, y: next() * size.height - side / 2,
                                   width: side, height: side * (0.5 + next()))
                if index.isMultiple(of: 2) { context.cgContext.fillEllipse(in: frame) } else { context.fill(frame) }
            }
        }
    }
}
