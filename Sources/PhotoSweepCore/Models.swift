import Foundation

// MARK: - Formatting Helpers

public enum ByteFmt {
    public static func string(_ bytes: Int64) -> String {
        let clamped = max(Int64(0), bytes)
        let gb = Double(clamped) / 1_000_000_000.0
        if gb >= 100.0 {
            return String(format: "%.0f GB", gb)
        } else if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(clamped) / 1_000_000.0
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(clamped) / 1_000.0
        if kb >= 1.0 {
            return String(format: "%.0f KB", kb)
        }
        return "\(clamped) B"
    }

    public static func compact(_ bytes: Int64) -> String {
        let clamped = max(Int64(0), bytes)
        let tb = Double(clamped) / 1_000_000_000_000.0
        if tb >= 1.0 {
            return String(format: "%.2f TB", tb)
        }
        let gb = Double(clamped) / 1_000_000_000.0
        if gb >= 10.0 {
            return String(format: "%.1f GB", gb)
        } else if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(clamped) / 1_000_000.0
        if mb >= 10.0 {
            return String(format: "%.0f MB", mb)
        } else if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        return "\(clamped / 1_000) KB"
    }

    public static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        let rem = s % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, rem)
        }
        return String(format: "%d:%02d", m, rem)
    }
}

// MARK: - Core Enums

public enum CleanupCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case rawPlusJpeg
    case hugeVideos
    case largePhotos
    case bursts
    case standaloneRaw

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rawPlusJpeg: return "RAW + JPEG"
        case .hugeVideos: return "Huge Videos"
        case .largePhotos: return "Large Photos"
        case .bursts: return "Bursts"
        case .standaloneRaw: return "RAW Only"
        }
    }

    public var systemImage: String {
        switch self {
        case .rawPlusJpeg: return "square.stack.3d.down.right.fill"
        case .hugeVideos: return "video.fill"
        case .largePhotos: return "arrow.down.right.and.arrow.up.left.square.fill"
        case .bursts: return "square.stack.fill"
        case .standaloneRaw: return "camera.aperture"
        }
    }

    public var primaryCullAction: CullDecision {
        switch self {
        case .rawPlusJpeg: return .stripRaw
        case .hugeVideos: return .delete
        case .largePhotos: return .downscale
        case .bursts: return .keepBestDeleteRest
        case .standaloneRaw: return .downscale
        }
    }

    public var primaryActionLabel: String {
        switch self {
        case .rawPlusJpeg: return "Strip RAW"
        case .hugeVideos: return "Delete"
        case .largePhotos: return "Downscale"
        case .bursts: return "Keep Best"
        case .standaloneRaw: return "Convert"
        }
    }
}

public enum RawPairKind: String, Codable, Sendable {
    case stacked
    case separate
}

public enum BurstKind: String, Codable, Sendable {
    case nativeAppleBurst
    case cameraRapidFire

    public var label: String {
        switch self {
        case .nativeAppleBurst: return "Apple Burst"
        case .cameraRapidFire: return "Rapid-Fire"
        }
    }
}

public enum MatchConfidence: String, Codable, Sendable {
    case high
    case medium

    public var label: String {
        switch self {
        case .high: return "Exact Match"
        case .medium: return "Review Match"
        }
    }
}

public enum CullDecision: String, Codable, Sendable, Hashable {
    case undecided
    case keep
    case stripRaw
    case downscale
    case transcodeVideo
    case keepBestDeleteRest
    case delete
    case archiveAndDelete
    case archiveOnly
    case stageAlbum

    public var isQueuedForExecution: Bool {
        switch self {
        case .stripRaw, .downscale, .transcodeVideo, .keepBestDeleteRest, .delete, .archiveAndDelete, .archiveOnly, .stageAlbum:
            return true
        case .undecided, .keep:
            return false
        }
    }

    public var isDestructiveOrReplacing: Bool {
        switch self {
        case .stripRaw, .downscale, .transcodeVideo, .keepBestDeleteRest, .delete, .archiveAndDelete:
            return true
        case .undecided, .keep, .archiveOnly, .stageAlbum:
            return false
        }
    }

    public var label: String {
        switch self {
        case .undecided: return "Undecided"
        case .keep: return "Keep"
        case .stripRaw: return "Strip RAW"
        case .downscale: return "Downscale"
        case .transcodeVideo: return "Transcode HEVC"
        case .keepBestDeleteRest: return "Keep Best · Del Rest"
        case .delete: return "Delete"
        case .archiveAndDelete: return "Move & Delete"
        case .archiveOnly: return "Export Copy"
        case .stageAlbum: return "Stage Album"
        }
    }

