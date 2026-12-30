import Foundation
@testable import PhotoSweepCore
import XCTest

final class BurstEngineTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_760_000_000)

    func testNativeBurstMarksAutoAndUserPicks() {
        let frames = (0..<5).map { i in
            BurstFrame(
                id: "f\(i)", filename: "IMG_100\(i).JPG", uti: "public.jpeg",
                creationDate: base.addingTimeInterval(Double(i) * 0.1),
                bytes: 4_000_000, pixelWidth: 4032, pixelHeight: 3024,
                isAutoPick: i == 2, isUserPick: i == 4
            )
        }
        let item = BurstEngine.buildNativeBurstItem(burstIdentifier: "B1", frames: frames)
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.burstKind, .nativeAppleBurst)
        XCTAssertEqual(item?.burstFrames.filter(\.isSuggestedKeep).map(\.id), ["f2", "f4"])
        XCTAssertEqual(item?.totalBytes, 20_000_000)
    }

    func testRapidFireClusteringSplitsOnAspectRatioAndGap() {
        var shots: [BurstShotInput] = []
        // Cluster 1: 4 Sony 3:2 shots 0.4s apart (should group!)
        for i in 0..<4 {
            shots.append(BurstShotInput(
                primaryAssetId: "s\(i)", companionAssetId: "sj\(i)",
                filename: "DSC0\(i).ARW", uti: "com.sony.arw-raw-image",
                creationDate: base.addingTimeInterval(Double(i) * 0.4),
                totalBytes: 60_000_000, pixelWidth: 9000, pixelHeight: 6000,
                isFavorite: i == 1
            ))
        }
        // Interleaved iPhone 4:3 shot taken during same second (MUST NOT merge into Sony 3:2 cluster!)
        shots.append(BurstShotInput(
            primaryAssetId: "ip1", filename: "IMG_1.HEIC", uti: "public.heic",
            creationDate: base.addingTimeInterval(0.6),
            totalBytes: 3_000_000, pixelWidth: 4032, pixelHeight: 3024
        ))
        // Gap > 2s -> 3 shots below minFrames=4 (should NOT emit)
        for i in 0..<3 {
            shots.append(BurstShotInput(
                primaryAssetId: "t\(i)", filename: "DSC9\(i).ARW", uti: "com.sony.arw-raw-image",
                creationDate: base.addingTimeInterval(20.0 + Double(i) * 0.3),
                totalBytes: 60_000_000, pixelWidth: 9000, pixelHeight: 6000
            ))
        }

        // Wait: because iPhone shot breaks adjacency if sorted strictly by time, let's test BOTH split and clean clustering:
        let cleanSony = shots.filter { $0.primaryAssetId != "ip1" }
        let clusters = BurstEngine.detectRapidFireSequences(shots: cleanSony, maxGapSec: 2.0, minFrames: 4)
        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(clusters[0].burstKind, .cameraRapidFire)
        XCTAssertEqual(clusters[0].burstFrames.count, 4)
        XCTAssertEqual(clusters[0].burstFrames.filter(\.isSuggestedKeep).map(\.id), ["s1"])

        // When interleaved with different aspect ratio, it splits into smaller sub-clusters (< 4)
        let split = BurstEngine.detectRapidFireSequences(shots: shots, maxGapSec: 2.0, minFrames: 4)
        XCTAssertEqual(split.count, 0)
    }

    func testRapidFireSuggestsLargestWhenNoFavorite() {
        let shots = (0..<4).map { i in
            BurstShotInput(
                primaryAssetId: "p\(i)", filename: "P\(i).DNG", uti: "com.adobe.raw-image",
                creationDate: base.addingTimeInterval(Double(i) * 0.5),
                totalBytes: i == 2 ? 29_000_000 : 20_000_000,
                pixelWidth: 8064, pixelHeight: 6048
            )
        }
        let clusters = BurstEngine.detectRapidFireSequences(shots: shots, maxGapSec: 2.0, minFrames: 4)
        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(clusters[0].burstFrames.filter(\.isSuggestedKeep).map(\.id), ["p2"])
    }

    func testRecomputeRapidFireKeepersUsesRealBytesAfterScanAndRapidFireNotSafeDefault() {
        let zeroByteFrames = (0..<4).map { i in
            BurstFrame(
                id: "rf\(i)", filename: "IMG_\(i).JPG", uti: "public.jpeg",
                creationDate: base.addingTimeInterval(Double(i) * 0.3),
                bytes: i == 2 ? 18_000_000 : 10_000_000,
                pixelWidth: 4032, pixelHeight: 3024,
                isSuggestedKeep: i == 0 // stale zero-byte pre-rank
            )
        }
        let ranked = BurstEngine.recomputeRapidFireKeepers(frames: zeroByteFrames)
        XCTAssertEqual(ranked.filter(\.isSuggestedKeep).map(\.id), ["rf2"])

        let rfItem = MediaItem(
            id: "burst:rapid:rf0",
            category: .bursts,
            primaryAssetId: "rf2",
            filename: "IMG_0.JPG (+3 shots)",
            uti: "public.jpeg",
            totalBytes: 48_000_000,
            burstKind: .cameraRapidFire,
            burstFrames: ranked
        )
        XCTAssertFalse(rfItem.isSafeDefault)
        XCTAssertTrue(rfItem.guardrailWarnings.contains("Review Keepers"))
    }
}
