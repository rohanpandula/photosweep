import Foundation
@testable import PhotoSweepCore
import XCTest

final class PathAndReceiptTests: XCTestCase {
    func testRejectsPhotosLibraryPaths() {
        let bad1 = URL(fileURLWithPath: "/Users/example/Pictures/Photos Library.photoslibrary/backups")
        let bad2 = URL(fileURLWithPath: "/tmp/Test.PhotosLibrary")
        XCTAssertThrowsError(try PathValidator.validateOutputDirectory(bad1))
        XCTAssertThrowsError(try PathValidator.validateOutputDirectory(bad2))
    }

    func testCollisionSafeDestinationAndSHA256() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("photosweep_path_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        try PathValidator.validateOutputDirectory(dir)
        let first = PathValidator.collisionSafeDestination(in: dir, filename: "clip.mov")
        XCTAssertEqual(first.lastPathComponent, "clip.mov")
        try Data("abc".utf8).write(to: first)

        let second = PathValidator.collisionSafeDestination(in: dir, filename: "clip.mov")
        XCTAssertEqual(second.lastPathComponent, "clip_2.mov")
        try Data("def".utf8).write(to: second)

        let third = PathValidator.collisionSafeDestination(in: dir, filename: "clip.mov")
        XCTAssertEqual(third.lastPathComponent, "clip_3.mov")

        // SHA-256("abc") known test vector
        let hash = try PathValidator.sha256Hex(of: first)
        XCTAssertEqual(hash, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testReceiptStoreRoundTrip() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("photosweep_rcpt_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }

        let store = ReceiptStore(baseDirectory: dir)
        let receipt = ActionReceipt(
            dryRun: true,
            canary: false,
            outcomes: [
                ActionItemOutcome(id: "x1", filename: "A.ARW", action: .stripRaw, status: .simulated, detail: "ok", bytesReclaimed: 1000)
            ]
        )
        try store.saveReceipt(receipt)
        let loaded = store.loadReceipts()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, receipt.id)
        XCTAssertEqual(loaded[0].totalBytesReclaimed, 1000)

        let snap = MockLibraryGenerator.makeSnapshot()
        try store.saveAuditCache(snap)
        let cached = store.loadAuditCache()
        XCTAssertEqual(cached?.items.count, snap.items.count)
    }
}
