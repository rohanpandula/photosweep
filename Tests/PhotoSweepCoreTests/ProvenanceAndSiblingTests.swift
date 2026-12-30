import CoreGraphics
import Foundation
import ImageIO
@testable import PhotoSweepCore
import UniformTypeIdentifiers
import XCTest

final class ProvenanceAndSiblingTests: XCTestCase {
    private func makeTestImage(width: Int, height: Int, bitsPerComponent: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bytesPerPixel = (bitsPerComponent / 8) * 4
        let bytesPerRow = width * bytesPerPixel
        let bitmapInfo: UInt32
        if bitsPerComponent == 16 {
            bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        } else {
            bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        }
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        ctx.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    func testReadsUncompressed16BitTIFFProvenanceAndSizeExplanation() throws {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent("prov_test_\(UUID().uuidString).tif")
        defer { try? fm.removeItem(at: url) }

        let img = makeTestImage(width: 64, height: 48, bitsPerComponent: 16)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)!
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFCompression: 1,
                kCGImagePropertyTIFFSoftware: "Adobe Photoshop Lightroom Classic 16.0.1 (Macintosh)"
            ]
        ]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let prov = try XCTUnwrap(ImageProvenanceReader.read(from: url, sourceLabel: "NAS"))
        XCTAssertEqual(prov.bitDepth, 16)
        XCTAssertEqual(prov.colorModel, "RGB")
        XCTAssertEqual(prov.compression, "Uncompressed")
        XCTAssertEqual(prov.shortSoftware, "Lightroom Classic 16.0.1")
        XCTAssertEqual(prov.source, "NAS")
        XCTAssertEqual(prov.summaryBadges, ["16-bit RGB", "Uncompressed", "Lightroom Classic 16.0.1"])

        let explain = try XCTUnwrap(prov.sizeExplanation(width: 9504, height: 6336, bytes: 361_346_406))
        XCTAssertTrue(explain.contains("9504 × 6336 × 16-bit RGB uncompressed"))

        // Disagreeing measured byte size must suppress misleading explanation
        XCTAssertNil(prov.sizeExplanation(width: 14200, height: 9400, bytes: 400_000_000))

        // Packed 1-bit grayscale calculates 1 bit/pixel instead of 1 byte/pixel
        let mono = ImageProvenance(bitDepth: 1, colorModel: "Gray", compression: "Uncompressed")
        XCTAssertEqual(mono.sizeExplanation(width: 8000, height: 6000, bytes: 6_000_000), "8000 × 6000 × 1-bit Gray uncompressed ≈ 6.0 MB")

        // Preserve Photoshop name when software is not Lightroom
        let ps = ImageProvenance(bitDepth: 16, colorModel: "RGB", compression: "LZW", software: "Adobe Photoshop 25.0 (Macintosh)")
        XCTAssertEqual(ps.shortSoftware, "Adobe Photoshop 25.0")
    }

    func testJPEGNeverLabeledUncompressed() throws {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent("prov_test_\(UUID().uuidString).jpg")
        defer { try? fm.removeItem(at: url) }

        let img = makeTestImage(width: 64, height: 48, bitsPerComponent: 8)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let prov = try XCTUnwrap(ImageProvenanceReader.read(from: url, sourceLabel: "Local Photos"))
        XCTAssertEqual(prov.bitDepth, 8)
        XCTAssertNil(prov.compression)
        XCTAssertNil(prov.sizeExplanation(width: 64, height: 48, bytes: 4000))
    }

    func testSiblingMatchingAllowsCropDiffAndRejectsRolloverYearsAndScreenshots() {
        let baseDate = Date(timeIntervalSince1970: 1_797_115_423)
        let candidates = [
            // Self — must be excluded
            ImageIndexEntry(id: "self-tif", filename: "SYN0042.tif", uti: "public.tiff", creationDate: baseDate, pixelWidth: 9504, pixelHeight: 6336),
            // Cropped JPEG sibling with same capture timestamp — MUST match
            ImageIndexEntry(id: "sib-jpg", filename: "SYN0042.JPG", uti: "public.jpeg", creationDate: baseDate.addingTimeInterval(2), pixelWidth: 5000, pixelHeight: 4000, hasUserAdjustments: true),
            // Derived export within ±5s — MUST match
            ImageIndexEntry(id: "sib-edit", filename: "SYN0042-Edit.JPG", uti: "public.jpeg", creationDate: baseDate.addingTimeInterval(3), pixelWidth: 9504, pixelHeight: 6336),
            // Derived export outside ±5s — MUST NOT match
            ImageIndexEntry(id: "old-edit", filename: "SYN0042-Edit2.JPG", uti: "public.jpeg", creationDate: baseDate.addingTimeInterval(30), pixelWidth: 9504, pixelHeight: 6336),
            // Rollover from prior years — MUST NOT match
            ImageIndexEntry(id: "year-2016", filename: "SYN0042.JPG", uti: "public.jpeg", creationDate: baseDate.addingTimeInterval(-365 * 86400 * 10), pixelWidth: 6000, pixelHeight: 4000),
            ImageIndexEntry(id: "year-2023", filename: "SYN0042.JPG", uti: "public.jpeg", creationDate: baseDate.addingTimeInterval(-365 * 86400 * 3), pixelWidth: 6000, pixelHeight: 4000),
            // Screenshot — MUST NOT match
            ImageIndexEntry(id: "shot", filename: "SYN0042.PNG", uti: "public.png", creationDate: baseDate, pixelWidth: 1170, pixelHeight: 2532, isScreenshot: true),
            // Nil date — MUST NOT match
            ImageIndexEntry(id: "no-date", filename: "SYN0042.JPG", uti: "public.jpeg", creationDate: nil, pixelWidth: 6000, pixelHeight: 4000)
        ]

        let idx = PairingEngine.SiblingIndex(entries: candidates)
        let matches = idx.matches(forId: "self-tif", filename: "SYN0042.tif", creationDate: baseDate)
        XCTAssertEqual(matches.map(\.entry.id), ["sib-jpg", "sib-edit"])
        XCTAssertEqual(matches.map(\.reason), ["same_stem_time", "derived_export"])
    }

    func testSiblingComparisonNotes() {
        let base = MediaItem(
            id: "tif",
            category: .largePhotos,
            primaryAssetId: "tif",
            filename: "SYN0042.tif",
            uti: "public.tiff",
            pixelWidth: 9504,
            pixelHeight: 6336,
            totalBytes: 361_000_000
        )

        let cropped = SiblingAssetRef(id: "c", filename: "SYN0042.JPG", uti: "public.jpeg", bytes: 4_800_000, pixelWidth: 5000, pixelHeight: 4000, matchReason: "same_stem_time")
        XCTAssertTrue(PairingEngine.siblingComparisonNote(primary: base, sibling: cropped).hasPrefix("Different crop & resolution"))

        let resized = SiblingAssetRef(id: "r", filename: "SYN0042.JPG", uti: "public.jpeg", bytes: 4_800_000, pixelWidth: 6000, pixelHeight: 4000, matchReason: "same_stem_time")
        XCTAssertTrue(PairingEngine.siblingComparisonNote(primary: base, sibling: resized).hasPrefix("Different resolution"))

        let edited = SiblingAssetRef(id: "e", filename: "SYN0042.JPG", uti: "public.jpeg", bytes: 20_000_000, pixelWidth: 9504, pixelHeight: 6336, hasUserAdjustments: true, matchReason: "same_stem_time")
        XCTAssertEqual(PairingEngine.siblingComparisonNote(primary: base, sibling: edited), "Edit state differs — compare before deleting.")

        let same = SiblingAssetRef(id: "s", filename: "SYN0042.JPG", uti: "public.jpeg", bytes: 20_000_000, pixelWidth: 9504, pixelHeight: 6336, matchReason: "same_stem_time")
        XCTAssertEqual(PairingEngine.siblingComparisonNote(primary: base, sibling: same), "Same stem & capture time — compare before deleting.")

        let derived = SiblingAssetRef(id: "d", filename: "SYN0042-Edit.JPG", uti: "public.jpeg", bytes: 20_000_000, pixelWidth: 9504, pixelHeight: 6336, creationDate: Date(timeIntervalSince1970: 1_797_115_426), matchReason: "derived_export")
        let baseWithDate = MediaItem(id: "tif2", category: .largePhotos, primaryAssetId: "tif2", filename: "SYN0042.tif", uti: "public.tiff", creationDate: Date(timeIntervalSince1970: 1_797_115_423), pixelWidth: 9504, pixelHeight: 6336, totalBytes: 361_000_000)
        XCTAssertEqual(PairingEngine.siblingComparisonNote(primary: baseWithDate, sibling: derived), "Derived export match (3s apart) — compare before deleting.")

        let offsetStem = SiblingAssetRef(id: "o", filename: "SYN0042.JPG", uti: "public.jpeg", bytes: 20_000_000, pixelWidth: 9504, pixelHeight: 6336, creationDate: Date(timeIntervalSince1970: 1_797_115_428), matchReason: "same_stem_time")
        XCTAssertEqual(PairingEngine.siblingComparisonNote(primary: baseWithDate, sibling: offsetStem), "Same stem (5s apart) — compare before deleting.")
    }

    func testTimeIndexedSiblingLookupStaysFastWithCommonPrefixes() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var entries: [ImageIndexEntry] = []
        entries.reserveCapacity(10_000)
        for i in 0..<10_000 {
            entries.append(ImageIndexEntry(
                id: "img-\(i)",
                filename: String(format: "IMG_%04d.HEIC", i % 10_000),
                uti: "public.heic",
                creationDate: start.addingTimeInterval(Double(i) * 600.0),
                pixelWidth: 4032,
                pixelHeight: 3024
            ))
        }
        let idx = PairingEngine.SiblingIndex(entries: entries)
        let t0 = Date()
        for q in 0..<200 {
            let res = idx.matches(forId: "target-\(q)", filename: "IMG_9999.TIF", creationDate: start.addingTimeInterval(Double(q) * 600.0 + 10.0))
            XCTAssertTrue(res.isEmpty)
        }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.25)
    }

    func testLegacyMediaItemDecodesWithoutProvenanceOrSiblings() throws {
        let item = MediaItem(
            id: "legacy",
            category: .largePhotos,
            primaryAssetId: "legacy",
            filename: "OLD.TIF",
            uti: "public.tiff",
            pixelWidth: 4000,
            pixelHeight: 3000,
            totalBytes: 72_000_000
        )
        let data = try JSONEncoder().encode(item)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "provenance")
        obj.removeValue(forKey: "siblingVersions")
        let legacyData = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONDecoder().decode(MediaItem.self, from: legacyData)
        XCTAssertNil(decoded.provenance)
        XCTAssertNil(decoded.siblingVersions)
        XCTAssertTrue(decoded.relatedVersions.isEmpty)
    }
}