    public var shortLabel: String {
        switch self {
        case .undecided: return "—"
        case .keep: return "KEEP"
        case .stripRaw: return "STRIP"
        case .downscale: return "SCALE"
        case .transcodeVideo: return "HEVC"
        case .keepBestDeleteRest: return "BEST"
        case .delete: return "DEL"
        case .archiveAndDelete: return "MOVE+DEL"
        case .archiveOnly: return "EXPORT"
        case .stageAlbum: return "STAGE"
        }
    }
}

public enum SortOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case largestFirst
    case mostReclaimable
    case highestBitrateOrMP
    case mostFrames
    case longestDuration
    case newestFirst
    case oldestFirst
    case filenameAsc

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .largestFirst: return "Largest First"
        case .mostReclaimable: return "Most Reclaimable"
        case .highestBitrateOrMP: return "Bitrate / MP"
        case .mostFrames: return "Most Frames"
        case .longestDuration: return "Longest Duration"
        case .newestFirst: return "Newest First"
        case .oldestFirst: return "Oldest First"
        case .filenameAsc: return "Filename A–Z"
        }
    }
}

public enum DownscaleFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case heic
    case jpeg

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .heic: return "HEIC"
        case .jpeg: return "JPEG"
        }
    }

    public var fileExtension: String {
        rawValue
    }
}

public struct DownscalePreset: Codable, Hashable, Sendable {
    /// Nil keeps original resolution (useful for TIFF/BMP/PNG -> HEIC re-encoding).
    public var maxLongEdge: Int?
    public var format: DownscaleFormat
    public var quality: Double

    public init(maxLongEdge: Int? = 4096, format: DownscaleFormat = .heic, quality: Double = 0.85) {
        self.maxLongEdge = maxLongEdge
        self.format = format
        self.quality = quality
    }

    public var summaryLabel: String {
        let edgeLabel = maxLongEdge.map { "\($0) px" } ?? "Orig"
        return "\(edgeLabel) · \(format.label) · \(Int((quality * 100).rounded()))%"
    }

    /// Conservative estimate for preview bars and queue totals.
    public func estimatedOutputBytes(for item: MediaItem) -> Int64 {
        let sourceBytes = max(Int64(1), item.primaryBytes > 0 ? item.primaryBytes : item.totalBytes)
        let w = max(1, item.pixelWidth)
        let h = max(1, item.pixelHeight)
        let longEdge = max(w, h)
        let targetEdge = maxLongEdge.map { min(longEdge, $0) } ?? longEdge
        let scale = Double(targetEdge) / Double(longEdge)
        let targetMP = max(0.5, (Double(w) * Double(h) * scale * scale) / 1_000_000.0)

        let baseBytesPerMP: Double
        switch format {
        case .heic:
            baseBytesPerMP = 220_000.0 * (0.45 + 0.9 * quality)
        case .jpeg:
            baseBytesPerMP = 420_000.0 * (0.45 + 0.95 * quality)
        }
        let estimated = Int64(targetMP * baseBytesPerMP)
        // If already smaller than estimate (e.g. heavily compressed JPEG at Orig), cap near source.
        return min(sourceBytes, max(Int64(80_000), estimated))
    }
}

public struct VideoTranscodePreset: Codable, Hashable, Sendable {
    public enum ResolutionCap: String, CaseIterable, Codable, Identifiable, Sendable {
        case keep4K
        case cap1080p

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .keep4K: return "4K HEVC"
            case .cap1080p: return "1080p HEVC"
            }
        }
    }

    public var resolutionCap: ResolutionCap
    public var requireArchiveBeforeReplace: Bool

    public init(resolutionCap: ResolutionCap = .keep4K, requireArchiveBeforeReplace: Bool = true) {
        self.resolutionCap = resolutionCap
        self.requireArchiveBeforeReplace = requireArchiveBeforeReplace
    }

    public var summaryLabel: String {
        resolutionCap.label
    }

    public func estimatedOutputBytes(for item: MediaItem) -> Int64 {
        let src = max(Int64(1), item.totalBytes)
        let targetMbps: Double = resolutionCap == .keep4K ? 14.0 : 6.5
        let est: Int64
        if item.durationSec > 0.5 {
            est = Int64((targetMbps * 1_000_000.0 / 8.0) * item.durationSec)
        } else {
            est = Int64(Double(src) * 0.30)
        }
        return min(Int64(Double(src) * 0.85), max(Int64(1_000_000), est))
    }
}

