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

        let scanned = await CleanupScanner.scan { _, _ in }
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
        let again = await CleanupScanner.scan { _, _ in }
        XCTAssertEqual(again?.duplicates, result.duplicates)
        XCTAssertEqual(again?.similar, result.similar)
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
        var ids: [String] = []
        try await PHPhotoLibrary.shared().performChanges {
            for (image, quality, date) in photos {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: image.jpegData(compressionQuality: quality)!, options: nil)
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
