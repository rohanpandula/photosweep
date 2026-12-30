import Foundation
@testable import PhotoSweepCore
import XCTest

final class FilterSortEngineTests: XCTestCase {
    func testExecutionPlanEnforcesEditedLiveCanaryAndCompatibility() {
        let items = [
            MediaItem(id: "r-ok", category: .rawPlusJpeg, primaryAssetId: "r-ok", filename: "OK.ARW", uti: "com.sony.arw-raw-image", totalBytes: 65_000_000, primaryBytes: 60_000_000, companionBytes: 5_000_000, rawPairKind: .stacked),
            MediaItem(id: "r-edit", category: .rawPlusJpeg, primaryAssetId: "r-edit", filename: "EDITED.RAF", uti: "com.fuji.raw-image", totalBytes: 110_000_000, primaryBytes: 100_000_000, companionBytes: 10_000_000, rawPairKind: .stacked, hasUserAdjustments: true),
            MediaItem(id: "lp-live", category: .largePhotos, primaryAssetId: "lp-live", filename: "LIVE.HEIC", uti: "public.heic", totalBytes: 15_000_000, primaryBytes: 15_000_000, isLivePhoto: true),
            MediaItem(id: "v-ro", category: .hugeVideos, primaryAssetId: "v-ro", filename: "RO.MOV", uti: "com.apple.quicktime-movie", totalBytes: 500_000_000, primaryBytes: 500_000_000, canDelete: false),
            MediaItem(id: "v-bad-strip", category: .hugeVideos, primaryAssetId: "v-bad-strip", filename: "VID.MOV", uti: "com.apple.quicktime-movie", totalBytes: 400_000_000, primaryBytes: 400_000_000)
        ]

        let decisions: [String: CullDecision] = [
            "r-ok": .stripRaw,
            "r-edit": .stripRaw,
            "lp-live": .downscale,
            "v-ro": .delete,
            "v-bad-strip": .stripRaw
        ]

        let plan = FilterSortEngine.buildExecutionPlan(
            items: items,
            decisions: decisions,
            options: ActionExecutionOptions(dryRun: true, canary: false, allowEdited: false, allowLivePhotos: false)
        )
        XCTAssertEqual(plan.actions.map(\.id), ["r-ok"])
        XCTAssertEqual(plan.skippedOutcomes.count, 4)

        // Canary caps to 1 item even when allowEdited=true
        let canaryPlan = FilterSortEngine.buildExecutionPlan(
            items: items,
            decisions: decisions,
            options: ActionExecutionOptions(dryRun: false, canary: true, allowEdited: true, allowLivePhotos: true)
        )
        XCTAssertEqual(canaryPlan.actions.count, 1)
        XCTAssertEqual(canaryPlan.actions[0].id, "r-edit") // largest first
    }

    func testFilteringSortingAndBreakdowns() {
        let mock = MockLibraryGenerator.makeSnapshot()
        var criteria = FilterCriteria()
        criteria.category = .hugeVideos
        criteria.minVideoMB = 500
        criteria.sortOption = .highestBitrateOrMP
        let vids = FilterSortEngine.filterAndSort(items: mock.items, decisions: [:], criteria: criteria, preset: DownscalePreset())
        XCTAssertTrue(vids.allSatisfy { $0.totalBytes >= 500_000_000 })
        XCTAssertEqual(vids.first?.id, "mock-vid-1")

        criteria.videoSubFilter = .duplicates
        let dups = FilterSortEngine.filterAndSort(items: mock.items, decisions: [:], criteria: criteria, preset: DownscalePreset())
        XCTAssertEqual(dups.count, 2)

        criteria.category = .rawPlusJpeg
        criteria.videoSubFilter = .all
        criteria.nasFilter = .backedUpOnly
        let nasOnly = FilterSortEngine.filterAndSort(items: mock.items, decisions: [:], criteria: criteria, preset: DownscalePreset())
        XCTAssertTrue(nasOnly.allSatisfy(\.nasBackupVerified))

        let bd = FilterSortEngine.computeBreakdowns(items: nasOnly)
        XCTAssertFalse(bd.byExtension.isEmpty)
        XCTAssertFalse(bd.byYear.isEmpty)

        // RAW Only sub-filter (DNG / ProRAW vs Camera RAW)
        var rawOnlyCriteria = FilterCriteria()
        rawOnlyCriteria.category = .standaloneRaw
        rawOnlyCriteria.standaloneRawSubFilter = .dngProRaw
        let dngs = FilterSortEngine.filterAndSort(items: mock.items, decisions: [:], criteria: rawOnlyCriteria, preset: DownscalePreset())
        XCTAssertEqual(dngs.count, 2)
        XCTAssertTrue(dngs.allSatisfy { $0.fileExtension == "DNG" })

        rawOnlyCriteria.standaloneRawSubFilter = .cameraRaw
        let camRaws = FilterSortEngine.filterAndSort(items: mock.items, decisions: [:], criteria: rawOnlyCriteria, preset: DownscalePreset())
        XCTAssertEqual(camRaws.count, 1)
        XCTAssertEqual(camRaws[0].fileExtension, "NEF")
    }