public struct ThresholdConfig: Codable, Hashable, Sendable {
    public var minVideoMB: Int
    public var minLargePhotoMB: Int
    public var minLargePhotoMP: Double
    public var minLargePhotoWithMPMB: Int
    public var burstMaxGapSec: Double
    public var burstMinFrames: Int
    public var deepScanAllPhotos: Bool
    public var includeHiddenAssets: Bool
    public var nasPhotosPath: String
    public var unraidIndexPath: String
    public var mediaServerURL: String
    public var autoWarmOnLaunch: Bool

    public init(
        minVideoMB: Int = 250,
        minLargePhotoMB: Int = 25,
        minLargePhotoMP: Double = 24.0,
        minLargePhotoWithMPMB: Int = 8,
        burstMaxGapSec: Double = 2.0,
        burstMinFrames: Int = 4,
        deepScanAllPhotos: Bool = false,
        includeHiddenAssets: Bool = false,
        nasPhotosPath: String = "/Volumes/Media/Photos",
        unraidIndexPath: String = "/Volumes/Media/PhotoSweep-Index/unraid_index.json",
        mediaServerURL: String = "",
        autoWarmOnLaunch: Bool = false
    ) {
        self.minVideoMB = minVideoMB
        self.minLargePhotoMB = minLargePhotoMB
        self.minLargePhotoMP = minLargePhotoMP
        self.minLargePhotoWithMPMB = minLargePhotoWithMPMB
        self.burstMaxGapSec = burstMaxGapSec
        self.burstMinFrames = burstMinFrames
        self.deepScanAllPhotos = deepScanAllPhotos
        self.includeHiddenAssets = includeHiddenAssets
        self.nasPhotosPath = nasPhotosPath
        self.unraidIndexPath = unraidIndexPath
        self.mediaServerURL = mediaServerURL
        self.autoWarmOnLaunch = autoWarmOnLaunch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.minVideoMB = try c.decodeIfPresent(Int.self, forKey: .minVideoMB) ?? 250
        self.minLargePhotoMB = try c.decodeIfPresent(Int.self, forKey: .minLargePhotoMB) ?? 25
        self.minLargePhotoMP = try c.decodeIfPresent(Double.self, forKey: .minLargePhotoMP) ?? 24.0
        self.minLargePhotoWithMPMB = try c.decodeIfPresent(Int.self, forKey: .minLargePhotoWithMPMB) ?? 8
        self.burstMaxGapSec = try c.decodeIfPresent(Double.self, forKey: .burstMaxGapSec) ?? 2.0
        self.burstMinFrames = try c.decodeIfPresent(Int.self, forKey: .burstMinFrames) ?? 4
        self.deepScanAllPhotos = try c.decodeIfPresent(Bool.self, forKey: .deepScanAllPhotos) ?? false
        self.includeHiddenAssets = try c.decodeIfPresent(Bool.self, forKey: .includeHiddenAssets) ?? false
        self.nasPhotosPath = try c.decodeIfPresent(String.self, forKey: .nasPhotosPath) ?? "/Volumes/Media/Photos"
        self.unraidIndexPath = try c.decodeIfPresent(String.self, forKey: .unraidIndexPath) ?? "/Volumes/Media/PhotoSweep-Index/unraid_index.json"
        self.mediaServerURL = try c.decodeIfPresent(String.self, forKey: .mediaServerURL) ?? ""
        self.autoWarmOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoWarmOnLaunch) ?? false
    }

    public static let cacheMinVideoMB = 50
    public static let cacheMinLargePhotoMB = 10
}

// MARK: - Domain Entities

