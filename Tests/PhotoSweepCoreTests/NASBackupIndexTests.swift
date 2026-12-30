import Foundation
@testable import PhotoSweepCore
import XCTest

final class NASBackupIndexTests: XCTestCase {
    func testIcloudpdFilenameMatching() {
        XCTAssertTrue(NASBackupIndex.matchesIcloudpdFilename(candidate: "IMG_2197.MOV", targetFilename: "img_2197.mov"))
        XCTAssertTrue(NASBackupIndex.matchesIcloudpdFilename(candidate: "IMG_2197-8358367.MOV", targetFilename: "IMG_2197.MOV"))
        XCTAssertFalse(NASBackupIndex.matchesIcloudpdFilename(candidate: "IMG_2197-Enhanced.JPG", targetFilename: "IMG_2197.JPG"))
        XCTAssertFalse(NASBackupIndex.matchesIcloudpdFilename(candidate: "IMG_2197.JPG", targetFilename: "IMG_2197.DNG"))
    }

    func testFindBackupMatchesSuffixAndTimezoneBoundaryAndRejectsPartial() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("photosweep_nas_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let dayDir = root.appendingPathComponent("2026/11/18", isDirectory: true)
        let nextDayDir = root.appendingPathComponent("2026/11/19", isDirectory: true)
        try fm.createDirectory(at: dayDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: nextDayDir, withIntermediateDirectories: true)

        let payload = Data(repeating: 0xAB, count: 4096)
        let dedupFile = dayDir.appendingPathComponent("IMG_2197-4096.MOV")
        try payload.write(to: dedupFile)

        let partialFile = dayDir.appendingPathComponent("DSC0001.ARW.partial")
        try payload.write(to: partialFile)

        let emptyFile = dayDir.appendingPathComponent("EMPTY.JPG")
        try Data().write(to: emptyFile)

        let tzFile = nextDayDir.appendingPathComponent("DSC0999.ARW")
        try payload.write(to: tzFile)

        let index = NASBackupIndex(rootURL: root)
        XCTAssertTrue(index.isAvailable)

        let cal = Calendar.current
        let nov18 = cal.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 23, minute: 30))!

        XCTAssertEqual(index.findBackup(filename: "IMG_2197.MOV", creationDate: nov18, expectedBytes: 4096)?.lastPathComponent, "IMG_2197-4096.MOV")
        XCTAssertEqual(index.findBackup(filename: "DSC0999.ARW", creationDate: nov18, expectedBytes: 4096)?.lastPathComponent, "DSC0999.ARW")
        XCTAssertNil(index.findBackup(filename: "DSC0001.ARW", creationDate: nov18, expectedBytes: 4096))
        XCTAssertNil(index.findBackup(filename: "EMPTY.JPG", creationDate: nov18, expectedBytes: 0))

        let offline = NASBackupIndex(rootURL: root.appendingPathComponent("does_not_exist"))
        XCTAssertFalse(offline.isAvailable)
        XCTAssertNil(offline.findBackup(filename: "IMG_2197.MOV", creationDate: nov18, expectedBytes: 4096))
    }
}