    func testBurstQueueSummaryAndPlan() {
        let mock = MockLibraryGenerator.makeSnapshot()
        guard let nb = mock.items.first(where: { $0.burstKind == .nativeAppleBurst }) else {
            return XCTFail("Missing native burst")
        }
        let summary = FilterSortEngine.summarizeQueue(
            items: mock.items,
            decisions: [nb.id: .keepBestDeleteRest],
            preset: DownscalePreset()
        )
        XCTAssertEqual(summary.burstKeepBestCount, 1)
        XCTAssertEqual(summary.burstKeepBestFrameCount, nb.burstFrames.count - 2)
        XCTAssertGreaterThan(summary.estimatedBytesReclaimed, 0)

        let plan = FilterSortEngine.buildExecutionPlan(
            items: mock.items,
            decisions: [nb.id: .keepBestDeleteRest],
            options: ActionExecutionOptions(dryRun: true, canary: true)
        )
        XCTAssertEqual(plan.actions.count, 1)
        XCTAssertEqual(plan.actions[0].decision, .keepBestDeleteRest)
        XCTAssertEqual(plan.actions[0].targetBurstFrameIds.count, 1)

        // Move & Delete applies to bursts too
        let movePlan = FilterSortEngine.buildExecutionPlan(
            items: mock.items,
            decisions: [nb.id: .archiveAndDelete],
            options: ActionExecutionOptions(dryRun: true, canary: false)
        )
        XCTAssertEqual(movePlan.actions.count, 1)
        XCTAssertEqual(movePlan.actions[0].targetBurstFrameIds.count, nb.burstFrames.count)
    }

    func testCrossCategoryKeepProtectsOverlappingAssetFromDeletion() {
        let sharedFrameId = "shared-asset-1"
        let pairItem = MediaItem(
            id: "pair:\(sharedFrameId)",
            category: .rawPlusJpeg,
            primaryAssetId: sharedFrameId,
            companionAssetId: "shared-jpg-1",
            filename: "IMG_1001.ARW",
            companionFilename: "IMG_1001.JPG",
            uti: "com.sony.arw-raw-image",
            companionUti: "public.jpeg",
            totalBytes: 70_000_000,
            primaryBytes: 60_000_000,
            companionBytes: 10_000_000,
            rawPairKind: .separate
        )
        let burstItem = MediaItem(
            id: "burst-1",
            category: .bursts,
            primaryAssetId: sharedFrameId,
            filename: "BURST_1001",
            uti: "com.sony.arw-raw-image",
            totalBytes: 140_000_000,
            burstKind: .cameraRapidFire,
            burstFrames: [
                BurstFrame(id: sharedFrameId, companionAssetId: "shared-jpg-1", filename: "IMG_1001.ARW", uti: "com.sony.arw-raw-image", creationDate: nil, bytes: 70_000_000, pixelWidth: 6000, pixelHeight: 4000, isSuggestedKeep: false),
                BurstFrame(id: "other-frame-2", filename: "IMG_1002.ARW", uti: "com.sony.arw-raw-image", creationDate: nil, bytes: 70_000_000, pixelWidth: 6000, pixelHeight: 4000, isSuggestedKeep: true)
            ]
        )

        let plan = FilterSortEngine.buildExecutionPlan(
            items: [pairItem, burstItem],
            decisions: [
                pairItem.id: .keep,
                burstItem.id: .delete
            ],
            options: ActionExecutionOptions(dryRun: true, canary: false)
        )
        XCTAssertEqual(plan.actions.count, 1)
        XCTAssertEqual(plan.actions[0].targetBurstFrameIds, ["other-frame-2"])
        XCTAssertTrue(plan.skippedOutcomes.contains(where: { $0.id == sharedFrameId && $0.detail.contains("Keep decision") }))
    }

