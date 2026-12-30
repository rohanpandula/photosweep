import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum DownscaleError: Error, LocalizedError, Sendable {
    case unreadableSource
    case cannotDecodeImage
    case cannotCreateDestination
    case finalizeFailed
    case outputVerificationFailed
    case animatedMultiFrameUnsupported
    case alreadyCompact(sourceBytes: Int64, outputBytes: Int64)

    public var errorDescription: String? {
        switch self {
        case .unreadableSource: return "Could not open source image file."
        case .cannotDecodeImage: return "Could not decode image pixels."
        case .cannotCreateDestination: return "Could not create output image destination."
        case .finalizeFailed: return "Failed while encoding output image."
        case .outputVerificationFailed: return "Encoded output failed integrity verification."
        case .animatedMultiFrameUnsupported: return "Animated or multi-frame image is protected from flattening."
        case .alreadyCompact(let src, let out):
            return "Output (\(ByteFmt.string(out))) was not meaningfully smaller than source (\(ByteFmt.string(src)))."
        }
    }
}

public struct DownscaleResult: Sendable {
    public let outputURL: URL
    public let sourceBytes: Int64
    public let outputBytes: Int64
    public let outputWidth: Int
    public let outputHeight: Int
    public let savedBytes: Int64

    public init(
        outputURL: URL,
        sourceBytes: Int64,
        outputBytes: Int64,
        outputWidth: Int,
        outputHeight: Int
    ) {
        self.outputURL = outputURL
        self.sourceBytes = sourceBytes
        self.outputBytes = outputBytes
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.savedBytes = max(Int64(0), sourceBytes - outputBytes)
    }
}

public enum Downscaler {
    /// Safely downscales and/or re-encodes an image using `ImageIO`, preserving EXIF, TIFF,
    /// GPS, IPTC, and color profile while fixing portrait EXIF orientation to prevent double-rotation.
    public static func downscaleImage(
        sourceURL: URL,
        destURL: URL,
        preset: DownscalePreset,
        requireMinSavingsRatio: Double = 0.10,
        minValidOutputBytes: Int64 = 4096
    ) throws -> DownscaleResult {
        let fm = FileManager.default
        guard let srcAttrs = try? fm.attributesOfItem(atPath: sourceURL.path),
              let sourceBytes = (srcAttrs[.size] as? NSNumber)?.int64Value,
              sourceBytes > 0
        else {
            throw DownscaleError.unreadableSource
        }

        let srcOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, srcOptions as CFDictionary),
              let rawProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else {
            throw DownscaleError.unreadableSource
        }
        guard CGImageSourceGetCount(source) == 1 else {
            throw DownscaleError.animatedMultiFrameUnsupported
        }

        let srcWidth = (rawProps[kCGImagePropertyPixelWidth as String] as? Int) ?? 0
        let srcHeight = (rawProps[kCGImagePropertyPixelHeight as String] as? Int) ?? 0
        let srcLongEdge = max(srcWidth, srcHeight)

        let shouldResize: Bool
        if let maxEdge = preset.maxLongEdge, maxEdge > 0, srcLongEdge > maxEdge {
            shouldResize = true
        } else {
            shouldResize = false
        }

