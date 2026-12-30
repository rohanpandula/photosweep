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
        var fMap: [String: CullDecision] = [:]
        for f in nb.burstFrames {
            fMap[f.id] = f.isSuggestedKeep ? .keep : .delete
        }
        let summary = FilterSortEngine.summarizeQueue(
            items: mock.items,
            decisions: [:],
            frameDecisions: [nb.id: fMap],
            preset: DownscalePreset()
        )
        XCTAssertEqual(summary.burstFrameDeleteCount, nb.burstFrames.count - 2)
        XCTAssertGreaterThan(summary.estimatedBytesReclaimed, 0)

        let plan = FilterSortEngine.buildExecutionPlan(
            items: mock.items,
            decisions: [:],
            frameDecisions: [nb.id: fMap],
            options: ActionExecutionOptions(dryRun: true, canary: true)
        )
        XCTAssertEqual(plan.actions.count, 1)
        XCTAssertEqual(plan.actions[0].targetBurstFrameIds.count, 1)
    }
}
