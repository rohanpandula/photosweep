import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ImageProvenance: Codable, Hashable, Sendable {
    public let bitDepth: Int?
    public let colorModel: String?
    public let hasAlpha: Bool
    public let compression: String?
    public let software: String?
    public let colorProfile: String?
    public let source: String?

    public init(
        bitDepth: Int? = nil,
        colorModel: String? = nil,
        hasAlpha: Bool = false,
        compression: String? = nil,
        software: String? = nil,
        colorProfile: String? = nil,
        source: String? = nil
    ) {
        self.bitDepth = bitDepth
        self.colorModel = colorModel
        self.hasAlpha = hasAlpha
        self.compression = compression
        self.software = software
        self.colorProfile = colorProfile
        self.source = source
    }

    public var shortSoftware: String? {
        guard let software else { return nil }
        var cleaned = software.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("Adobe Photoshop Lightroom") {
            cleaned = String(cleaned.dropFirst("Adobe Photoshop ".count))
        }
        for suffix in [" (Macintosh)", " (Windows)"] {
            if cleaned.hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count))
            }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    public var channelSummary: String? {
        guard let bitDepth, bitDepth > 0 else { return nil }
        if let model = colorModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            return "\(bitDepth)-bit \(model)\(hasAlpha ? "A" : "")"
        }
        return "\(bitDepth)-bit"
    }

    public var summaryBadges: [String] {
        [channelSummary, compression, shortSoftware].compactMap { $0 }
    }

    public func sizeExplanation(width: Int, height: Int, bytes: Int64) -> String? {
        guard compression == "Uncompressed", let depth = bitDepth, depth > 0, width > 0, height > 0 else {
            return nil
        }
        let model = colorModel ?? "RGB"
        let baseChannels: Int
        switch model {
        case "Gray": baseChannels = 1
        case "CMYK": baseChannels = 4
        default: baseChannels = 3
        }
        let channels = baseChannels + (hasAlpha ? 1 : 0)
        // Compute packed pixel payload (supports 1-bit grayscale as well as 8/16-bit RGB/RGBA/CMYK).
        let bits = Int64(width) * Int64(height) * Int64(depth) * Int64(channels)
        let rawBytes = (bits + 7) / 8
        if bytes > 0 {
            let ratio = Double(rawBytes) / Double(bytes)
            if ratio < 0.5 || ratio > 1.5 {
                return nil
            }
        }
        let label = "\(model)\(hasAlpha ? "A" : "")"
        return "\(width) × \(height) × \(depth)-bit \(label) uncompressed ≈ \(ByteFmt.compact(rawBytes))"
    }
}

public struct SiblingAssetRef: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let filename: String
    public let fileExtension: String
    public let uti: String
    public let bytes: Int64
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let creationDate: Date?
    public let hasUserAdjustments: Bool
    public let isFavorite: Bool
    public let nasBackupPath: String?
    public let matchReason: String

    public var megapixels: Double {
        (Double(pixelWidth) * Double(pixelHeight)) / 1_000_000.0
    }

    public init(
        id: String,
        filename: String,
        fileExtension: String? = nil,
        uti: String,
        bytes: Int64,
        pixelWidth: Int,
        pixelHeight: Int,
        creationDate: Date? = nil,
        hasUserAdjustments: Bool = false,
        isFavorite: Bool = false,
        nasBackupPath: String? = nil,
        matchReason: String
    ) {
        self.id = id
        self.filename = filename
        let ext = fileExtension ?? (filename as NSString).pathExtension.uppercased()
        self.fileExtension = ext.isEmpty ? "BIN" : ext.uppercased()
        self.uti = uti
        self.bytes = bytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.creationDate = creationDate
        self.hasUserAdjustments = hasUserAdjustments
        self.isFavorite = isFavorite
        self.nasBackupPath = nasBackupPath
        self.matchReason = matchReason
    }
}

public enum ImageProvenanceReader {
    public static func read(from url: URL, sourceLabel: String = "NAS") -> ImageProvenance? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let uti = CGImageSourceGetType(src) as String?
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return nil
        }
        return parse(properties: props, utiHint: uti, sourceLabel: sourceLabel)
    }

    public static func read(from data: Data, sourceLabel: String = "Local Photos") -> ImageProvenance? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let uti = CGImageSourceGetType(src) as String?
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return nil
        }
        return parse(properties: props, utiHint: uti, sourceLabel: sourceLabel)
    }

    internal static func parse(
        properties: [CFString: Any],
        utiHint: String?,
        sourceLabel: String
    ) -> ImageProvenance? {
        let bitDepth = (properties[kCGImagePropertyDepth] as? NSNumber)?.intValue
        let colorModel = properties[kCGImagePropertyColorModel] as? String
        let hasAlpha = (properties[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue ?? false
        let colorProfile = (properties[kCGImagePropertyProfileName] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanProfile = (colorProfile?.isEmpty == false) ? colorProfile : nil

        let tiffDict = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let pngDict = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        let exifAux = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]

        var software = (tiffDict?[kCGImagePropertyTIFFSoftware] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if software == nil || software?.isEmpty == true {
            software = (pngDict?[kCGImagePropertyPNGSoftware] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if software == nil || software?.isEmpty == true {
            software = (exifAux?[kCGImagePropertyExifAuxFirmware] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cleanSoftware = (software?.isEmpty == false) ? software : nil

        let utType = utiHint.flatMap { UTType($0) }
        let isJPEG = utType?.conforms(to: .jpeg) == true
        let isHEIFOrHEIC = utType?.conforms(to: .heic) == true || utType?.conforms(to: .heif) == true
        let isPNG = utType?.conforms(to: .png) == true
        let isTIFF = utType?.conforms(to: .tiff) == true

        var compression: String? = nil
        if !isJPEG && !isHEIFOrHEIC && !isPNG,
           let code = (tiffDict?[kCGImagePropertyTIFFCompression] as? NSNumber)?.intValue,
           isTIFF || utType == nil {
            switch code {
            case 1: compression = "Uncompressed"
            case 2: compression = "CCITT RLE"
            case 5: compression = "LZW"
            case 6, 7: compression = "JPEG"
            case 8, 32946: compression = "ZIP"
            case 32773: compression = "PackBits"
            case 34712: compression = "JPEG 2000"
            default: compression = nil
            }
        }

        if bitDepth == nil && compression == nil && cleanSoftware == nil && cleanProfile == nil {
            return nil
        }

        return ImageProvenance(
            bitDepth: bitDepth,
            colorModel: colorModel,
            hasAlpha: hasAlpha,
            compression: compression,
            software: cleanSoftware,
            colorProfile: cleanProfile,
            source: sourceLabel
        )
    }
}