public struct AlbumRef: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct BurstFrame: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let companionAssetId: String?
    public let filename: String
    public let companionFilename: String?
    public let uti: String
    public let creationDate: Date?
    public let bytes: Int64
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isAutoPick: Bool
    public let isUserPick: Bool
    public let isSuggestedKeep: Bool
    public let isFavorite: Bool
    public let hasUserAdjustments: Bool
    public let canDelete: Bool
    public var nasBackupPath: String?
    public var primaryBytes: Int64?
    public var sharpnessScore: Double?
    public var qualityScore: Double?
    public var facesCount: Int?

    public var primaryResourceBytes: Int64 {
        if let p = primaryBytes, p > 0 { return p }
        return bytes
    }

    public init(
        id: String,
        companionAssetId: String? = nil,
        filename: String,
        companionFilename: String? = nil,
        uti: String,
        creationDate: Date?,
        bytes: Int64,
        pixelWidth: Int,
        pixelHeight: Int,
        isAutoPick: Bool = false,
        isUserPick: Bool = false,
        isSuggestedKeep: Bool = false,
        isFavorite: Bool = false,
        hasUserAdjustments: Bool = false,
        canDelete: Bool = true,
        nasBackupPath: String? = nil,
        primaryBytes: Int64? = nil,
        sharpnessScore: Double? = nil,
        qualityScore: Double? = nil,
        facesCount: Int? = nil
    ) {
        self.id = id
        self.companionAssetId = companionAssetId
        self.filename = filename
        self.companionFilename = companionFilename
        self.uti = uti
        self.creationDate = creationDate
        self.bytes = bytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isAutoPick = isAutoPick
        self.isUserPick = isUserPick
        self.isSuggestedKeep = isSuggestedKeep
        self.isFavorite = isFavorite
        self.hasUserAdjustments = hasUserAdjustments
        self.canDelete = canDelete
        self.nasBackupPath = nasBackupPath
        self.primaryBytes = primaryBytes
        self.sharpnessScore = sharpnessScore
        self.qualityScore = qualityScore
        self.facesCount = facesCount
    }
}

