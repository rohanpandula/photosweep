import Foundation
@testable import PhotoSweepCore
import XCTest

final class UnraidIndexTests: XCTestCase {
    func testUnraidIndexDecodesAndLooksUpByDayNameAndBytes() throws {
        let json = """
        {
          "version": 1,
          "generatedAt": "2026-12-30T15:50:00Z",
          "gpuName": "NVIDIA RTX A4000",
          "deviceMode": "cuda:NVIDIA RTX A4000",
          "totalFiles": 2,
          "exactDupGroups": 1,
          "nearDupGroups": 0,
          "files": [
            {
              "relPath": "2026/09/12/HASS_1842.3FR",
              "filename": "HASS_1842.3FR",
              "bytes": 214000000,
              "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "dhash": "0123456789abcdef",
              "sharpness": 812.4,
              "qualityScore": 92.5,
              "facesCount": 1,
              "eyesOpenScore": 1.0,
              "exactDupGroupId": "sha:aaaaaaaaaaaa",
              "nearDupGroupId": null
            },
            {
              "relPath": "2026/09/13/VIDEO_01.MOV",
              "filename": "VIDEO_01.MOV",
              "bytes": 950000000,
              "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              "dhash": null,
              "sharpness": null,
              "qualityScore": null,
              "facesCount": null,
              "eyesOpenScore": null,
              "exactDupGroupId": null,
              "nearDupGroupId": null
            }
          ]
        }
        """.data(using: .utf8)!

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps_uidx_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("unraid_index.json")
        try json.write(to: file)

        let idx = try XCTUnwrap(UnraidIndex.load(from: file.path))
        XCTAssertEqual(idx.snapshot.totalFiles, 2)
        XCTAssertTrue(idx.summaryLabel.contains("RTX A4000"))

        let hit = idx.find(filename: "HASS_1842.3FR", creationDate: nil, expectedBytes: 214_000_000)
        XCTAssertEqual(hit?.exactDupGroupId, "sha:aaaaaaaaaaaa")
        XCTAssertEqual(hit?.qualityScore, 92.5)
        XCTAssertNil(idx.find(filename: "HASS_1842.3FR", creationDate: nil, expectedBytes: 123))
    }

    func testRecomputeRapidFireKeepersPrefersA4000QualityScoreOverLargerBlurryFile() {
        let frames = [
            BurstFrame(id: "blurry-big", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 25_000_000, pixelWidth: 4000, pixelHeight: 3000, sharpnessScore: 95.0, qualityScore: 41.0),
            BurstFrame(id: "sharp-best", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 12_000_000, pixelWidth: 4000, pixelHeight: 3000, sharpnessScore: 980.0, qualityScore: 94.5),
            BurstFrame(id: "mid", filename: "3.JPG", uti: "public.jpeg", creationDate: nil, bytes: 14_000_000, pixelWidth: 4000, pixelHeight: 3000, sharpnessScore: 340.0, qualityScore: 71.0)
        ]
        let ranked = BurstEngine.recomputeRapidFireKeepers(frames: frames)
        XCTAssertEqual(ranked.filter(\.isSuggestedKeep).map(\.id), ["sharp-best"])
    }

