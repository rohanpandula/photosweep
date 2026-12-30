import AVFoundation
import CoreVideo
import Foundation
@testable import PhotoSweepCore
import XCTest

final class VideoTranscoderTests: XCTestCase {
    private func makeHighBitrateSampleVideo(url: URL, width: Int = 1280, height: Int = 720, frames: Int = 45) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 25_000_000
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for i in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pbOpt: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pbOpt)
            let pb = pbOpt!
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let rowBytes = CVPixelBufferGetBytesPerRow(pb)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                // Textured motion pattern so H.264 source is genuinely high-bitrate
                var state: UInt32 = UInt32(truncatingIfNeeded: i) &* 747796405 &+ 2891336453
                for y in 0..<height {
                    let row = ptr.advanced(by: y * rowBytes)
                    for x in stride(from: 0, to: width * 4, by: 4) {
                        state = state &* 1664525 &+ 1013904223
                        let r = UInt8((state >> 16) & 0xFF)
                        let g = UInt8((state >> 8) & 0xFF)
                        let b = UInt8(state & 0xFF)
                        row[x] = b
                        row[x + 1] = g
                        row[x + 2] = r
                        row[x + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: Int64(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }
    }

    func testTranscodeVideoProducesSmallerPlayableHEVC() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps_hevc_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("high_bitrate.mov")
        let dstURL = dir.appendingPathComponent("out_hevc.mov")
        try await makeHighBitrateSampleVideo(url: srcURL)

        let res = try await VideoTranscoder.transcodeToHEVC(
            sourceURL: srcURL,
            destURL: dstURL,
            preset: VideoTranscodePreset(resolutionCap: .keep4K, requireArchiveBeforeReplace: false),
            requireMinSavingsRatio: 0.10
        )
        XCTAssertLessThan(res.outputBytes, res.sourceBytes)
        XCTAssertEqual(res.outputWidth, 1280)
        XCTAssertEqual(res.outputHeight, 720)
        XCTAssertGreaterThan(res.savedBytes, 0)
    }
}
