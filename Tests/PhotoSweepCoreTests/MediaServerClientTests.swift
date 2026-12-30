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
}
