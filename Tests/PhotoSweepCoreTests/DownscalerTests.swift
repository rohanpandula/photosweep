import CoreGraphics
import Foundation
import ImageIO
@testable import PhotoSweepCore
import UniformTypeIdentifiers
import XCTest

final class DownscalerTests: XCTestCase {
    private func makeTestImage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Paint varied gradients & bars so compression ratios are realistic
        for y in stride(from: 0, to: height, by: 48) {
            for x in stride(from: 0, to: width, by: 48) {
                let r = CGFloat((x * 13 + y * 7) % 255) / 255.0
                let g = CGFloat((x * 5 + y * 19) % 255) / 255.0
                let b = CGFloat((x * 17 + y * 3) % 255) / 255.0
                ctx.setFillColor(CGColor(colorSpace: cs, components: [r, g, b, 1.0])!)
                ctx.fill(CGRect(x: x, y: y, width: 48, height: 48))
            }
        }
        return ctx.makeImage()!
    }

    func testDownscaleRotatedExifPreservesMetadataAndNormalizesOrientation() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("photosweep_ds_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // Create oversized TIFF (3600x2400) with Orientation=6 (portrait rotated 90° CW), EXIF & GPS
        let srcURL = dir.appendingPathComponent("source.tif")
        let cg = makeTestImage(width: 3600, height: 2400)
        guard let dest = CGImageDestinationCreateWithURL(srcURL as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
            return XCTFail("Failed TIFF dest")
        }
        let props: [String: Any] = [
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Sony",
                kCGImagePropertyTIFFModel as String: "ILCE-7CR",
                kCGImagePropertyTIFFOrientation as String: 6
            ],
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2026:11:18 07:42:11"
            ],
            kCGImagePropertyGPSDictionary as String: [
                kCGImagePropertyGPSLatitude as String: 35.0116,
                kCGImagePropertyGPSLatitudeRef as String: "N",
                kCGImagePropertyGPSLongitude as String: 135.7681,
                kCGImagePropertyGPSLongitudeRef as String: "E"
            ]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let outURL = dir.appendingPathComponent("out.heic")
        let preset = DownscalePreset(maxLongEdge: 2048, format: .heic, quality: 0.85)
        let res = try Downscaler.downscaleImage(sourceURL: srcURL, destURL: outURL, preset: preset, requireMinSavingsRatio: 0.10)

        XCTAssertLessThan(res.outputBytes, res.sourceBytes / 2)
        // Because Orientation=6 was rotated into pixels, output MUST be upright portrait (h > w) with long edge 2048!
        XCTAssertEqual(max(res.outputWidth, res.outputHeight), 2048)
        XCTAssertGreaterThan(res.outputHeight, res.outputWidth)

        let outSrc = CGImageSourceCreateWithURL(outURL as CFURL, nil)!
        let outProps = CGImageSourceCopyPropertiesAtIndex(outSrc, 0, nil) as! [String: Any]
        let topOrient = outProps[kCGImagePropertyOrientation as String] as? Int ?? 1
        XCTAssertEqual(topOrient, 1)

        let tiff = outProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFMake as String] as? String, "Sony")
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFModel as String] as? String, "ILCE-7CR")
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFOrientation as String] as? Int ?? 1, 1)

        let exif = outProps[kCGImagePropertyExifDictionary as String] as? [String: Any]
        XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2026:11:18 07:42:11")

        let gps = outProps[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        XCTAssertEqual(gps?[kCGImagePropertyGPSLatitude as String] as? Double ?? 0, 35.0116, accuracy: 0.001)
        XCTAssertEqual(gps?[kCGImagePropertyGPSLongitude as String] as? Double ?? 0, 135.7681, accuracy: 0.001)
    }

    func testAlreadyCompactImageThrows() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("photosweep_compact_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("tiny.jpg")
        let cg = makeTestImage(width: 640, height: 480)
        let dest = CGImageDestinationCreateWithURL(srcURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality as String: 0.5] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let outURL = dir.appendingPathComponent("reencoded.jpg")
        let preset = DownscalePreset(maxLongEdge: nil, format: .jpeg, quality: 0.95)
        XCTAssertThrowsError(try Downscaler.downscaleImage(sourceURL: srcURL, destURL: outURL, preset: preset, requireMinSavingsRatio: 0.10))
        XCTAssertFalse(fm.fileExists(atPath: outURL.path))
    }

    func testConvertRawFallbackPreservesMetadataAndNormalizesOrientation() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("photosweep_rawconv_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("source_raw_meta.tif")
        let cg = makeTestImage(width: 2400, height: 1800)
        let dest = CGImageDestinationCreateWithURL(srcURL as CFURL, UTType.tiff.identifier as CFString, 1, nil)!
        let props: [String: Any] = [
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: "iPhone 17 Pro",
                kCGImagePropertyTIFFOrientation as String: 6
            ],
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2026:10:04 12:11:08"
            ],
            kCGImagePropertyGPSDictionary as String: [
                kCGImagePropertyGPSLatitude as String: 37.7749,
                kCGImagePropertyGPSLatitudeRef as String: "N",
                kCGImagePropertyGPSLongitude as String: 122.4194,
                kCGImagePropertyGPSLongitudeRef as String: "W"
            ]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let outURL = dir.appendingPathComponent("converted.heic")
        let preset = DownscalePreset(maxLongEdge: 2048, format: .heic, quality: 0.85)
        let res = try Downscaler.convertRawToImage(
            sourceURL: srcURL,
            destURL: outURL,
            preset: preset,
            fallbackCGImage: cg,
            requireMinSavingsRatio: 0.10
        )

        XCTAssertLessThan(res.outputBytes, res.sourceBytes / 2)
        XCTAssertEqual(max(res.outputWidth, res.outputHeight), 2048)

        let outSrc = CGImageSourceCreateWithURL(outURL as CFURL, nil)!
        let outProps = CGImageSourceCopyPropertiesAtIndex(outSrc, 0, nil) as! [String: Any]
        XCTAssertEqual(outProps[kCGImagePropertyOrientation as String] as? Int ?? 1, 1)
        let exif = outProps[kCGImagePropertyExifDictionary as String] as? [String: Any]
        XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2026:10:04 12:11:08")
        let gps = outProps[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        XCTAssertEqual(gps?[kCGImagePropertyGPSLatitude as String] as? Double ?? 0, 37.7749, accuracy: 0.001)
    }

    func testVerifyImageFileRejectsCorruptFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps_corrupt_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let badURL = dir.appendingPathComponent("corrupt.jpg")
        try Data(repeating: 0xFF, count: 4096).write(to: badURL)
        XCTAssertNil(Downscaler.verifyImageFile(at: badURL))
    }
}
