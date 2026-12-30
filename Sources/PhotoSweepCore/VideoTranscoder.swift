import AVFoundation
import Foundation

public enum VideoTranscodeError: Error, LocalizedError, Sendable {
    case unreadableSource
    case unsupportedPreset(String)
    case protectedHDRVideo
    case exportFailed(String)
    case verificationFailed(String)
    case alreadyCompact(sourceBytes: Int64, outputBytes: Int64)

    public var errorDescription: String? {
        switch self {
        case .unreadableSource: return "Could not open source video file."
        case .unsupportedPreset(let p): return "AVAssetExportSession does not support preset '\(p)' for this video."
        case .protectedHDRVideo: return "HDR or Dolby Vision video detected; kept original untouched to preserve dynamic range."
        case .exportFailed(let msg): return "HEVC transcode failed: \(msg)"
        case .verificationFailed(let msg): return "Transcoded video failed verification: \(msg)"
        case .alreadyCompact(let src, let out):
            return "HEVC output (\(ByteFmt.string(out))) was not meaningfully smaller than source (\(ByteFmt.string(src)))."
        }
    }
}

public struct VideoTranscodeResult: Sendable {
    public let outputURL: URL
    public let sourceBytes: Int64
    public let outputBytes: Int64
    public let durationSec: Double
    public let outputWidth: Int
    public let outputHeight: Int
    public let savedBytes: Int64

    public init(
        outputURL: URL,
        sourceBytes: Int64,
        outputBytes: Int64,
        durationSec: Double,
        outputWidth: Int,
        outputHeight: Int
    ) {
        self.outputURL = outputURL
        self.sourceBytes = sourceBytes
        self.outputBytes = outputBytes
        self.durationSec = durationSec
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.savedBytes = max(Int64(0), sourceBytes - outputBytes)
    }
}

public enum VideoTranscoder {
    /// Safely transcodes a local video file to HEVC `.mov` using `AVAssetExportSession`,
    /// verifies track playability/dimensions/duration, and enforces minimum savings ratio.
    public static func transcodeToHEVC(
        sourceURL: URL,
        destURL: URL,
        preset: VideoTranscodePreset,
        requireMinSavingsRatio: Double = 0.15
    ) async throws -> VideoTranscodeResult {
        let fm = FileManager.default
        guard let srcAttrs = try? fm.attributesOfItem(atPath: sourceURL.path),
              let sourceBytes = (srcAttrs[.size] as? NSNumber)?.int64Value,
              sourceBytes > 0
        else {
            throw VideoTranscodeError.unreadableSource
        }

        let srcAsset = AVURLAsset(url: sourceURL)
        let srcDuration = try await srcAsset.load(.duration)
        let srcDurSec = max(0, CMTimeGetSeconds(srcDuration))
        guard srcDurSec.isFinite && srcDurSec > 0 else {
            throw VideoTranscodeError.unreadableSource
        }

        // Guard against flattening HDR / Dolby Vision (HLG/PQ) videos during HEVC transcode
        let videoTracks = try await srcAsset.loadTracks(withMediaType: .video)
        if let vt = videoTracks.first {
            let chars = try await vt.load(.mediaCharacteristics)
            if chars.contains(.containsHDRVideo) {
                throw VideoTranscodeError.protectedHDRVideo
            }
        }

        let presetName: String = (preset.resolutionCap == .cap1080p)
            ? AVAssetExportPresetHEVC1920x1080
            : AVAssetExportPresetHEVCHighestQuality

        guard let session = AVAssetExportSession(asset: srcAsset, presetName: presetName) else {
            throw VideoTranscodeError.unsupportedPreset(presetName)
        }
        session.shouldOptimizeForNetworkUse = true

        if fm.fileExists(atPath: destURL.path) {
            try? fm.removeItem(at: destURL)
        }

        if #available(macOS 15, *) {
            do {
                try await session.export(to: destURL, as: .mov)
            } catch {
                try? fm.removeItem(at: destURL)
                throw VideoTranscodeError.exportFailed(error.localizedDescription)
            }
        } else {
            session.outputURL = destURL
            session.outputFileType = .mov
            final class ExportSessionBox: @unchecked Sendable {
                let session: AVAssetExportSession
                init(_ session: AVAssetExportSession) { self.session = session }
            }
            let box = ExportSessionBox(session)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                box.session.exportAsynchronously {
                    switch box.session.status {
                    case .completed:
                        cont.resume(returning: ())
                    case .failed, .cancelled:
                        let msg = box.session.error?.localizedDescription ?? "Export cancelled or failed."
                        cont.resume(throwing: VideoTranscodeError.exportFailed(msg))
                    default:
                        cont.resume(throwing: VideoTranscodeError.exportFailed("Unexpected status \(box.session.status.rawValue)"))
                    }
                }
            }
        }

        guard let outAttrs = try? fm.attributesOfItem(atPath: destURL.path),
              let outBytes = (outAttrs[.size] as? NSNumber)?.int64Value,
              outBytes > 4096
        else {
            try? fm.removeItem(at: destURL)
            throw VideoTranscodeError.verificationFailed("Output file missing or empty.")
        }

        let outAsset = AVURLAsset(url: destURL)
        let outTracks = try await outAsset.loadTracks(withMediaType: .video)
        guard let vTrack = outTracks.first else {
            try? fm.removeItem(at: destURL)
            throw VideoTranscodeError.verificationFailed("Output has no video track.")
        }
        let natural = try await vTrack.load(.naturalSize)
        let outDurSec = CMTimeGetSeconds(try await outAsset.load(.duration))
        guard natural.width > 0, natural.height > 0, outDurSec.isFinite, outDurSec > 0 else {
            try? fm.removeItem(at: destURL)
            throw VideoTranscodeError.verificationFailed("Output dimensions or duration invalid.")
        }
        if srcDurSec > 1.0 && abs(outDurSec - srcDurSec) / srcDurSec > 0.05 {
            try? fm.removeItem(at: destURL)
            throw VideoTranscodeError.verificationFailed("Output duration drifted beyond 5% of source.")
        }

        if requireMinSavingsRatio > 0 {
            let maxAllowed = Int64(Double(sourceBytes) * (1.0 - requireMinSavingsRatio))
            if outBytes >= maxAllowed {
                try? fm.removeItem(at: destURL)
                throw VideoTranscodeError.alreadyCompact(sourceBytes: sourceBytes, outputBytes: outBytes)
            }
        }

        return VideoTranscodeResult(
            outputURL: destURL,
            sourceBytes: sourceBytes,
            outputBytes: outBytes,
            durationSec: outDurSec,
            outputWidth: Int(abs(natural.width).rounded()),
            outputHeight: Int(abs(natural.height).rounded())
        )
    }
}