    func testLegacyThresholdConfigDecodesWithDefaultUnraidIndexPath() throws {
        let legacyJSON = """
        {
          "minVideoMB": 300,
          "minLargePhotoMB": 30,
          "minLargePhotoMP": 24.0,
          "minLargePhotoWithMPMB": 8,
          "burstMaxGapSec": 1.5,
          "burstMinFrames": 3,
          "deepScanAllPhotos": true,
          "includeHiddenAssets": false,
          "nasPhotosPath": "/Volumes/Media/Photos"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ThresholdConfig.self, from: legacyJSON)
        XCTAssertEqual(decoded.minVideoMB, 300)
        XCTAssertEqual(decoded.burstMinFrames, 3)
        XCTAssertEqual(decoded.unraidIndexPath, "/Volumes/Media/PhotoSweep-Index/unraid_index.json")
    }

    func testGroupDuplicateVideosPreservesSha256MatchesAndFallsBackToMetadata() {
        let shaShared = "1111111111112222222222223333333333334444444444445555555555556666"
        let shaUnique = "9999999999998888888888887777777777776666666666665555555555554444"
        let v1 = MediaItem(id: "v1", category: .hugeVideos, primaryAssetId: "v1", filename: "A.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 30.0, nasBackupPath: "/Volumes/Media/Photos/2026/09/01/A.MOV", nasSha256: shaShared)
        let v2 = MediaItem(id: "v2", category: .hugeVideos, primaryAssetId: "v2", filename: "B.MP4", uti: "public.mpeg-4", pixelWidth: 1920, pixelHeight: 1080, totalBytes: 400_000_000, primaryBytes: 400_000_000, durationSec: 45.0, nasBackupPath: "/Volumes/Media/Photos/2026/09/02/B.MP4", nasSha256: shaShared)
        let v3 = MediaItem(id: "v3", category: .hugeVideos, primaryAssetId: "v3", filename: "UNIQUE.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 700_000_000, primaryBytes: 700_000_000, durationSec: 50.0, nasBackupPath: "/Volumes/Media/Photos/2026/09/03/UNIQUE.MOV", nasSha256: shaUnique)
        let v4 = MediaItem(id: "v4", category: .hugeVideos, primaryAssetId: "v4", filename: "META1.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 600_000_000, primaryBytes: 600_000_000, durationSec: 60.0)
        let v5 = MediaItem(id: "v5", category: .hugeVideos, primaryAssetId: "v5", filename: "META2.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 600_000_000, primaryBytes: 600_000_000, durationSec: 60.1)

        let grouped = PairingEngine.groupDuplicateVideos([v1, v2, v3, v4, v5])
        let map = Dictionary(uniqueKeysWithValues: grouped.map { ($0.id, $0.duplicateGroupId) })
        XCTAssertEqual(map["v1"] ?? nil, "sha:\(shaShared.prefix(12))")
        XCTAssertEqual(map["v2"] ?? nil, "sha:\(shaShared.prefix(12))")
        XCTAssertNil(map["v3"] ?? nil)
        XCTAssertEqual(map["v4"] ?? nil, "dup-1")
        XCTAssertEqual(map["v5"] ?? nil, "dup-1")
    }

    func testLoadSummaryLabelSupportsCompactAndPrettyJSON() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps_sum_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let compact = #"{"version":1,"generatedAt":"2026-12-30T15:50:00Z","gpuName":"NVIDIA RTX A4000","deviceMode":"cuda:NVIDIA RTX A4000","totalFiles":120,"exactDupGroups":0,"nearDupGroups":0,"files":[]}"#
        let compactURL = dir.appendingPathComponent("compact.json")
        try Data(compact.utf8).write(to: compactURL)
        XCTAssertEqual(UnraidIndex.loadSummaryLabel(from: compactURL.path), "A4000 Index: 120 files (NVIDIA RTX A4000)")

        let pretty = """
        {
          "files": [],
          "version": 1,
          "generatedAt": "2026-12-30T15:50:00Z",
          "gpuName": "CPU",
          "deviceMode": "cpu",
          "totalFiles": 42,
          "exactDupGroups": 0,
          "nearDupGroups": 0
        }
        """
        let prettyURL = dir.appendingPathComponent("pretty.json")
        try Data(pretty.utf8).write(to: prettyURL)
        XCTAssertEqual(UnraidIndex.loadSummaryLabel(from: prettyURL.path), "A4000 Index: 42 files (CPU)")
    }

    func testBuildNativeBurstItemForwardsA4000Scores() throws {
        let frames = [
            BurstFrame(id: "f1", filename: "IMG_1.JPG", uti: "public.jpeg", creationDate: Date(), bytes: 4_000_000, pixelWidth: 4032, pixelHeight: 3024, isAutoPick: true, sharpnessScore: 912.4, qualityScore: 94.2, facesCount: 2),
            BurstFrame(id: "f2", filename: "IMG_2.JPG", uti: "public.jpeg", creationDate: Date().addingTimeInterval(0.1), bytes: 3_900_000, pixelWidth: 4032, pixelHeight: 3024, sharpnessScore: 220.0, qualityScore: 55.1, facesCount: 1)
        ]
        let item = try XCTUnwrap(BurstEngine.buildNativeBurstItem(burstIdentifier: "B1", frames: frames))
        XCTAssertEqual(item.burstFrames[0].sharpnessScore, 912.4)
        XCTAssertEqual(item.burstFrames[0].qualityScore, 94.2)
        XCTAssertEqual(item.burstFrames[0].facesCount, 2)
        XCTAssertEqual(item.burstFrames[1].qualityScore, 55.1)
    }

    func testStrictNasPathBindingRejectsStemAndAmbiguousMatches() {
        let r1 = UnraidFileRecord(relPath: "2026/09/12/IMG_1234.JPG", filename: "IMG_1234.JPG", bytes: 50_000_000, sha256: "a1")
        let r2 = UnraidFileRecord(relPath: "2026/09/13/DUP.MOV", filename: "DUP.MOV", bytes: 100_000_000, sha256: "b1")
        let r3 = UnraidFileRecord(relPath: "2026/09/14/DUP.MOV", filename: "DUP.MOV", bytes: 100_000_000, sha256: "b2")
        let idx = UnraidIndex(snapshot: UnraidIndexSnapshot(generatedAt: "2026-12-30T00:00:00Z", gpuName: "CPU", deviceMode: "cpu", totalFiles: 3, exactDupGroups: 0, nearDupGroups: 0, files: [r1, r2, r3]))

        // Exact NAS path lookup checks byte size
        XCTAssertEqual(idx.record(forNasPath: "/Volumes/Media/Photos/2026/09/12/IMG_1234.JPG", nasRootPath: "/Volumes/Media/Photos/", expectedBytes: 50_000_000)?.sha256, "a1")
        XCTAssertNil(idx.record(forNasPath: "/Volumes/Media/Photos/2026/09/12/IMG_1234.JPG", nasRootPath: "/Volumes/Media/Photos", expectedBytes: 49_999_999))
        // Different extension must never match via stem
        XCTAssertNil(idx.find(filename: "IMG_1234.DNG", creationDate: nil, expectedBytes: 50_000_000))
        // Ambiguous same-name same-size without date returns nil
        XCTAssertNil(idx.find(filename: "DUP.MOV", creationDate: nil, expectedBytes: 100_000_000))
    }

    func testGroupDuplicateVideosExcludesConflictingKnownHashes() {
        let shaA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let shaB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let a = MediaItem(id: "a", category: .hugeVideos, primaryAssetId: "a", filename: "A.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 30.0, nasSha256: shaA)
        let b = MediaItem(id: "b", category: .hugeVideos, primaryAssetId: "b", filename: "B.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 30.0, nasSha256: shaB)
        let u = MediaItem(id: "u", category: .hugeVideos, primaryAssetId: "u", filename: "U.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 30.0)

        let direct = PairingEngine.groupDuplicateVideos([a, b])
        XCTAssertTrue(direct.allSatisfy { $0.duplicateGroupId == nil })

        let bridged = PairingEngine.groupDuplicateVideos([a, u, b])
        XCTAssertTrue(bridged.allSatisfy { $0.duplicateGroupId == nil })
    }

    func testRapidFirePreservesPrimaryResourceBytesSeparateFromTotalBytes() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let shots = (0..<4).map { i in
            BurstShotInput(
                primaryAssetId: "rf-\(i)",
                companionAssetId: "rf-jpg-\(i)",
                filename: "DSC000\(i).ARW",
                companionFilename: "DSC000\(i).JPG",
                uti: "com.sony.arw-raw-image",
                creationDate: base.addingTimeInterval(Double(i) * 0.3),
                totalBytes: 68_000_000,
                primaryBytes: 60_000_000,
                pixelWidth: 9504,
                pixelHeight: 6336
            )
        }
        let bursts = BurstEngine.detectRapidFireSequences(shots: shots, maxGapSec: 2.0, minFrames: 4)
        let burst = try XCTUnwrap(bursts.first)
        XCTAssertEqual(burst.burstFrames[0].bytes, 68_000_000)
        XCTAssertEqual(burst.burstFrames[0].primaryResourceBytes, 60_000_000)
    }

    func testPrimaryResourceBytesFallsBackWhenStoredPrimaryBytesIsZero() {
        let f = BurstFrame(id: "j1", filename: "IMG_1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 5_000_000, pixelWidth: 4032, pixelHeight: 3024, primaryBytes: 0)
        XCTAssertEqual(f.primaryResourceBytes, 5_000_000)
    }

    func testRescanInvalidatesBurstWhenNewlyFavoritedFrameWouldBeDeleted() {
        let f1 = BurstFrame(id: "f1", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: true)
        let f2 = BurstFrame(id: "f2", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: false)
        let oldBurst = MediaItem(id: "b1", category: .bursts, primaryAssetId: "f1", filename: "1.JPG", uti: "public.jpeg", totalBytes: 8_000_000, primaryBytes: 8_000_000, burstKind: .cameraRapidFire, burstFrames: [f1, f2])

        // Scenario A: A4000 shifts suggestion to f2, no new favorite/edit -> frozen manual/queued keeper f1 stays valid
        let f1Old = BurstFrame(id: "f1", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: false, qualityScore: 50)
        let f2Suggested = BurstFrame(id: "f2", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: true, qualityScore: 95)
        let scoredBurst = MediaItem(id: "b1", category: .bursts, primaryAssetId: "f2", filename: "1.JPG", uti: "public.jpeg", totalBytes: 8_000_000, primaryBytes: 8_000_000, burstKind: .cameraRapidFire, burstFrames: [f1Old, f2Suggested])

        let prevSnap = AuditSnapshot(items: [oldBurst])
        let scoredSnap = AuditSnapshot(items: [scoredBurst])
        XCTAssertTrue(BurstEngine.burstIdsToInvalidateAfterRescan(
            previous: prevSnap,
            next: scoredSnap,
            decisions: ["b1": .keepBestDeleteRest],
            burstKeeperIds: ["b1": ["f1"]]
        ).isEmpty)

        // Scenario B: User favorites f2 in Photos and rescans -> MUST invalidate even with frozen override ["f1"]
        let f2Fav = BurstFrame(id: "f2", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: true, isFavorite: true)
        let favSnap = AuditSnapshot(items: [MediaItem(id: "b1", category: .bursts, primaryAssetId: "f2", filename: "1.JPG", uti: "public.jpeg", totalBytes: 8_000_000, primaryBytes: 8_000_000, burstKind: .cameraRapidFire, burstFrames: [f1Old, f2Fav])])
        XCTAssertEqual(BurstEngine.burstIdsToInvalidateAfterRescan(
            previous: prevSnap,
            next: favSnap,
            decisions: ["b1": .keepBestDeleteRest],
            burstKeeperIds: ["b1": ["f1"]]
        ), ["b1"])
    }

    func testGroupDuplicateVideosRejectsSharedSingleNasPath() {
        let sha = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
        let sharedPath = "/Volumes/Media/Photos/2026/09/12/DUP.MOV"
        let v1 = MediaItem(id: "v1", category: .hugeVideos, primaryAssetId: "v1", filename: "DUP.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 30.0, nasBackupPath: sharedPath, nasSha256: sha)
        let v2 = MediaItem(id: "v2", category: .hugeVideos, primaryAssetId: "v2", filename: "DUP.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 1920, pixelHeight: 1080, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 45.0, nasBackupPath: sharedPath, nasSha256: sha)
        let resShared = PairingEngine.groupDuplicateVideos([v1, v2])
        XCTAssertTrue(resShared.allSatisfy { $0.duplicateGroupId == nil })

        let v3 = MediaItem(id: "v3", category: .hugeVideos, primaryAssetId: "v3", filename: "COPY.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 1920, pixelHeight: 1080, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 45.0, nasBackupPath: "/Volumes/Media/Photos/2026/09/13/COPY.MOV", nasSha256: sha)
        let resDistinct = PairingEngine.groupDuplicateVideos([v1, v3])
        XCTAssertEqual(resDistinct[0].duplicateGroupId, "sha:\(sha.prefix(12))")
        XCTAssertEqual(resDistinct[1].duplicateGroupId, "sha:\(sha.prefix(12))")

        // Offline matches without nasBackupPath must NOT be treated as independent SHA-256 duplicates
        let o1 = MediaItem(id: "o1", category: .hugeVideos, primaryAssetId: "o1", filename: "DUP.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 3840, pixelHeight: 2160, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 30.0, nasSha256: sha)
        let o2 = MediaItem(id: "o2", category: .hugeVideos, primaryAssetId: "o2", filename: "DUP.MOV", uti: "com.apple.quicktime-movie", pixelWidth: 1920, pixelHeight: 1080, totalBytes: 500_000_000, primaryBytes: 500_000_000, durationSec: 45.0, nasSha256: sha)
        let resOffline = PairingEngine.groupDuplicateVideos([o1, o2])
        XCTAssertTrue(resOffline.allSatisfy { $0.duplicateGroupId == nil })
    }

    func testPartialA4000CoverageFallsBackToByteSizeAndRetainedOverridesInvalidate() {
        let partial = [
            BurstFrame(id: "blurry-scored", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 3_000_000, pixelWidth: 4000, pixelHeight: 3000, qualityScore: 0.0),
            BurstFrame(id: "unscored-big", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 12_000_000, pixelWidth: 4000, pixelHeight: 3000)
        ]
        XCTAssertEqual(BurstEngine.recomputeRapidFireKeepers(frames: partial).filter(\.isSuggestedKeep).map(\.id), ["unscored-big"])

        let oldB = MediaItem(id: "b1", category: .bursts, primaryAssetId: "f1", filename: "1.JPG", uti: "public.jpeg", totalBytes: 8_000_000, primaryBytes: 8_000_000, burstKind: .cameraRapidFire, burstFrames: [
            BurstFrame(id: "f1", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: true),
            BurstFrame(id: "f2", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000)
        ])
        let newB = MediaItem(id: "b1", category: .bursts, primaryAssetId: "f1", filename: "1.JPG", uti: "public.jpeg", totalBytes: 8_000_000, primaryBytes: 8_000_000, burstKind: .cameraRapidFire, burstFrames: [
            BurstFrame(id: "f1", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: true),
            BurstFrame(id: "f2", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 4_000_000, pixelWidth: 4000, pixelHeight: 3000, isFavorite: true)
        ])
        // Even with NO active decision (after Clear Queue), retained override ["f1"] MUST invalidate when f2 is favorited
        XCTAssertEqual(BurstEngine.burstIdsToInvalidateAfterRescan(
            previous: AuditSnapshot(items: [oldB]),
            next: AuditSnapshot(items: [newB]),
            decisions: [:],
            burstKeeperIds: ["b1": ["f1"]]
        ), ["b1"])
    }

    func testAmbiguousSameDayDoesNotFallThroughToAdjacentDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let sameDay = cal.date(from: DateComponents(year: 2026, month: 9, day: 12, hour: 12))!
        let r1 = UnraidFileRecord(relPath: "2026/09/12/a/IMG_1.JPG", filename: "IMG_1.JPG", bytes: 4_000_000, sha256: "s1")
        let r2 = UnraidFileRecord(relPath: "2026/09/12/b/IMG_1.JPG", filename: "IMG_1.JPG", bytes: 4_000_000, sha256: "s2")
        let rAdj = UnraidFileRecord(relPath: "2026/09/13/IMG_1.JPG", filename: "IMG_1.JPG", bytes: 4_000_000, sha256: "adj")
        let idx = UnraidIndex(snapshot: UnraidIndexSnapshot(generatedAt: "2026-12-30T00:00:00Z", gpuName: "CPU", deviceMode: "cpu", totalFiles: 3, exactDupGroups: 0, nearDupGroups: 0, files: [r1, r2, rAdj]))
        XCTAssertNil(idx.find(filename: "IMG_1.JPG", creationDate: sameDay, expectedBytes: 4_000_000))
    }
}
