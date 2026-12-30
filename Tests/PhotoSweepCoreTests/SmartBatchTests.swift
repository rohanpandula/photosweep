import Foundation
@testable import PhotoSweepCore
import XCTest

final class SmartBatchTests: XCTestCase {
    func testLargePhotosDetectsExtremeTiffAndOversizedJpegs() {
        let mock = MockLibraryGenerator.makeSnapshot()
        let batches = SmartBatchEngine.suggestBatches(
            items: mock.items,
            category: .largePhotos,
            decisions: [:]
        )
        let tiffBatch = batches.first(where: { $0.id == "large-uncompressed" })
        XCTAssertNotNil(tiffBatch)
        XCTAssertEqual(tiffBatch?.title, "Extreme TIFF / Uncompressed")
        XCTAssertEqual(tiffBatch?.suggestedDecision, .downscale)
        XCTAssertTrue(tiffBatch?.itemIds.contains("mock-lp-0") == true)
        XCTAssertTrue(tiffBatch?.itemIds.contains("mock-lp-1") == true)
        // Live photo & screenshot/favorites must not slip into extreme TIFF batch
        XCTAssertFalse(tiffBatch?.itemIds.contains("mock-lp-5") == true)
        XCTAssertFalse(tiffBatch?.itemIds.contains("mock-lp-3") == true)

        // Already-decided items are excluded
        let afterQueue = SmartBatchEngine.suggestBatches(
            items: mock.items,
            category: .largePhotos,
            decisions: ["mock-lp-0": .downscale, "mock-lp-1": .downscale, "mock-lp-4": .downscale]
        )
        XCTAssertNil(afterQueue.first(where: { $0.id == "large-uncompressed" }))
    }

    func testHugeVideosProtectsOneCopyAndExcludesProtectedSubtypesFromHEVC() {
        let mock = MockLibraryGenerator.makeSnapshot()
        let batches = SmartBatchEngine.suggestBatches(
            items: mock.items,
            category: .hugeVideos,
            decisions: [:]
        )
        let dupBatch = batches.first(where: { $0.id == "videos-dup-candidates" })
        XCTAssertNotNil(dupBatch)
        XCTAssertEqual(dupBatch?.itemIds.count, 1, "Always keep 1 surviving copy per duplicate group")
        // Metadata-only duplicate group must stage for review rather than direct delete
        XCTAssertEqual(dupBatch?.suggestedDecision, .stageAlbum)

        let sha1 = MediaItem(id: "sv1", category: .hugeVideos, primaryAssetId: "sv1", filename: "1.MOV", uti: "com.apple.quicktime-movie", totalBytes: 500_000_000, primaryBytes: 500_000_000, duplicateGroupId: "sha:abc123def456", nasBackupVerified: true)
        let sha2 = MediaItem(id: "sv2", category: .hugeVideos, primaryAssetId: "sv2", filename: "2.MOV", uti: "com.apple.quicktime-movie", totalBytes: 500_000_000, primaryBytes: 500_000_000, duplicateGroupId: "sha:abc123def456", nasBackupVerified: true)
        let shaBatches = SmartBatchEngine.suggestBatches(items: [sha1, sha2], category: .hugeVideos, decisions: [:])
        XCTAssertEqual(shaBatches.first(where: { $0.id == "videos-dup-copies" })?.suggestedDecision, .delete)

        let hevcBatch = batches.first(where: { $0.id == "videos-hevc-wins" })
        XCTAssertNotNil(hevcBatch)
        XCTAssertTrue(hevcBatch?.itemIds.contains("mock-vid-1") == true)
        // Slo-Mo fav, screen recording, and Cinematic edited clips must be excluded
        XCTAssertFalse(hevcBatch?.itemIds.contains("mock-vid-2") == true)
        XCTAssertFalse(hevcBatch?.itemIds.contains("mock-vid-3") == true)
        XCTAssertFalse(hevcBatch?.itemIds.contains("mock-vid-6") == true)

        let screenBatch = batches.first(where: { $0.id == "videos-screen-recs" })
        XCTAssertNotNil(screenBatch)
        XCTAssertEqual(screenBatch?.suggestedDecision, .archiveAndDelete)
    }