        let cgImage: CGImage
        if shouldResize, let maxEdge = preset.maxLongEdge {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxEdge,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
                throw DownscaleError.cannotDecodeImage
            }
            cgImage = thumb
        } else {
            guard let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw DownscaleError.cannotDecodeImage
            }
            cgImage = full
        }

        var outProps = rawProps
        outProps[kCGImagePropertyPixelWidth as String] = cgImage.width
        outProps[kCGImagePropertyPixelHeight as String] = cgImage.height

        if shouldResize {
            // CreateThumbnailWithTransform already baked rotation into the pixel buffer.
            // Normalize both top-level and TIFF orientation to 1 so viewers never double-rotate!
            outProps[kCGImagePropertyOrientation as String] = 1
            if var tiff = outProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                tiff[kCGImagePropertyTIFFOrientation as String] = 1
                outProps[kCGImagePropertyTIFFDictionary as String] = tiff
            }
        }

        if var exif = outProps[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = cgImage.width
            exif[kCGImagePropertyExifPixelYDimension as String] = cgImage.height
            outProps[kCGImagePropertyExifDictionary as String] = exif
        }

        let clampedQuality = min(1.0, max(0.3, preset.quality))
        outProps[kCGImageDestinationLossyCompressionQuality as String] = clampedQuality

        let targetType: UTType = (preset.format == .heic) ? .heic : .jpeg
        if fm.fileExists(atPath: destURL.path) {
            try? fm.removeItem(at: destURL)
        }
        guard let dest = CGImageDestinationCreateWithURL(destURL as CFURL, targetType.identifier as CFString, 1, nil) else {
            throw DownscaleError.cannotCreateDestination
        }

        CGImageDestinationAddImage(dest, cgImage, outProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: destURL)
            throw DownscaleError.finalizeFailed
        }

        // Verify output integrity
        guard let outAttrs = try? fm.attributesOfItem(atPath: destURL.path),
              let outBytes = (outAttrs[.size] as? NSNumber)?.int64Value,
              outBytes >= minValidOutputBytes,
              let verifySrc = CGImageSourceCreateWithURL(destURL as CFURL, nil),
              let verifyProps = CGImageSourceCopyPropertiesAtIndex(verifySrc, 0, nil) as? [String: Any],
              let vw = verifyProps[kCGImagePropertyPixelWidth as String] as? Int,
              let vh = verifyProps[kCGImagePropertyPixelHeight as String] as? Int,
              vw > 0, vh > 0
        else {
            try? fm.removeItem(at: destURL)
            throw DownscaleError.outputVerificationFailed
        }

        // Enforce meaningful savings so we never wastefully replace an already-compact image
        if requireMinSavingsRatio > 0 {
            let maxAllowedBytes = Int64(Double(sourceBytes) * (1.0 - requireMinSavingsRatio))
            if outBytes >= maxAllowedBytes {
                try? fm.removeItem(at: destURL)
                throw DownscaleError.alreadyCompact(sourceBytes: sourceBytes, outputBytes: outBytes)
            }
        }

        return DownscaleResult(
            outputURL: destURL,
            sourceBytes: sourceBytes,
            outputBytes: outBytes,
            outputWidth: vw,
            outputHeight: vh
        )
    }

    /// Develops a standalone RAW file (ProRAW DNG, Sony ARW, Fuji RAF, Nikon NEF, etc.)
    /// via Apple's native `CIRAWFilter` pipeline (or optional fallback `CGImage`), preserving
    /// full EXIF/TIFF/GPS/IPTC metadata, normalizing upright orientation to `1`, and verifying savings.
    public static func convertRawToImage(
        sourceURL: URL,
        destURL: URL,
        preset: DownscalePreset,
        fallbackCGImage: CGImage? = nil,
        requireMinSavingsRatio: Double = 0.10,
        minValidOutputBytes: Int64 = 4096
    ) throws -> DownscaleResult {
        let fm = FileManager.default
        guard let srcAttrs = try? fm.attributesOfItem(atPath: sourceURL.path),
              let sourceBytes = (srcAttrs[.size] as? NSNumber)?.int64Value,
              sourceBytes > 0
        else {
            throw DownscaleError.unreadableSource
        }

        var rawProps: [String: Any] = [:]
        if let src = CGImageSourceCreateWithURL(sourceURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            rawProps = props
        }

        let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var developedCG: CGImage?

        if let rawFilter = CIRAWFilter(imageURL: sourceURL) {
            if rawProps.isEmpty, let fProps = rawFilter.properties as? [String: Any] {
                rawProps = fProps
            }
            let nativeLong = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
            if let maxEdge = preset.maxLongEdge, maxEdge > 0, nativeLong > CGFloat(maxEdge) {
                rawFilter.scaleFactor = Float(min(1.0, CGFloat(maxEdge) / nativeLong))
            } else {
                rawFilter.scaleFactor = 1.0
            }
            if let ciOut = rawFilter.outputImage {
                let ciCtx = CIContext(options: [.workingColorSpace: displayP3])
                // Prefer 16-bit RGBA for HEIC/ProRAW wide-gamut tone preservation; fall back to RGBA8
                if preset.format == .heic,
                   let cg16 = ciCtx.createCGImage(ciOut, from: ciOut.extent, format: .RGBA16, colorSpace: displayP3) {
                    developedCG = cg16
                } else {
                    developedCG = ciCtx.createCGImage(ciOut, from: ciOut.extent, format: .RGBA8, colorSpace: displayP3)
                }
            }
        }

        if developedCG == nil, let fb = fallbackCGImage {
            developedCG = scaleIfNeeded(fb, maxLongEdge: preset.maxLongEdge, colorSpace: displayP3)
        }

        guard let cgImage = developedCG else {
            throw DownscaleError.cannotDecodeImage
        }

        var outProps = rawProps
        outProps[kCGImagePropertyPixelWidth as String] = cgImage.width
        outProps[kCGImagePropertyPixelHeight as String] = cgImage.height
        // CIRAWFilter and PHImageManager both return upright pixels — normalize orientation to 1.
        outProps[kCGImagePropertyOrientation as String] = 1
        if var tiff = outProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            outProps[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if var exif = outProps[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = cgImage.width
            exif[kCGImagePropertyExifPixelYDimension as String] = cgImage.height
            outProps[kCGImagePropertyExifDictionary as String] = exif
        }

        let clampedQuality = min(1.0, max(0.3, preset.quality))
        outProps[kCGImageDestinationLossyCompressionQuality as String] = clampedQuality

        let targetType: UTType = (preset.format == .heic) ? .heic : .jpeg
        if fm.fileExists(atPath: destURL.path) {
            try? fm.removeItem(at: destURL)
        }
        guard let dest = CGImageDestinationCreateWithURL(destURL as CFURL, targetType.identifier as CFString, 1, nil) else {
            throw DownscaleError.cannotCreateDestination
        }

        CGImageDestinationAddImage(dest, cgImage, outProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: destURL)
            throw DownscaleError.finalizeFailed
        }

        guard let outAttrs = try? fm.attributesOfItem(atPath: destURL.path),
              let outBytes = (outAttrs[.size] as? NSNumber)?.int64Value,
              outBytes >= minValidOutputBytes,
              let verifySrc = CGImageSourceCreateWithURL(destURL as CFURL, nil),
              let verifyProps = CGImageSourceCopyPropertiesAtIndex(verifySrc, 0, nil) as? [String: Any],
              let vw = verifyProps[kCGImagePropertyPixelWidth as String] as? Int,
              let vh = verifyProps[kCGImagePropertyPixelHeight as String] as? Int,
              vw > 0, vh > 0
        else {
            try? fm.removeItem(at: destURL)
            throw DownscaleError.outputVerificationFailed
        }

        if requireMinSavingsRatio > 0 {
            let maxAllowedBytes = Int64(Double(sourceBytes) * (1.0 - requireMinSavingsRatio))
            if outBytes >= maxAllowedBytes {
                try? fm.removeItem(at: destURL)
                throw DownscaleError.alreadyCompact(sourceBytes: sourceBytes, outputBytes: outBytes)
            }
        }

        return DownscaleResult(
            outputURL: destURL,
            sourceBytes: sourceBytes,
            outputBytes: outBytes,
            outputWidth: vw,
            outputHeight: vh
        )
    }

    private static func scaleIfNeeded(_ image: CGImage, maxLongEdge: Int?, colorSpace: CGColorSpace) -> CGImage {
        guard let maxEdge = maxLongEdge, maxEdge > 0 else { return image }
        let longEdge = max(image.width, image.height)
        guard longEdge > maxEdge else { return image }
        let scale = CGFloat(maxEdge) / CGFloat(longEdge)
        let targetW = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let targetH = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? image
    }

    /// Verification check performing both container inspection AND a real pixel decode
    /// so truncated or corrupted files can never pass before deleting originals.
    public static func verifyImageFile(at url: URL, minBytes: Int64 = 1024) -> (width: Int, height: Int, bytes: Int64)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = (attrs[.size] as? NSNumber)?.int64Value,
              bytes >= minBytes,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let w = props[kCGImagePropertyPixelWidth as String] as? Int,
              let h = props[kCGImagePropertyPixelHeight as String] as? Int,
              w > 0, h > 0
        else {
            return nil
        }
        let decodeOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(src, 0, decodeOpts as CFDictionary),
              decoded.width > 0, decoded.height > 0
        else {
            return nil
        }
        return (w, h, bytes)
    }
}