    func testSharedLibraryTranscodeSubtypesBurstCanaryCapAndAlbumFilter() {
        let shared = MediaItem(
            id: "shared-1", category: .largePhotos, primaryAssetId: "shared-1",
            filename: "SHARED.JPG", uti: "public.jpeg", totalBytes: 30_000_000,
            isSharedOrSynced: true, albums: [AlbumRef(id: "a1", title: "Trip 2026")]
        )
        let slomo = MediaItem(
            id: "vid-slomo", category: .hugeVideos, primaryAssetId: "vid-slomo",
            filename: "SLOMO.MOV", uti: "com.apple.quicktime-movie", totalBytes: 900_000_000,
            durationSec: 60, isSlomo: true
        )
        let normalVid = MediaItem(
            id: "vid-ok", category: .hugeVideos, primaryAssetId: "vid-ok",
            filename: "DRONE.MOV", uti: "com.apple.quicktime-movie", totalBytes: 1_200_000_000,
            durationSec: 60, bitrateMbps: 160
        )
        let burst = MediaItem(
            id: "burst-del", category: .bursts, primaryAssetId: "bf1",
            filename: "BURST", uti: "public.jpeg", totalBytes: 30_000_000,
            burstKind: .nativeAppleBurst,
            burstFrames: [
                BurstFrame(id: "bf1", filename: "1.JPG", uti: "public.jpeg", creationDate: nil, bytes: 10_000_000, pixelWidth: 4000, pixelHeight: 3000),
                BurstFrame(id: "bf2", filename: "2.JPG", uti: "public.jpeg", creationDate: nil, bytes: 10_000_000, pixelWidth: 4000, pixelHeight: 3000),
                BurstFrame(id: "bf3", filename: "3.JPG", uti: "public.jpeg", creationDate: nil, bytes: 10_000_000, pixelWidth: 4000, pixelHeight: 3000)
            ]
        )

        let plan = FilterSortEngine.buildExecutionPlan(
            items: [shared, slomo, normalVid],
            decisions: [
                "shared-1": .downscale,
                "vid-slomo": .transcodeVideo,
                "vid-ok": .transcodeVideo
            ],
            options: ActionExecutionOptions(dryRun: true, canary: false, allowSharedAssets: false)
        )
        XCTAssertEqual(plan.actions.map(\.id), ["vid-ok"])
        XCTAssertEqual(plan.skippedOutcomes.count, 2)

        // Canary on burst .delete MUST cap to exactly 1 frame
        let burstCanary = FilterSortEngine.buildExecutionPlan(
            items: [burst],
            decisions: ["burst-del": .delete],
            options: ActionExecutionOptions(dryRun: true, canary: true)
        )
        XCTAssertEqual(burstCanary.actions.count, 1)
        XCTAssertEqual(burstCanary.actions[0].targetBurstFrameIds.count, 1)

        // Album filter & breakdown
        var c = FilterCriteria()
        c.category = .largePhotos
        c.albumFilter = "Trip 2026"
        let filtered = FilterSortEngine.filterAndSort(items: [shared], decisions: [:], criteria: c, preset: DownscalePreset())
        XCTAssertEqual(filtered.map(\.id), ["shared-1"])
        let bd = FilterSortEngine.computeBreakdowns(items: [shared])
        XCTAssertEqual(bd.byAlbum.first?.label, "Trip 2026")
    }
}
