import Foundation
@testable import PhotoSweepCore
import XCTest

final class PairingEngineTests: XCTestCase {
    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    func testExactStemAndTimeMatchesHighConfidence() {
        let raw = RawAssetCandidate(
            id: "r1", filename: "DSC08492.ARW", uti: "com.sony.arw-raw-image",
            creationDate: date("2026-11-18T07:42:10Z"), bytes: 62_000_000,
            pixelWidth: 9504, pixelHeight: 6336
        )
        let jpg = ImageIndexEntry(
            id: "j1", filename: "DSC08492.JPG", uti: "public.jpeg",
            creationDate: date("2026-11-18T07:42:12Z"),
            pixelWidth: 9504, pixelHeight: 6336
        )
        let result = PairingEngine.pairUnstackedRawAssets(raws: [raw], nonRawImages: [jpg])
        XCTAssertEqual(result.pairs.count, 1)
        XCTAssertEqual(result.standalone.count, 0)
        XCTAssertEqual(result.pairs[0].confidence, .high)
        XCTAssertEqual(result.pairs[0].reason, "stem_and_time")
        XCTAssertEqual(result.pairs[0].timeDeltaSec, 2.0, accuracy: 0.01)
    }

    func testCameraCounterRolloverDoesNotPair() {
        let raw = RawAssetCandidate(
            id: "r1", filename: "DSC00001.ARW", uti: "com.sony.arw-raw-image",
            creationDate: date("2026-05-10T10:00:00Z"), bytes: 60_000_000,
            pixelWidth: 6000, pixelHeight: 4000
        )
        let jpg = ImageIndexEntry(
            id: "j1", filename: "DSC00001.JPG", uti: "public.jpeg",
            creationDate: date("2024-05-10T10:00:00Z"),
            pixelWidth: 6000, pixelHeight: 4000
        )
        let result = PairingEngine.pairUnstackedRawAssets(raws: [raw], nonRawImages: [jpg])
        XCTAssertEqual(result.pairs.count, 0)
        XCTAssertEqual(result.standalone.count, 1)
    }

    func testTimezoneShiftMatchesWithSameAspectRatioAndRejectsMismatch() {
        let raw = RawAssetCandidate(
            id: "r1", filename: "DSC_1942.NEF", uti: "com.nikon.ne-raw-image",
            creationDate: date("2025-12-22T13:18:45Z"), bytes: 31_000_000,
            pixelWidth: 6000, pixelHeight: 4000
        )
        let goodJpg = ImageIndexEntry(
            id: "j1", filename: "DSC_1942.JPG", uti: "public.jpeg",
            creationDate: date("2025-12-22T20:18:47Z"), // +7h +2s
            pixelWidth: 6000, pixelHeight: 4000
        )
        let badAspectJpg = ImageIndexEntry(
            id: "j2", filename: "DSC_1942.JPG", uti: "public.jpeg",
            creationDate: date("2025-12-22T20:18:46Z"),
            pixelWidth: 4000, pixelHeight: 4000 // 1:1 != 3:2
        )

        let resBad = PairingEngine.pairUnstackedRawAssets(raws: [raw], nonRawImages: [badAspectJpg])
        XCTAssertEqual(resBad.pairs.count, 0)

        let resGood = PairingEngine.pairUnstackedRawAssets(raws: [raw], nonRawImages: [goodJpg])
        XCTAssertEqual(resGood.pairs.count, 1)
        XCTAssertEqual(resGood.pairs[0].confidence, .medium)
        XCTAssertEqual(resGood.pairs[0].reason, "timezone_shift")
    }

    func testDerivedExportAndScreenshotExclusion() {
        let raw = RawAssetCandidate(
            id: "r1", filename: "DSC04112.ARW", uti: "com.sony.arw-raw-image",
            creationDate: date("2025-08-19T19:55:03Z"), bytes: 47_000_000,
            pixelWidth: 7008, pixelHeight: 4672
        )
        let screenshot = ImageIndexEntry(
            id: "js", filename: "DSC04112.JPG", uti: "public.jpeg",
            creationDate: date("2025-08-19T19:55:03Z"),
            pixelWidth: 7008, pixelHeight: 4672, isScreenshot: true
        )
        let enhanced = ImageIndexEntry(
            id: "je", filename: "DSC04112-Enhanced.jpg", uti: "public.jpeg",
            creationDate: date("2025-08-19T19:55:05Z"),
            pixelWidth: 7008, pixelHeight: 4672
        )
        let res = PairingEngine.pairUnstackedRawAssets(raws: [raw], nonRawImages: [screenshot, enhanced])
        XCTAssertEqual(res.pairs.count, 1)
        XCTAssertEqual(res.pairs[0].jpeg.id, "je")
        XCTAssertEqual(res.pairs[0].reason, "derived_export")
        XCTAssertEqual(res.pairs[0].confidence, .medium)
    }

