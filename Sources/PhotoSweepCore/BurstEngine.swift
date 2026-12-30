import Foundation

// MARK: - Burst Shot Input

public struct BurstShotInput: Sendable, Hashable {
    public let primaryAssetId: String
    public let companionAssetId: String?
    public let filename: String
    public let companionFilename: String?
    public let uti: String
    public let creationDate: Date?
    public let totalBytes: Int64
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isFavorite: Bool
    public let hasUserAdjustments: Bool
    public let isScreenshot: Bool
    public let canDelete: Bool
    public let albums: [AlbumRef]
    public let nasBackupPath: String?

    public init(
        primaryAssetId: String,
        companionAssetId: String? = nil,
        filename: String,
        companionFilename: String? = nil,
        uti: String,
        creationDate: Date?,
        totalBytes: Int64,
        pixelWidth: Int,
        pixelHeight: Int,
        isFavorite: Bool = false,
        hasUserAdjustments: Bool = false,
        isScreenshot: Bool = false,
        canDelete: Bool = true,
        albums: [AlbumRef] = [],
        nasBackupPath: String? = nil
    ) {
        self.primaryAssetId = primaryAssetId
        self.companionAssetId = companionAssetId
        self.filename = filename
        self.companionFilename = companionFilename
        self.uti = uti
        self.creationDate = creationDate
        self.totalBytes = totalBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isFavorite = isFavorite
        self.hasUserAdjustments = hasUserAdjustments
        self.isScreenshot = isScreenshot
        self.canDelete = canDelete
        self.albums = albums
        self.nasBackupPath = nasBackupPath
    }
}

// MARK: - Burst Engine

public enum BurstEngine {
    /// Builds a MediaItem for a native Apple Photos burst (`smartAlbumBursts` / `burstIdentifier`).
    public static func buildNativeBurstItem(
        burstIdentifier: String,
        frames: [BurstFrame],
        albums: [AlbumRef] = []
    ) -> MediaItem? {
        guard frames.count >= 2 else { return nil }
        let sorted = frames.sorted { a, b in
            let ta = a.creationDate?.timeIntervalSince1970 ?? 0
            let tb = b.creationDate?.timeIntervalSince1970 ?? 0
            if ta != tb { return ta < tb }
            return a.filename < b.filename
        }

        let hasExplicitPick = sorted.contains { $0.isUserPick || $0.isAutoPick || $0.isFavorite }
        let normalizedFrames = sorted.enumerated().map { idx, f -> BurstFrame in
            let keepSuggestion: Bool
            if hasExplicitPick {
                keepSuggestion = f.isUserPick || f.isAutoPick || f.isFavorite
            } else {
                keepSuggestion = (idx == 0)
            }
            return BurstFrame(
                id: f.id,
                companionAssetId: f.companionAssetId,
                filename: f.filename,
                companionFilename: f.companionFilename,
                uti: f.uti,
                creationDate: f.creationDate,
                bytes: f.bytes,
                pixelWidth: f.pixelWidth,
                pixelHeight: f.pixelHeight,
                isAutoPick: f.isAutoPick,
                isUserPick: f.isUserPick,
                isSuggestedKeep: keepSuggestion,
                isFavorite: f.isFavorite,
                hasUserAdjustments: f.hasUserAdjustments,
                canDelete: f.canDelete,
                nasBackupPath: f.nasBackupPath
            )
        }

        let cover = normalizedFrames.first(where: { $0.isUserPick || $0.isAutoPick }) ?? normalizedFrames[0]
        let totalBytes = normalizedFrames.reduce(Int64(0)) { $0 + $1.bytes }
        let span = computeSpan(frames: normalizedFrames)
        let nasCount = normalizedFrames.filter { $0.nasBackupPath != nil }.count
        let anyEdited = normalizedFrames.contains(where: \.hasUserAdjustments)
        let anyFav = normalizedFrames.contains(where: \.isFavorite)
        let allCanDelete = normalizedFrames.allSatisfy(\.canDelete)

        return MediaItem(
            id: "burst:native:\(burstIdentifier)",
            category: .bursts,
            primaryAssetId: cover.id,
            filename: "\(cover.filename) (+\(normalizedFrames.count - 1) frames)",
            fileExtension: (cover.filename as NSString).pathExtension.uppercased(),
            uti: cover.uti,
            creationDate: normalizedFrames.first?.creationDate,
            pixelWidth: cover.pixelWidth,
            pixelHeight: cover.pixelHeight,
            totalBytes: totalBytes,
            primaryBytes: totalBytes,
            burstKind: .nativeAppleBurst,
            burstFrames: normalizedFrames,
            burstSpanSec: span,
            isFavorite: anyFav,
            hasUserAdjustments: anyEdited,
            canDelete: allCanDelete,
            albums: albums,
            nasBackupPath: cover.nasBackupPath,
            nasBackupVerified: nasCount == normalizedFrames.count && nasCount > 0
        )
    }

