import XCTest
@testable import FotoSyncCore

final class CleanupFinderTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    private func photo(_ id: String, _ offset: TimeInterval? = 0, width: Int = 4032, height: Int = 3024,
                       duration: Double = 0, isVideo: Bool = false, isScreenshot: Bool = false,
                       isFavorite: Bool = false, isEdited: Bool = false, isLive: Bool = false) -> CleanupPhoto {
        CleanupPhoto(id: id, date: offset.map { start.addingTimeInterval($0) }, width: width, height: height,
                     duration: duration, isVideo: isVideo, isScreenshot: isScreenshot, isFavorite: isFavorite,
                     isEdited: isEdited, isLive: isLive)
    }

    /// Helligkeit eines gezeichneten Motivs an der Stelle (x, y) von 0 bis 1.
    private func scene(_ seed: Int, _ x: Double, _ y: Double) -> Double {
        let s = Double(seed)
        return 128 + 50 * sin(x * (9 + s * 3.1) + s) * cos(y * (7 + s * 2.3)) + 40 * sin((x + y) * (5 + s) + s * 2)
    }

    private func features(_ seed: Int, shift: Double = 0, tint: Double = 0, side: Int = 96) -> ImageFeatures {
        var rgba: [UInt8] = []
        for y in 0..<side {
            for x in 0..<side {
                let v = scene(seed, Double(x) / Double(side) + shift, Double(y) / Double(side))
                rgba += [UInt8(max(0, min(255, v + tint))), UInt8(v), UInt8(v), 255]
            }
        }
        return ImageFeatures(rgba: rgba, width: side, height: side)!
    }

    private func detail(_ seed: Int, change: ClosedRange<Int>? = nil) -> ImageDetail {
        let side = ImageDetail.side
        var gray: [UInt8] = []
        for y in 0..<side {
            for x in 0..<side {
                let changed = change.map { $0.contains(x) && $0.contains(y) } ?? false
                gray.append(changed ? 0 : UInt8(scene(seed, Double(x) / Double(side), Double(y) / Double(side))))
            }
        }
        return ImageDetail(gray: gray)!
    }

    func testCopySavedLaterIsDuplicateAndOtherMotifIsNot() {
        let photos = [photo("a"), photo("copy", 90_000, width: 1600, height: 1200), photo("other", 90_100)]
        let found = CleanupFinder.duplicateCandidates(
            photos, features: ["a": features(1), "copy": features(1, side: 64), "other": features(4)])
        XCTAssertEqual(found.map { $0.map(\.id) }, [["a", "copy"]])
    }

    func testRetakeWithinAnHourIsNotADuplicateButSameTimestampIs() {
        let same = ["a": features(1), "b": features(1)]
        XCTAssertTrue(CleanupFinder.duplicateCandidates([photo("a"), photo("b", 2)], features: same).isEmpty)
        XCTAssertEqual(CleanupFinder.duplicateCandidates([photo("a"), photo("b")], features: same).count, 1)
    }

    func testScreenshotsNeedTheSameTimestamp() {
        let same = ["a": features(1), "b": features(1)]
        let later = [photo("a", isScreenshot: true), photo("b", 90_000, isScreenshot: true)]
        XCTAssertTrue(CleanupFinder.duplicateCandidates(later, features: same).isEmpty)
        let equal = [photo("a", isScreenshot: true), photo("b", isScreenshot: true)]
        XCTAssertEqual(CleanupFinder.duplicateCandidates(equal, features: same).count, 1)
    }

    func testShapeColorDurationAndMediaTypeMustMatch() {
        let same = ["a": features(1), "b": features(1)]
        func count(_ a: CleanupPhoto, _ b: CleanupPhoto, _ f: [String: ImageFeatures]) -> Int {
            CleanupFinder.duplicateCandidates([a, b], features: f).count
        }
        XCTAssertEqual(count(photo("a"), photo("b", width: 3024, height: 3024), same), 0)
        XCTAssertEqual(count(photo("a"), photo("b", isVideo: true), same), 0)
        XCTAssertEqual(count(photo("a"), photo("b"), ["a": features(1), "b": features(1, tint: 30)]), 0)
        XCTAssertEqual(count(photo("a", duration: 10, isVideo: true), photo("b", duration: 12, isVideo: true), same), 0)
        XCTAssertEqual(count(photo("a", duration: 10, isVideo: true), photo("b", duration: 10.1, isVideo: true), same), 1)
    }

    func testPlainImagesAreNeverReported() {
        let black = ImageFeatures(rgba: [UInt8](repeating: 0, count: 64 * 64 * 4), width: 64, height: 64)!
        let all = ["a": black, "b": black]
        XCTAssertTrue(CleanupFinder.duplicateCandidates([photo("a"), photo("b")], features: all).isEmpty)
        XCTAssertTrue(CleanupFinder.similar([photo("a"), photo("b", 1)], features: all).isEmpty)
    }

    func testDetailComparisonRejectsSmallChangeAndMissingImages() {
        let photos = [photo("a"), photo("b", 90_000), photo("changed", 90_001), photo("missing", 90_002)]
        let details = ["a": detail(1), "b": detail(1), "changed": detail(1, change: 100...112)]
        var confirmer = DuplicateConfirmer()
        for photo in photos { confirmer.add(photo, detail: details[photo.id]) }
        let groups = confirmer.groups
        XCTAssertEqual(groups.map { $0.photos.map(\.id) }, [["a", "b"]])
        XCTAssertEqual(groups[0].keeper, "a", "Das ältere Foto bleibt")
        XCTAssertEqual(groups[0].suggestedDeletions, ["b"])
    }

    func testSimilarGroupsByTimeAndMotif() {
        let photos = [photo("a", 0), photo("b", 5), photo("c", 50), photo("late", 200), photo("other", 201)]
        let all = ["a": features(1), "b": features(1, shift: 0.02), "c": features(1), "late": features(1), "other": features(4)]
        let groups = CleanupFinder.similar(photos, features: all)
        XCTAssertEqual(groups.map { $0.photos.map(\.id) }, [["a", "b", "c"]])
        XCTAssertEqual(groups[0].keeper, "c", "Die letzte Aufnahme bleibt")
        XCTAssertTrue(CleanupFinder.similar(photos, features: all, excluding: ["a", "b"]).isEmpty)
    }

    func testFavoritesEditsAndLivePhotosAreNotSuggestedForDeletion() {
        let photos = [photo("plain", width: 8064, height: 6048), photo("fav", isFavorite: true),
                      photo("fav2", isFavorite: true), photo("live", isLive: true), photo("edit", isEdited: true)]
        let group = CleanupGroup(photos, preferNewest: false)
        XCTAssertEqual(group.keeper, "fav")
        XCTAssertEqual(group.suggestedDeletions, ["plain"])
    }

    func testGroupsShrinkAfterDeletion() {
        let group = CleanupGroup([photo("a"), photo("b", 5), photo("c", 9)], preferNewest: true)
        XCTAssertEqual(group.keeping(["a", "b"])?.keeper, "b")
        XCTAssertNil(group.keeping(["a"]))
    }

    func testWrongBufferSizesAreRejected() {
        XCTAssertNil(ImageFeatures(rgba: [0, 0, 0, 0], width: 64, height: 64))
        XCTAssertNil(ImageDetail(gray: [1, 2, 3]))
    }
}