    func testRawPlusJpegBurstsAndStandaloneRawSuggestions() {
        let mock = MockLibraryGenerator.makeSnapshot()

        let rawBatches = SmartBatchEngine.suggestBatches(items: mock.items, category: .rawPlusJpeg, decisions: [:])
        let stackedNas = rawBatches.first(where: { $0.id == "raw-stacked-nas" })
        XCTAssertNotNil(stackedNas)
        // mock-raw-2 is favorite+edited+rawPrimary so must not be included
        XCTAssertFalse(stackedNas?.itemIds.contains("mock-raw-2") == true)
        XCTAssertTrue(stackedNas?.itemIds.contains("mock-raw-1") == true)

        // Burst test: native auto-picked burst (without favorite) and A4000-ranked rapid-fire
        let nb = MediaItem(
            id: "nb-test", category: .bursts, primaryAssetId: "f1", filename: "IMG_1.JPG", uti: "public.jpeg",
            totalBytes: 20_000_000, primaryBytes: 20_000_000, burstKind: .nativeAppleBurst,
            burstFrames: [
                BurstFrame(id: "f1", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 10_000_000, pixelWidth: 4000, pixelHeight: 3000, isAutoPick: true, isSuggestedKeep: true),
                BurstFrame(id: "f2", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 10_000_000, pixelWidth: 4000, pixelHeight: 3000)
            ]
        )
        let rf = MediaItem(
            id: "rf-test", category: .bursts, primaryAssetId: "r1", filename: "DSC_1.JPG", uti: "public.jpeg",
            totalBytes: 24_000_000, primaryBytes: 24_000_000, burstKind: .cameraRapidFire,
            burstFrames: [
                BurstFrame(id: "r1", filename: "R1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 12_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: true, qualityScore: 92.0),
                BurstFrame(id: "r2", filename: "R2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 12_000_000, pixelWidth: 4000, pixelHeight: 3000, qualityScore: 48.0)
            ]
        )
        // Unranked native burst (no autoPick/userPick/fav/edit) must NOT be suggested
        let unrankedNb = MediaItem(
            id: "nb-unranked", category: .bursts, primaryAssetId: "u1", filename: "IMG_U.JPG", uti: "public.jpeg",
            totalBytes: 20_000_000, primaryBytes: 20_000_000, burstKind: .nativeAppleBurst,
            burstFrames: [
                BurstFrame(id: "u1", filename: "U1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 10_000_000, pixelWidth: 4000, pixelHeight: 3000, isSuggestedKeep: true),
                BurstFrame(id: "u2", filename: "U2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 10_000_000, pixelWidth: 4000, pixelHeight: 3000)
            ]
        )
        let burstBatches = SmartBatchEngine.suggestBatches(items: [nb, rf, unrankedNb], category: .bursts, decisions: [:])
        XCTAssertEqual(burstBatches.first(where: { $0.id == "bursts-native-auto" })?.itemIds, ["nb-test"])
        XCTAssertTrue(burstBatches.contains(where: { $0.id == "bursts-a4000-ranked" }))

        // Custom keeper override protecting all frames removes the burst from suggestions
        let suppressed = SmartBatchEngine.suggestBatches(items: [nb], category: .bursts, decisions: [:], burstKeeperIds: ["nb-test": ["f1", "f2"]])
        XCTAssertNil(suppressed.first(where: { $0.id == "bursts-native-auto" }))

        let srawBatches = SmartBatchEngine.suggestBatches(items: mock.items, category: .standaloneRaw, decisions: [:])
        XCTAssertTrue(srawBatches.contains(where: { $0.id == "sraw-large-nas" }))
        XCTAssertEqual(srawBatches.first(where: { $0.id == "sraw-proraw-dng" })?.title, "DNG RAW Files")
    }

    func testEscapeClearsMultiSelectionInGrid() {
        let multiCtx = ShortcutContext(isLoupe: false, category: .largePhotos, hasMultiSelection: true)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyEscape, characters: nil, modifiers: [], context: multiCtx), .escape)

        let singleCtx = ShortcutContext(isLoupe: false, category: .largePhotos, hasMultiSelection: false)
        XCTAssertNil(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyEscape, characters: nil, modifiers: [], context: singleCtx))
    }

    func testCmdASelectAllShortcutOnlyInGridWithoutModalsOrText() {
        let gridCtx = ShortcutContext(isLoupe: false, category: .largePhotos)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "a", modifiers: .command, context: gridCtx), .selectAll)

        let loupeCtx = ShortcutContext(isLoupe: true, category: .largePhotos)
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "a", modifiers: .command, context: loupeCtx))

        let typingCtx = ShortcutContext(isLoupe: false, category: .largePhotos, isEditingText: true)
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "a", modifiers: .command, context: typingCtx))

        let modalCtx = ShortcutContext(isLoupe: false, category: .largePhotos, isModalOpen: true)
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "a", modifiers: .command, context: modalCtx))
    }
}
