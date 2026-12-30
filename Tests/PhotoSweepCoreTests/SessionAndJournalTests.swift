import Foundation
@testable import PhotoSweepCore
import XCTest

final class SessionAndJournalTests: XCTestCase {
    func testSessionSaveLoadAndClear() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps_sess_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SessionStore(baseDirectory: dir)
        let state = CullSessionState(
            decisions: ["a": .keep, "b": .stripRaw, "v1": .transcodeVideo],
            burstKeeperIds: ["burst-1": ["f1", "f4"]],
            selectedCategory: .hugeVideos,
            selectedItemId: "v1",
            selectedBurstFrameId: "f4",
            sortOption: .highestBitrateOrMP,
            downscalePreset: DownscalePreset(maxLongEdge: 3072, format: .heic, quality: 0.85),
            videoTranscodePreset: VideoTranscodePreset(resolutionCap: .cap1080p, requireArchiveBeforeReplace: true),
            executionOptions: ActionExecutionOptions(allowSharedAssets: false, maxBatchSize: 50)
        )
        try store.saveSession(state)

        let loaded = try XCTUnwrap(store.loadSession())
        XCTAssertEqual(loaded.decisions["a"], .keep)
        XCTAssertEqual(loaded.decisions["b"], .stripRaw)
        XCTAssertEqual(loaded.decisions["v1"], .transcodeVideo)
        XCTAssertEqual(loaded.burstKeeperIds["burst-1"], ["f1", "f4"])
        XCTAssertEqual(loaded.selectedCategory, .hugeVideos)
        XCTAssertEqual(loaded.videoTranscodePreset.resolutionCap, .cap1080p)
        XCTAssertEqual(loaded.executionOptions.maxBatchSize, 50)

        store.clearSession()
        XCTAssertNil(store.loadSession())
    }

    func testExecutionJournalLifecycle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps_jrn_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SessionStore(baseDirectory: dir)
        var journal = ExecutionJournal(dryRun: false, canary: false)
        journal.entries["1"] = JournalEntry(actionId: "1", filename: "IMG_1.ARW", decision: .stripRaw, status: .applied)
        journal.entries["2"] = JournalEntry(
            actionId: "2",
            filename: "IMG_2.TIF",
            decision: .downscale,
            status: .replacementCreated,
            originalAssetIds: ["orig-2"],
            replacementAssetId: "repl-2"
        )
        journal.entries["3"] = JournalEntry(actionId: "3", filename: "VID_3.MOV", decision: .archiveAndDelete, status: .exported)
        try store.saveJournal(journal)

        let loaded = try XCTUnwrap(store.loadActiveJournal())
        XCTAssertEqual(loaded.committedCount, 1)
        XCTAssertEqual(loaded.pendingCount, 2)
        XCTAssertTrue(loaded.hasIncompleteWork)
        XCTAssertEqual(loaded.entries["2"]?.replacementAssetId, "repl-2")

        store.clearActiveJournal()
        XCTAssertNil(store.loadActiveJournal())
    }

    func testAvailableDiskBytesAndTempSiblingURL() {
        let tmp = FileManager.default.temporaryDirectory
        let bytes = PathValidator.availableDiskBytes(at: tmp)
        XCTAssertNotNil(bytes)
        XCTAssertGreaterThan(bytes ?? 0, 0)

        let finalURL = tmp.appendingPathComponent("DSC001.ARW")
        let sibling = PathValidator.tempSiblingURL(for: finalURL)
        XCTAssertEqual(sibling.deletingLastPathComponent().path, finalURL.deletingLastPathComponent().path)
        XCTAssertTrue(sibling.lastPathComponent.hasSuffix(".tmp"))
        XCTAssertTrue(sibling.lastPathComponent.hasPrefix(".DSC001.ARW.photosweep."))
    }
}