    /// Clusters consecutive camera shots taken within `maxGapSec` and matching aspect ratio (±2%)
    /// into rapid-fire burst sequences. Each RAW+JPEG pair must be supplied as a SINGLE shot.
    public static func detectRapidFireSequences(
        shots: [BurstShotInput],
        maxGapSec: Double = 2.0,
        minFrames: Int = 4
    ) -> [MediaItem] {
        let valid = shots
            .filter { !$0.isScreenshot && $0.creationDate != nil }
            .sorted { a, b in
                let ta = a.creationDate!.timeIntervalSince1970
                let tb = b.creationDate!.timeIntervalSince1970
                if ta != tb { return ta < tb }
                return a.filename < b.filename
            }

        guard valid.count >= minFrames else { return [] }

        var clusters: [[BurstShotInput]] = []
        var current: [BurstShotInput] = [valid[0]]

        for idx in 1..<valid.count {
            let prev = current.last!
            let curr = valid[idx]
            let dt = abs(curr.creationDate!.timeIntervalSince(prev.creationDate!))
            let sameRatio = PairingEngine.aspectRatiosMatch(
                w1: prev.pixelWidth, h1: prev.pixelHeight,
                w2: curr.pixelWidth, h2: curr.pixelHeight,
                tolerance: 0.02
            )
            if dt <= maxGapSec && sameRatio {
                current.append(curr)
            } else {
                if current.count >= minFrames {
                    clusters.append(current)
                }
                current = [curr]
            }
        }
        if current.count >= minFrames {
            clusters.append(current)
        }

        return clusters.compactMap { buildRapidFireItem(cluster: $0) }
    }

    private static func buildRapidFireItem(cluster: [BurstShotInput]) -> MediaItem? {
        guard let first = cluster.first else { return nil }
        let hasFavOrEdited = cluster.contains { $0.isFavorite || $0.hasUserAdjustments }
        let largestBytes = cluster.map(\.totalBytes).max() ?? 0
        var assignedFallbackKeep = false

        let frames = cluster.map { shot -> BurstFrame in
            let suggestKeep: Bool
            if hasFavOrEdited {
                suggestKeep = shot.isFavorite || shot.hasUserAdjustments
            } else if !assignedFallbackKeep && shot.totalBytes == largestBytes {
                suggestKeep = true
                assignedFallbackKeep = true
            } else {
                suggestKeep = false
            }
            return BurstFrame(
                id: shot.primaryAssetId,
                companionAssetId: shot.companionAssetId,
                filename: shot.filename,
                companionFilename: shot.companionFilename,
                uti: shot.uti,
                creationDate: shot.creationDate,
                bytes: shot.totalBytes,
                pixelWidth: shot.pixelWidth,
                pixelHeight: shot.pixelHeight,
                isAutoPick: false,
                isUserPick: false,
                isSuggestedKeep: suggestKeep,
                isFavorite: shot.isFavorite,
                hasUserAdjustments: shot.hasUserAdjustments,
                canDelete: shot.canDelete,
                nasBackupPath: shot.nasBackupPath
            )
        }

        let cover = frames.first(where: \.isSuggestedKeep) ?? frames[0]
        let totalBytes = frames.reduce(Int64(0)) { $0 + $1.bytes }
        let span = computeSpan(frames: frames)

        var seenAlbumIds: Set<String> = []
        var mergedAlbums: [AlbumRef] = []
        for s in cluster {
            for a in s.albums where !seenAlbumIds.contains(a.id) {
                seenAlbumIds.insert(a.id)
                mergedAlbums.append(a)
            }
        }

        let nasCount = frames.filter { $0.nasBackupPath != nil }.count
        let anyEdited = frames.contains(where: \.hasUserAdjustments)
        let anyFav = frames.contains(where: \.isFavorite)
        let allCanDelete = frames.allSatisfy(\.canDelete)

        return MediaItem(
            id: "burst:rapid:\(first.primaryAssetId)",
            category: .bursts,
            primaryAssetId: cover.id,
            filename: "\(first.filename) (+\(frames.count - 1) shots)",
            fileExtension: (first.filename as NSString).pathExtension.uppercased(),
            uti: first.uti,
            creationDate: first.creationDate,
            pixelWidth: cover.pixelWidth,
            pixelHeight: cover.pixelHeight,
            totalBytes: totalBytes,
            primaryBytes: totalBytes,
            burstKind: .cameraRapidFire,
            burstFrames: frames,
            burstSpanSec: span,
            isFavorite: anyFav,
            hasUserAdjustments: anyEdited,
            canDelete: allCanDelete,
            albums: mergedAlbums,
            nasBackupPath: cover.nasBackupPath,
            nasBackupVerified: nasCount == frames.count && nasCount > 0
        )
    }

    /// Recomputes suggested keepers after real PhotoKit byte sizes are loaded for rapid-fire clusters.
    public static func recomputeRapidFireKeepers(frames: [BurstFrame]) -> [BurstFrame] {
        guard !frames.isEmpty else { return frames }
        let hasFavOrEdited = frames.contains { $0.isFavorite || $0.hasUserAdjustments }
        let maxBytes = frames.map(\.bytes).max() ?? 0
        var assignedFallback = false

        return frames.map { f in
            let keep: Bool
            if hasFavOrEdited {
                keep = f.isFavorite || f.hasUserAdjustments
            } else if !assignedFallback && (maxBytes == 0 || f.bytes == maxBytes) {
                keep = true
                assignedFallback = true
            } else {
                keep = false
            }
            return BurstFrame(
                id: f.id,
                companionAssetId: f.companionAssetId,
                filename: f.filename,
                companionFilename: f.companionFilename,
                uti: f.uti,
                creationDate: f.creationDate,
                bytes: f.bytes,
                pixelWidth: f.pixelWidth,
                pixelHeight: f.pixelHeight,
                isAutoPick: f.isAutoPick,
                isUserPick: f.isUserPick,
                isSuggestedKeep: keep,
                isFavorite: f.isFavorite,
                hasUserAdjustments: f.hasUserAdjustments,
                canDelete: f.canDelete,
                nasBackupPath: f.nasBackupPath
            )
        }
    }

    private static func computeSpan(frames: [BurstFrame]) -> Double {
        let dates = frames.compactMap(\.creationDate)
        guard let minD = dates.min(), let maxD = dates.max() else { return 0 }
        return max(0, maxD.timeIntervalSince(minD))
    }
}