public struct MediaItem: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let category: CleanupCategory
    public let primaryAssetId: String
    public let companionAssetId: String?
    public let filename: String
    public let fileExtension: String
    public let companionFilename: String?
    public let uti: String
    public let companionUti: String?
    public let creationDate: Date?
    public let year: Int?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let megapixels: Double
    public let totalBytes: Int64
    public let primaryBytes: Int64
    public let companionBytes: Int64
    public let renderedBytes: Int64
    public let durationSec: Double
    public let bitrateMbps: Double
    public let resolutionLabel: String

    // RAW + JPEG
    public let rawPairKind: RawPairKind?
    public let originalResourceChoice: String?
    public let matchReason: String?
    public let matchConfidence: MatchConfidence?
    public let timeDeltaSec: Double?
    public let metadataToSync: [String]

    // Bursts
    public let burstKind: BurstKind?
    public var burstFrames: [BurstFrame]
    public let burstSpanSec: Double

    // Flags
    public let isFavorite: Bool
    public let isHidden: Bool
    public let hasUserAdjustments: Bool
    public let isLivePhoto: Bool
    public let isScreenshot: Bool
    public let isSlomo: Bool
    public let isTimelapse: Bool
    public let isCinematic: Bool
    public let isScreenRecording: Bool
    public let isHighBitrate: Bool
    public let isSpatial: Bool
    public let isHDR: Bool
    public let isSharedOrSynced: Bool
    public let canDelete: Bool

    // Metadata & Grouping
    public var duplicateGroupId: String?
    public let albums: [AlbumRef]
    public let caption: String?
    public let keywords: [String]
    public let hasLocation: Bool

    // Unraid icloudpd NAS Backup Status + optional RTX A4000 Index Enrichment
    public var nasBackupPath: String?
    public var nasBackupVerified: Bool
    public var companionNasBackupPath: String?
    public var nasSha256: String?
    public var unraidQualityScore: Double?
    public var unraidNearDupGroupId: String?

    // Optional file provenance & same-stem sibling versions (backward-compatible Codable)
    public var provenance: ImageProvenance?
    public var siblingVersions: [SiblingAssetRef]?

    public init(
        id: String,
        category: CleanupCategory,
        primaryAssetId: String,
        companionAssetId: String? = nil,
        filename: String,
        fileExtension: String? = nil,
        companionFilename: String? = nil,
        uti: String,
        companionUti: String? = nil,
        creationDate: Date? = nil,
        year: Int? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        megapixels: Double? = nil,
        totalBytes: Int64,
        primaryBytes: Int64? = nil,
        companionBytes: Int64 = 0,
        renderedBytes: Int64 = 0,
        durationSec: Double = 0,
        bitrateMbps: Double = 0,
        resolutionLabel: String? = nil,
        rawPairKind: RawPairKind? = nil,
        originalResourceChoice: String? = nil,
        matchReason: String? = nil,
        matchConfidence: MatchConfidence? = nil,
        timeDeltaSec: Double? = nil,
        metadataToSync: [String] = [],
        burstKind: BurstKind? = nil,
        burstFrames: [BurstFrame] = [],
        burstSpanSec: Double = 0,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        hasUserAdjustments: Bool = false,
        isLivePhoto: Bool = false,
        isScreenshot: Bool = false,
        isSlomo: Bool = false,
        isTimelapse: Bool = false,
        isCinematic: Bool = false,
        isScreenRecording: Bool = false,
        isHighBitrate: Bool = false,
        isSpatial: Bool = false,
        isHDR: Bool = false,
        isSharedOrSynced: Bool = false,
        canDelete: Bool = true,
        duplicateGroupId: String? = nil,
        albums: [AlbumRef] = [],
        caption: String? = nil,
        keywords: [String] = [],
        hasLocation: Bool = false,
        nasBackupPath: String? = nil,
        nasBackupVerified: Bool = false,
        companionNasBackupPath: String? = nil,
        nasSha256: String? = nil,
        unraidQualityScore: Double? = nil,
        unraidNearDupGroupId: String? = nil,
        provenance: ImageProvenance? = nil,
        siblingVersions: [SiblingAssetRef]? = nil
    ) {
        self.id = id
        self.category = category
        self.primaryAssetId = primaryAssetId
        self.companionAssetId = companionAssetId
        self.filename = filename
        let ext = fileExtension ?? (filename as NSString).pathExtension.uppercased()
        self.fileExtension = ext.isEmpty ? "BIN" : ext.uppercased()
        self.companionFilename = companionFilename
        self.uti = uti
        self.companionUti = companionUti
        self.creationDate = creationDate
        if let year {
            self.year = year
        } else if let creationDate {
            self.year = Calendar.current.component(.year, from: creationDate)
        } else {
            self.year = nil
        }
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.megapixels = megapixels ?? ((Double(pixelWidth) * Double(pixelHeight)) / 1_000_000.0)
        self.totalBytes = totalBytes
        self.primaryBytes = primaryBytes ?? max(Int64(0), totalBytes - companionBytes)
        self.companionBytes = companionBytes
        self.renderedBytes = renderedBytes
        self.durationSec = durationSec
        self.bitrateMbps = bitrateMbps
        self.resolutionLabel = resolutionLabel ?? PairingEngine.resolutionLabel(width: pixelWidth, height: pixelHeight)
        self.rawPairKind = rawPairKind
        self.originalResourceChoice = originalResourceChoice
        self.matchReason = matchReason
        self.matchConfidence = matchConfidence
        self.timeDeltaSec = timeDeltaSec
        self.metadataToSync = metadataToSync
        self.burstKind = burstKind
        self.burstFrames = burstFrames
        self.burstSpanSec = burstSpanSec
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasUserAdjustments = hasUserAdjustments
        self.isLivePhoto = isLivePhoto
        self.isScreenshot = isScreenshot
        self.isSlomo = isSlomo
        self.isTimelapse = isTimelapse
        self.isCinematic = isCinematic
        self.isScreenRecording = isScreenRecording
        self.isHighBitrate = isHighBitrate
        self.isSpatial = isSpatial
        self.isHDR = isHDR
        self.isSharedOrSynced = isSharedOrSynced
        self.canDelete = canDelete
        self.duplicateGroupId = duplicateGroupId
        self.albums = albums
        self.caption = caption
        self.keywords = keywords
        self.hasLocation = hasLocation
        self.nasBackupPath = nasBackupPath
        self.nasBackupVerified = nasBackupVerified
        self.companionNasBackupPath = companionNasBackupPath
        self.nasSha256 = nasSha256
        self.unraidQualityScore = unraidQualityScore
        self.unraidNearDupGroupId = unraidNearDupGroupId
        self.provenance = provenance
        self.siblingVersions = siblingVersions
    }

    public var relatedVersions: [SiblingAssetRef] {
        siblingVersions ?? []
    }

    public var companionNasBackedUp: Bool {
        companionNasBackupPath != nil
    }

    public var allResourcesNasVerified: Bool {
        if category == .rawPlusJpeg && rawPairKind == .separate {
            return nasBackupVerified && companionNasBackedUp
        }
        return nasBackupVerified
    }

    public var isRawPrimary: Bool {
        rawPairKind == .stacked && originalResourceChoice == "raw"
    }

    public var guardrailWarnings: [String] {
        var warnings: [String] = []
        if isSharedOrSynced { warnings.append("Shared/Synced") }
        if hasUserAdjustments { warnings.append("User Edited") }
        if isRawPrimary { warnings.append("RAW Primary") }
        if isLivePhoto { warnings.append("Live Photo") }
        if isSpatial { warnings.append("Spatial") }
        if isHDR { warnings.append("HDR") }
        if category == .bursts && burstKind == .cameraRapidFire { warnings.append("Review Keepers") }
        if matchConfidence == .medium { warnings.append(matchReasonLabel ?? "Review Match") }
        if !canDelete { warnings.append("Read-Only") }
        return warnings
    }

    public var isProtectedVideoSubtypeForTranscode: Bool {
        isSlomo || isCinematic || isSpatial || isHDR || isTimelapse || isScreenRecording
    }

    public var matchReasonLabel: String? {
        switch matchReason {
        case "stem_and_time": return "Exact Match"
        case "timezone_shift": return "Timezone Shift"
        case "derived_export": return "Derived Export"
        default: return nil
        }
    }

    public var isSafeDefault: Bool {
        guard canDelete else { return false }
        if isSharedOrSynced { return false }
        if hasUserAdjustments { return false }
        if category == .rawPlusJpeg && matchConfidence == .medium { return false }
        if category == .largePhotos && isLivePhoto { return false }
        if category == .standaloneRaw && isLivePhoto { return false }
        if category == .bursts && burstKind == .cameraRapidFire { return false }
        return true
    }

    public func effectiveKeeperIds(overrides: Set<String>? = nil) -> Set<String> {
        if let overrides, !overrides.isEmpty {
            let valid = Set(burstFrames.map(\.id))
            let filtered = overrides.intersection(valid)
            if !filtered.isEmpty { return filtered }
        }
        let suggested = Set(burstFrames.filter(\.isSuggestedKeep).map(\.id))
        if !suggested.isEmpty { return suggested }
        if let first = burstFrames.first { return [first.id] }
        return []
    }

    public func defaultReclaimableBytes(preset: DownscalePreset) -> Int64 {
        switch category {
        case .rawPlusJpeg:
            return primaryBytes
        case .hugeVideos:
            return totalBytes
        case .largePhotos, .standaloneRaw:
            return max(Int64(0), primaryBytes - preset.estimatedOutputBytes(for: self))
        case .bursts:
            let keepers = effectiveKeeperIds()
            return burstFrames.filter { !keepers.contains($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
        }
    }

    public func reclaimableBytes(
        for decision: CullDecision,
        preset: DownscalePreset,
        videoPreset: VideoTranscodePreset = VideoTranscodePreset(),
        keeperIds: Set<String>? = nil
    ) -> Int64 {
        if category == .bursts {
            switch decision {
            case .keepBestDeleteRest:
                let keepers = effectiveKeeperIds(overrides: keeperIds)
                return burstFrames.filter { !keepers.contains($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
            case .delete, .archiveAndDelete:
                return totalBytes
            case .undecided, .keep, .archiveOnly, .stageAlbum, .stripRaw, .downscale, .transcodeVideo:
                return 0
            }
        }

        switch decision {
        case .stripRaw:
            return category == .rawPlusJpeg ? primaryBytes : 0
        case .downscale:
            return max(Int64(0), primaryBytes - preset.estimatedOutputBytes(for: self))
        case .transcodeVideo:
            return category == .hugeVideos ? max(Int64(0), totalBytes - videoPreset.estimatedOutputBytes(for: self)) : 0
        case .delete, .archiveAndDelete:
            return totalBytes
        case .undecided, .keep, .archiveOnly, .stageAlbum, .keepBestDeleteRest:
            return 0
        }
    }
}

// MARK: - Analytics & Audit Snapshot

public struct BreakdownBucket: Codable, Hashable, Identifiable, Sendable {
    public let key: String
    public let label: String
    public let count: Int
    public let bytes: Int64

    public var id: String { key }

    public init(key: String, label: String, count: Int, bytes: Int64) {
        self.key = key
        self.label = label
        self.count = count
        self.bytes = bytes
    }
}

public struct LibraryStats: Codable, Hashable, Sendable {
    public var totalLibraryImages: Int
    public var totalLibraryVideos: Int
    public var rawPlusJpegCount: Int
    public var stackedRawCount: Int
    public var separateRawCount: Int
    public var rawPlusJpegReclaimableBytes: Int64
    public var hugeVideosCount: Int
    public var hugeVideosBytes: Int64
    public var largePhotosCount: Int
    public var largePhotosBytes: Int64
    public var burstsCount: Int
    public var burstFramesTotal: Int
    public var burstsBytes: Int64
    public var standaloneRawCount: Int
    public var standaloneRawBytes: Int64
    public var nasAvailable: Bool
    public var nasBackedUpCount: Int

    public init(
        totalLibraryImages: Int = 0,
        totalLibraryVideos: Int = 0,
        rawPlusJpegCount: Int = 0,
        stackedRawCount: Int = 0,
        separateRawCount: Int = 0,
        rawPlusJpegReclaimableBytes: Int64 = 0,
        hugeVideosCount: Int = 0,
        hugeVideosBytes: Int64 = 0,
        largePhotosCount: Int = 0,
        largePhotosBytes: Int64 = 0,
        burstsCount: Int = 0,
        burstFramesTotal: Int = 0,
        burstsBytes: Int64 = 0,
        standaloneRawCount: Int = 0,
        standaloneRawBytes: Int64 = 0,
        nasAvailable: Bool = false,
        nasBackedUpCount: Int = 0
    ) {
        self.totalLibraryImages = totalLibraryImages
        self.totalLibraryVideos = totalLibraryVideos
        self.rawPlusJpegCount = rawPlusJpegCount
        self.stackedRawCount = stackedRawCount
        self.separateRawCount = separateRawCount
        self.rawPlusJpegReclaimableBytes = rawPlusJpegReclaimableBytes
        self.hugeVideosCount = hugeVideosCount
        self.hugeVideosBytes = hugeVideosBytes
        self.largePhotosCount = largePhotosCount
        self.largePhotosBytes = largePhotosBytes
        self.burstsCount = burstsCount
        self.burstFramesTotal = burstFramesTotal
        self.burstsBytes = burstsBytes
        self.standaloneRawCount = standaloneRawCount
        self.standaloneRawBytes = standaloneRawBytes
        self.nasAvailable = nasAvailable
        self.nasBackedUpCount = nasBackedUpCount
    }
}

public struct AuditSnapshot: Codable, Sendable {
    public var scannedAt: Date
    public var thresholds: ThresholdConfig
    public var items: [MediaItem]
    public var stats: LibraryStats

    public init(
        scannedAt: Date = Date(),
        thresholds: ThresholdConfig = ThresholdConfig(),
        items: [MediaItem],
        stats: LibraryStats? = nil
    ) {
        self.scannedAt = scannedAt
        self.thresholds = thresholds
        self.items = items
        self.stats = stats ?? AuditSnapshot.computeStats(items: items, totalImages: 0, totalVideos: 0, nasAvailable: false)
    }

    public static func computeStats(
        items: [MediaItem],
        totalImages: Int,
        totalVideos: Int,
        nasAvailable: Bool
    ) -> LibraryStats {
        var s = LibraryStats(
            totalLibraryImages: totalImages,
            totalLibraryVideos: totalVideos,
            nasAvailable: nasAvailable
        )
        for item in items {
            if item.nasBackupVerified { s.nasBackedUpCount += 1 }
            switch item.category {
            case .rawPlusJpeg:
                s.rawPlusJpegCount += 1
                if item.rawPairKind == .stacked { s.stackedRawCount += 1 }
                if item.rawPairKind == .separate { s.separateRawCount += 1 }
                s.rawPlusJpegReclaimableBytes += item.primaryBytes
            case .hugeVideos:
                s.hugeVideosCount += 1
                s.hugeVideosBytes += item.totalBytes
            case .largePhotos:
                s.largePhotosCount += 1
                s.largePhotosBytes += item.primaryBytes
            case .bursts:
                s.burstsCount += 1
                s.burstFramesTotal += item.burstFrames.count
                s.burstsBytes += item.totalBytes
            case .standaloneRaw:
                s.standaloneRawCount += 1
                s.standaloneRawBytes += item.primaryBytes
            }
        }
        return s
    }
}

// MARK: - Execution & Receipts

public struct ExportedResourceRecord: Codable, Hashable, Sendable {
    public let filename: String
    public let resourceType: String
    public let bytes: Int64
    public let sha256: String
    public let outputPath: String

    public init(filename: String, resourceType: String, bytes: Int64, sha256: String, outputPath: String) {
        self.filename = filename
        self.resourceType = resourceType
        self.bytes = bytes
        self.sha256 = sha256
        self.outputPath = outputPath
    }
}

public struct ActionExecutionOptions: Codable, Sendable {
    public var dryRun: Bool
    public var canary: Bool
    public var allowEdited: Bool
    public var allowLivePhotos: Bool
    public var allowSharedAssets: Bool
    public var syncMetadataOnSeparatePair: Bool
    public var stageAlbumName: String
    public var maxBatchSize: Int
    public var minLocalFreeDiskGB: Int
    public var backupDirectory: URL?
    public var archiveDirectory: URL?
    public var downscalePreset: DownscalePreset
    public var videoTranscodePreset: VideoTranscodePreset

    public init(
        dryRun: Bool = true,
        canary: Bool = false,
        allowEdited: Bool = false,
        allowLivePhotos: Bool = false,
        allowSharedAssets: Bool = false,
        syncMetadataOnSeparatePair: Bool = true,
        stageAlbumName: String = "PhotoSweep Review",
        maxBatchSize: Int = 25,
        minLocalFreeDiskGB: Int = 10,
        backupDirectory: URL? = nil,
        archiveDirectory: URL? = nil,
        downscalePreset: DownscalePreset = DownscalePreset(),
        videoTranscodePreset: VideoTranscodePreset = VideoTranscodePreset()
    ) {
        self.dryRun = dryRun
        self.canary = canary
        self.allowEdited = allowEdited
        self.allowLivePhotos = allowLivePhotos
        self.allowSharedAssets = allowSharedAssets
        self.syncMetadataOnSeparatePair = syncMetadataOnSeparatePair
        self.stageAlbumName = stageAlbumName
        self.maxBatchSize = maxBatchSize
        self.minLocalFreeDiskGB = minLocalFreeDiskGB
        self.backupDirectory = backupDirectory
        self.archiveDirectory = archiveDirectory
        self.downscalePreset = downscalePreset
        self.videoTranscodePreset = videoTranscodePreset
    }
}

public enum OutcomeStatus: String, Codable, Sendable {
    case applied
    case simulated
    case skipped
    case failed
}

public struct ActionItemOutcome: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let filename: String
    public let action: CullDecision
    public let status: OutcomeStatus
    public let detail: String
    public let bytesReclaimed: Int64
    public let sha256: String?
    public let outputPath: String?
    public let exportedResources: [ExportedResourceRecord]?
    public let replacementAssetId: String?

    public init(
        id: String,
        filename: String,
        action: CullDecision,
        status: OutcomeStatus,
        detail: String,
        bytesReclaimed: Int64 = 0,
        sha256: String? = nil,
        outputPath: String? = nil,
        exportedResources: [ExportedResourceRecord]? = nil,
        replacementAssetId: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.action = action
        self.status = status
        self.detail = detail
        self.bytesReclaimed = bytesReclaimed
        self.sha256 = sha256
        self.outputPath = outputPath
        self.exportedResources = exportedResources
        self.replacementAssetId = replacementAssetId
    }
}

public struct ActionReceipt: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let createdAt: Date
    public let dryRun: Bool
    public let canary: Bool
    public let appliedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let totalBytesReclaimed: Int64
    public let outcomes: [ActionItemOutcome]

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        dryRun: Bool,
        canary: Bool,
        outcomes: [ActionItemOutcome]
    ) {
        self.id = id
        self.createdAt = createdAt
        self.dryRun = dryRun
        self.canary = canary
        self.outcomes = outcomes
        self.appliedCount = outcomes.filter { $0.status == .applied || $0.status == .simulated }.count
        self.skippedCount = outcomes.filter { $0.status == .skipped }.count
        self.failedCount = outcomes.filter { $0.status == .failed }.count
        self.totalBytesReclaimed = outcomes
            .filter { $0.status == .applied || $0.status == .simulated }
            .reduce(Int64(0)) { $0 + $1.bytesReclaimed }
    }
}

public struct QueueSummary: Hashable, Sendable {
    public var stripRawCount: Int = 0
    public var downscaleCount: Int = 0
    public var transcodeVideoCount: Int = 0
    public var burstKeepBestCount: Int = 0
    public var burstKeepBestFrameCount: Int = 0
    public var deleteCount: Int = 0
    public var archiveAndDeleteCount: Int = 0
    public var archiveOnlyCount: Int = 0
    public var stageAlbumCount: Int = 0
    public var skippedEditedCount: Int = 0
    public var nasBackedUpQueuedCount: Int = 0
    public var notBackedUpQueuedCount: Int = 0
    public var estimatedBytesReclaimed: Int64 = 0

    public var totalQueuedActions: Int {
        stripRawCount + downscaleCount + transcodeVideoCount + burstKeepBestCount + deleteCount + archiveAndDeleteCount + archiveOnlyCount + stageAlbumCount
    }

    public init() {}
}

public struct ScanProgress: Sendable {
    public let phase: String
    public let fraction: Double
    public let detail: String

    public init(phase: String, fraction: Double, detail: String) {
        self.phase = phase
        self.fraction = min(1.0, max(0.0, fraction))
        self.detail = detail
    }
}