    func testMetadataSyncFlags() {
        let alb1 = AlbumRef(id: "a1", title: "Kyoto")
        let alb2 = AlbumRef(id: "a2", title: "Prints")
        let raw = RawAssetCandidate(
            id: "r1", filename: "HASS_1.3FR", uti: "com.hasselblad.3fr-raw-image",
            creationDate: date("2026-09-12T16:04:09Z"), bytes: 214_000_000,
            pixelWidth: 11656, pixelHeight: 8742,
            isFavorite: true, hasLocation: true,
            caption: "Portrait", keywords: ["studio", "bw"], albums: [alb1, alb2]
        )
        let jpg = ImageIndexEntry(
            id: "j1", filename: "HASS_1.JPG", uti: "public.jpeg",
            creationDate: date("2026-09-12T16:04:09Z"),
            pixelWidth: 11656, pixelHeight: 8742,
            isFavorite: false, hasLocation: false,
            caption: nil, keywords: ["studio"], albums: [alb1]
        )
        let flags = PairingEngine.computeMetadataToSync(raw: raw, jpeg: jpg)
        XCTAssertEqual(flags, ["favorite", "location", "album", "caption", "keywords:1"])
    }

    func testDuplicateVideoGrouping() {
        let v1 = MediaItem(
            id: "v1", category: .hugeVideos, primaryAssetId: "v1",
            filename: "A.MP4", uti: "public.mpeg-4", pixelWidth: 3840, pixelHeight: 2160,
            totalBytes: 612_000_000, primaryBytes: 612_000_000, durationSec: 68.2
        )
        let v2 = MediaItem(
            id: "v2", category: .hugeVideos, primaryAssetId: "v2",
            filename: "A_copy.MP4", uti: "public.mpeg-4", pixelWidth: 3840, pixelHeight: 2160,
            totalBytes: 612_000_000, primaryBytes: 612_000_000, durationSec: 68.3
        )
        let v3 = MediaItem(
            id: "v3", category: .hugeVideos, primaryAssetId: "v3",
            filename: "B.MP4", uti: "public.mpeg-4", pixelWidth: 3840, pixelHeight: 2160,
            totalBytes: 612_000_000, primaryBytes: 612_000_000, durationSec: 75.0
        )
        let grouped = PairingEngine.groupDuplicateVideos([v1, v2, v3])
        XCTAssertNotNil(grouped[0].duplicateGroupId)
        XCTAssertEqual(grouped[0].duplicateGroupId, grouped[1].duplicateGroupId)
        XCTAssertNil(grouped[2].duplicateGroupId)
    }

    func testRawDetectionAndLargePhotoEligibility() {
        XCTAssertTrue(PairingEngine.isRawUTI(nil, filename: "HASS_001.3FR"))
        XCTAssertTrue(PairingEngine.isRawUTI(nil, filename: "DSCF001.RAF"))
        XCTAssertTrue(PairingEngine.isRawUTI(nil, filename: "DSC0001.ARW"))
        XCTAssertFalse(PairingEngine.isRawUTI("public.jpeg", filename: "IMG_001.JPG"))

        XCTAssertTrue(PairingEngine.isLargeDownscalablePhoto(bytes: 30_000_000, pixelWidth: 4000, pixelHeight: 3000, isRaw: false, minMB: 25))
        XCTAssertTrue(PairingEngine.isLargeDownscalablePhoto(bytes: 10_000_000, pixelWidth: 9504, pixelHeight: 6336, isRaw: false, minMB: 25, minMP: 24, minMBWithMP: 8))
        XCTAssertFalse(PairingEngine.isLargeDownscalablePhoto(bytes: 5_000_000, pixelWidth: 4000, pixelHeight: 3000, isRaw: false, minMB: 25))
        XCTAssertFalse(PairingEngine.isLargeDownscalablePhoto(bytes: 60_000_000, pixelWidth: 9504, pixelHeight: 6336, isRaw: true, minMB: 25))
    }
}
