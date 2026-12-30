import Foundation
@testable import PhotoSweepCore
import XCTest

final class MediaServerClientTests: XCTestCase {
    func testRelativeNasPathValidationAndTraversalRejection() {
        XCTAssertEqual(
            UnraidMediaServerClient.relativeNasPath(
                nasPath: "/Volumes/Media/Photos/2026/01/01/IMG_0001.JPG",
                nasRootPath: "/Volumes/Media/Photos"
            ),
            "2026/01/01/IMG_0001.JPG"
        )
        XCTAssertEqual(
            UnraidMediaServerClient.relativeNasPath(
                nasPath: "/Volumes/Media/Photos/2026/01/01/IMG_0001.JPG",
                nasRootPath: "/Volumes/Media/Photos/"
            ),
            "2026/01/01/IMG_0001.JPG"
        )
        XCTAssertNil(
            UnraidMediaServerClient.relativeNasPath(
                nasPath: "/Volumes/Other/2026/IMG_0001.JPG",
                nasRootPath: "/Volumes/Media/Photos"
            )
        )
        XCTAssertNil(
            UnraidMediaServerClient.relativeNasPath(
                nasPath: "/Volumes/Media/Photos/2026/../secret.txt",
                nasRootPath: "/Volumes/Media/Photos"
            )
        )
    }

    func testPrioritizedWarmPathsOrdersLargePhotosFirstAndDeduplicates() {
        let items = [
            MediaItem(
                id: "sraw",
                category: .standaloneRaw,
                primaryAssetId: "sraw",
                filename: "R.ARW",
                uti: "com.sony.arw-raw-image",
                totalBytes: 60_000_000,
                nasBackupPath: "/Volumes/Media/Photos/2026/R.ARW"
            ),
            MediaItem(
                id: "vid",
                category: .hugeVideos,
                primaryAssetId: "vid",
                filename: "V.MOV",
                uti: "com.apple.quicktime-movie",
                totalBytes: 2_000_000_000,
                nasBackupPath: "/Volumes/Media/Photos/2026/V.MOV"
            ),
            MediaItem(
                id: "lp-small",
                category: .largePhotos,
                primaryAssetId: "lp-small",
                filename: "S.TIF",
                uti: "public.tiff",
                totalBytes: 50_000_000,
                nasBackupPath: "/Volumes/Media/Photos/2026/S.TIF"
            ),
            MediaItem(
                id: "lp-big",
                category: .largePhotos,
                primaryAssetId: "lp-big",
                filename: "B.TIF",
                uti: "public.tiff",
                totalBytes: 612_000_000,
                nasBackupPath: "/Volumes/Media/Photos/2026/B.TIF"
            ),
            MediaItem(
                id: "pair",
                category: .rawPlusJpeg,
                primaryAssetId: "pair",
                filename: "P.ARW",
                uti: "com.sony.arw-raw-image",
                totalBytes: 70_000_000,
                nasBackupPath: "/Volumes/Media/Photos/2026/B.TIF",
                companionNasBackupPath: "/Volumes/Media/Photos/2026/P.JPG"
            )
        ]

        let paths = UnraidMediaServerClient.prioritizedWarmPaths(items: items, nasRootPath: "/Volumes/Media/Photos")
        XCTAssertEqual(paths, [
            "2026/B.TIF",
            "2026/S.TIF",
            "2026/V.MOV",
            "2026/P.JPG",
            "2026/R.ARW"
        ])
    }

    func testLegacyThresholdConfigAndSessionStateDecodeWithoutMediaServerFields() throws {
        let cfg = ThresholdConfig()
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cfg)) as? [String: Any])
        obj.removeValue(forKey: "mediaServerURL")
        obj.removeValue(forKey: "autoWarmOnLaunch")
        let decodedCfg = try JSONDecoder().decode(ThresholdConfig.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(decodedCfg.mediaServerURL, "")
        XCTAssertFalse(decodedCfg.autoWarmOnLaunch)

        let session = CullSessionState()
        var sObj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        sObj.removeValue(forKey: "mediaServerURL")
        sObj.removeValue(forKey: "autoWarmOnLaunch")
        let decodedSession = try JSONDecoder().decode(CullSessionState.self, from: JSONSerialization.data(withJSONObject: sObj))
        XCTAssertNil(decodedSession.mediaServerURL)
        XCTAssertNil(decodedSession.autoWarmOnLaunch)
    }

    func testQueryURLEncodesLiteralPlusSign() throws {
        let base = try XCTUnwrap(UnraidMediaServerClient.normalizedBaseURL("http://unraid.local:8791"))
        let url = try XCTUnwrap(UnraidMediaServerClient.makeQueryURL(
            baseURL: base,
            path: "/thumb",
            queryItems: [("path", "2026/IMG+1&a.JPG"), ("size", "640")]
        ))
        XCTAssertTrue(url.absoluteString.contains("IMG%2B1%26a.JPG"))
    }

    func testIndexerStatusDecodingAndHealthBackwardCompatibility() throws {
        let legacyHealthJSON = Data(#"{"ok":true,"cachedCount":42,"cacheBytes":1024}"#.utf8)
        let legacyHealth = try JSONDecoder().decode(MediaServerHealth.self, from: legacyHealthJSON)
        XCTAssertTrue(legacyHealth.ok)
        XCTAssertNil(legacyHealth.indexerStatus)

        let runningJSON = Data(#"""
        {
          "available": true,
          "status": "running",
          "totalFiles": 230711,
          "cachedAtStart": 35000,
          "todoTotal": 195711,
          "processedInRun": 2420,
          "completedFiles": 37420,
          "ratePerSec": 7.8,
          "etaSeconds": 24720.0,
          "deviceMode": "cuda:NVIDIA RTX A4000",
          "gpuName": "NVIDIA RTX A4000"
        }
        """#.utf8)
        let st = try JSONDecoder().decode(MediaServerIndexerStatus.self, from: runningJSON)
        XCTAssertTrue(st.isActive)
        XCTAssertTrue(st.isCUDA)
        XCTAssertEqual(st.shortDeviceLabel, "RTX A4000")
        XCTAssertEqual(st.formattedETA, "6h 52m")
        XCTAssertEqual(st.fraction, 37420.0 / 230711.0, accuracy: 0.0001)

        let cpuFallback = MediaServerIndexerStatus(available: true, status: "running", totalFiles: 100, completedFiles: 90, failedCount: 2, etaSeconds: 45, deviceMode: "cpu", gpuName: "NVIDIA RTX A4000")
        XCTAssertFalse(cpuFallback.isCUDA)
        XCTAssertEqual(cpuFallback.shortDeviceLabel, "CPU")
        XCTAssertEqual(cpuFallback.failedCount, 2)
        XCTAssertEqual(cpuFallback.formattedETA, "<1m")

        let partialJSON = Data(#"{"available":true,"status":"partial","failedCount":3}"#.utf8)
        let partial = try JSONDecoder().decode(MediaServerIndexerStatus.self, from: partialJSON)
        XCTAssertTrue(partial.isPartial)
        XCTAssertEqual(partial.failedCount, 3)
        XCTAssertEqual(partial.totalFiles, 0)
        XCTAssertEqual(partial.fraction, 0)
        XCTAssertNil(partial.formattedETA)
    }
}
