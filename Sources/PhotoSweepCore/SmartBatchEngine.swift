import Foundation

public struct SmartBatchSuggestion: Identifiable, Hashable, Sendable {
    public let id: String
    public let category: CleanupCategory
    public let title: String
    public let subtitle: String
    public let itemIds: [String]
    public let totalBytes: Int64
    public let estimatedReclaimBytes: Int64
    public let suggestedDecision: CullDecision
    public let actionLabel: String
    public let icon: String
    public let isSafeDefault: Bool

    public init(
        id: String,
        category: CleanupCategory,
        title: String,
        subtitle: String,
        itemIds: [String],
        totalBytes: Int64,
        estimatedReclaimBytes: Int64,
        suggestedDecision: CullDecision,
        actionLabel: String,
        icon: String,
        isSafeDefault: Bool = true
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.itemIds = itemIds
        self.totalBytes = totalBytes
        self.estimatedReclaimBytes = estimatedReclaimBytes
        self.suggestedDecision = suggestedDecision
        self.actionLabel = actionLabel
        self.icon = icon
        self.isSafeDefault = isSafeDefault
    }
}

/// Detects high-signal, review-friendly batch opportunities inside each cleanup bucket
/// (e.g., uncompressed Lightroom TIFFs, duplicate video copies, HEVC easy wins, A4000-ranked bursts).
public enum SmartBatchEngine {
    public static func suggestBatches(
        items: [MediaItem],
        category: CleanupCategory,
        decisions: [String: CullDecision],
        burstKeeperIds: [String: Set<String>] = [:],
        preset: DownscalePreset = DownscalePreset(),
        videoPreset: VideoTranscodePreset = VideoTranscodePreset()
    ) -> [SmartBatchSuggestion] {
        let catItems = items.filter { $0.category == category }
        let eligible = catItems.filter { item in
            FilterSortEngine.effectiveDecision(for: item, decisions: decisions) == .undecided &&
            !item.hasUserAdjustments &&
            !item.isFavorite &&
            !item.isSharedOrSynced &&
            item.canDelete
        }
        guard !eligible.isEmpty else { return [] }

        var suggestions: [SmartBatchSuggestion] = []

        func makeSuggestion(
            id: String,
            title: String,
            subtitle: String,
            group: [MediaItem],
            decision: CullDecision,
            actionLabel: String,
            icon: String,
            isSafeDefault: Bool = true
        ) -> SmartBatchSuggestion? {
            guard !group.isEmpty else { return nil }
            let sorted = group.sorted { $0.totalBytes > $1.totalBytes }
            let total = sorted.reduce(Int64(0)) { $0 + $1.totalBytes }
            let reclaim = sorted.reduce(Int64(0)) {
                $0 + $1.reclaimableBytes(
                    for: decision,
                    preset: preset,
                    videoPreset: videoPreset,
                    keeperIds: burstKeeperIds[$1.id]
                )
            }
            return SmartBatchSuggestion(
                id: id,
                category: category,
                title: title,
                subtitle: subtitle,
                itemIds: sorted.map(\.id),
                totalBytes: total,
                estimatedReclaimBytes: reclaim,
                suggestedDecision: decision,
                actionLabel: actionLabel,
                icon: icon,
                isSafeDefault: isSafeDefault
            )
        }

        switch category {
        case .largePhotos:
            let nonLive = eligible.filter { !$0.isLivePhoto }
            let uncompressedExts: Set<String> = ["tif", "tiff", "bmp", "png", "psd"]
            let tiffs = nonLive.filter {
                uncompressedExts.contains($0.fileExtension.lowercased()) && $0.primaryBytes >= 10_000_000
            }
            if !tiffs.isEmpty {
                let maxBytes = tiffs.map(\.totalBytes).max() ?? 0
                let isExtreme = maxBytes >= 100_000_000
                let reclaim = tiffs.reduce(Int64(0)) { $0 + $1.reclaimableBytes(for: .downscale, preset: preset) }
                let subtitle = "\(tiffs.count) file\(tiffs.count == 1 ? "" : "s") · up to \(ByteFmt.compact(maxBytes)) · save ~\(ByteFmt.compact(reclaim))"
                if let s = makeSuggestion(
                    id: "large-uncompressed",
                    title: isExtreme ? "Extreme TIFF / Uncompressed" : "Uncompressed TIFF / BMP / PNG",
                    subtitle: subtitle,
                    group: tiffs,
                    decision: .downscale,
                    actionLabel: "Downscale \(tiffs.count)",
                    icon: "exclamationmark.triangle.fill"
                ) {
                    suggestions.append(s)
                }
            }

            let compressedExts: Set<String> = ["jpg", "jpeg", "heic", "heif"]
            let hugeJpegs = nonLive.filter {
                compressedExts.contains($0.fileExtension.lowercased()) && $0.primaryBytes >= 25_000_000
            }
            if hugeJpegs.count >= 2 {
                let reclaim = hugeJpegs.reduce(Int64(0)) { $0 + $1.reclaimableBytes(for: .downscale, preset: preset) }
                if let s = makeSuggestion(
                    id: "large-huge-jpegs",
                    title: "Oversized JPEGs (25 MB+)",
                    subtitle: "\(hugeJpegs.count) photos · save ~\(ByteFmt.compact(reclaim))",
                    group: hugeJpegs,
                    decision: .downscale,
                    actionLabel: "Downscale \(hugeJpegs.count)",
                    icon: "photo.stack.fill"
                ) {
                    suggestions.append(s)
                }
            }

        case .hugeVideos:
            // 1. Duplicate video copies (always keep first non-deleted/non-archived copy per group)
            var dupGroups: [String: [MediaItem]] = [:]
            for v in catItems {
                if let gid = v.duplicateGroupId, !gid.isEmpty {
                    dupGroups[gid, default: []].append(v)
                }
            }
            let eligibleIds = Set(eligible.map(\.id))
            var verifiedExtraCopies: [MediaItem] = []
            var candidateExtraCopies: [MediaItem] = []
            for gid in dupGroups.keys.sorted() {
                let members = (dupGroups[gid] ?? []).sorted {
                    if $0.totalBytes != $1.totalBytes { return $0.totalBytes > $1.totalBytes }
                    return $0.id < $1.id
                }
                guard members.count >= 2 else { continue }
                let survivorId = members.first(where: {
                    let dec = FilterSortEngine.effectiveDecision(for: $0, decisions: decisions)
                    return dec != .delete && dec != .archiveAndDelete
                })?.id ?? members[0].id
                let isVerifiedSha = gid.hasPrefix("sha:")
                for m in members where m.id != survivorId && eligibleIds.contains(m.id) {
                    if isVerifiedSha {
                        verifiedExtraCopies.append(m)
                    } else {
                        candidateExtraCopies.append(m)
                    }
                }
            }
            if !verifiedExtraCopies.isEmpty {
                let allOnNas = verifiedExtraCopies.allSatisfy(\.nasBackupVerified)
                let dec: CullDecision = allOnNas ? .delete : .archiveAndDelete
                let total = verifiedExtraCopies.reduce(Int64(0)) { $0 + $1.totalBytes }
                if let s = makeSuggestion(
                    id: "videos-dup-copies",
                    title: "Exact Duplicate Videos (SHA-256)",
                    subtitle: "\(verifiedExtraCopies.count) extra cop\(verifiedExtraCopies.count == 1 ? "y" : "ies") · 1 kept per group · \(ByteFmt.compact(total))",
                    group: verifiedExtraCopies,
                    decision: dec,
                    actionLabel: allOnNas ? "Delete \(verifiedExtraCopies.count) Cop\(verifiedExtraCopies.count == 1 ? "y" : "ies")" : "Move+Del \(verifiedExtraCopies.count)",
                    icon: "doc.on.doc.fill"
                ) {
                    suggestions.append(s)
                }
            }
            if !candidateExtraCopies.isEmpty {
                let total = candidateExtraCopies.reduce(Int64(0)) { $0 + $1.totalBytes }
                if let s = makeSuggestion(
                    id: "videos-dup-candidates",
                    title: "Possible Duplicate Videos",
                    subtitle: "\(candidateExtraCopies.count) metadata match\(candidateExtraCopies.count == 1 ? "" : "es") · review before deleting · \(ByteFmt.compact(total))",
                    group: candidateExtraCopies,
                    decision: .stageAlbum,
                    actionLabel: "Stage \(candidateExtraCopies.count)",
                    icon: "doc.on.doc"
                ) {
                    suggestions.append(s)
                }
            }

            // 2. HEVC easy wins (skip protected subtypes)
            let hevcWins = eligible.filter {
                !$0.isProtectedVideoSubtypeForTranscode &&
                $0.totalBytes >= 250_000_000 &&
                ($0.isHighBitrate || $0.totalBytes >= 500_000_000)
            }
            if !hevcWins.isEmpty {
                let reclaim = hevcWins.reduce(Int64(0)) {
                    $0 + $1.reclaimableBytes(for: .transcodeVideo, preset: preset, videoPreset: videoPreset)
                }
                if let s = makeSuggestion(
                    id: "videos-hevc-wins",
                    title: "HEVC Easy Wins",
                    subtitle: "\(hevcWins.count) clip\(hevcWins.count == 1 ? "" : "s") · save ~\(ByteFmt.compact(reclaim))",
                    group: hevcWins,
                    decision: .transcodeVideo,
                    actionLabel: "HEVC \(hevcWins.count)",
                    icon: "film.stack"
                ) {
                    suggestions.append(s)
                }
            }

            // 3. Large screen recordings
            let screenRecs = eligible.filter { $0.isScreenRecording && $0.totalBytes >= 100_000_000 }
            if !screenRecs.isEmpty {
                let allOnNas = screenRecs.allSatisfy(\.nasBackupVerified)
                let dec: CullDecision = allOnNas ? .delete : .archiveAndDelete
                let total = screenRecs.reduce(Int64(0)) { $0 + $1.totalBytes }
                if let s = makeSuggestion(
                    id: "videos-screen-recs",
                    title: "Large Screen Recordings",
                    subtitle: "\(screenRecs.count) recording\(screenRecs.count == 1 ? "" : "s") · \(ByteFmt.compact(total))\(allOnNas ? " (on NAS)" : " (archive first)")",
                    group: screenRecs,
                    decision: dec,
                    actionLabel: allOnNas ? "Delete \(screenRecs.count)" : "Move+Del \(screenRecs.count)",
                    icon: "record.circle"
                ) {
                    suggestions.append(s)
                }
            }

        case .rawPlusJpeg:
            let stackedNas = eligible.filter {
                $0.rawPairKind == .stacked && !$0.isRawPrimary && $0.nasBackupVerified
            }
            let stackedNasIds = Set(stackedNas.map(\.id))
            if !stackedNas.isEmpty {
                let reclaim = stackedNas.reduce(Int64(0)) { $0 + $1.primaryBytes }
                if let s = makeSuggestion(
                    id: "raw-stacked-nas",
                    title: "Stacked RAW+JPEG (on NAS)",
                    subtitle: "\(stackedNas.count) pair\(stackedNas.count == 1 ? "" : "s") · save ~\(ByteFmt.compact(reclaim))",
                    group: stackedNas,
                    decision: .stripRaw,
                    actionLabel: "Strip \(stackedNas.count) RAW\(stackedNas.count == 1 ? "" : "s")",
                    icon: "externaldrive.fill.badge.checkmark"
                ) {
                    suggestions.append(s)
                }
            }

            let exactSeparate = eligible.filter {
                $0.rawPairKind == .separate && $0.matchConfidence == .high
            }
            if !exactSeparate.isEmpty {
                let reclaim = exactSeparate.reduce(Int64(0)) { $0 + $1.primaryBytes }
                if let s = makeSuggestion(
                    id: "raw-exact-separate",
                    title: "Exact Separate Pairs",
                    subtitle: "\(exactSeparate.count) high-confidence pair\(exactSeparate.count == 1 ? "" : "s") · save ~\(ByteFmt.compact(reclaim))",
                    group: exactSeparate,
                    decision: .stripRaw,
                    actionLabel: "Strip \(exactSeparate.count) RAW\(exactSeparate.count == 1 ? "" : "s")",
                    icon: "link"
                ) {
                    suggestions.append(s)
                }
            }

            let stackedLocal = eligible.filter {
                $0.rawPairKind == .stacked && !$0.isRawPrimary && !stackedNasIds.contains($0.id)
            }
            if stackedLocal.count >= 2 {
                let reclaim = stackedLocal.reduce(Int64(0)) { $0 + $1.primaryBytes }
                if let s = makeSuggestion(
                    id: "raw-stacked-local",
                    title: "Safe Stacked RAW+JPEG (Local)",
                    subtitle: "\(stackedLocal.count) pairs · save ~\(ByteFmt.compact(reclaim))",
                    group: stackedLocal,
                    decision: .stripRaw,
                    actionLabel: "Strip \(stackedLocal.count) RAWs",
                    icon: "scissors"
                ) {
                    suggestions.append(s)
                }
            }

        case .bursts:
            let nativeBursts = eligible.filter { item in
                guard item.burstKind == .nativeAppleBurst else { return false }
                let hasPickEvidence = item.burstFrames.contains { $0.isAutoPick || $0.isUserPick || $0.isFavorite || $0.hasUserAdjustments }
                guard hasPickEvidence else { return false }
                let keepers = item.effectiveKeeperIds(overrides: burstKeeperIds[item.id])
                return item.burstFrames.count > keepers.count
            }
            if !nativeBursts.isEmpty {
                let reclaim = nativeBursts.reduce(Int64(0)) {
                    $0 + $1.reclaimableBytes(for: .keepBestDeleteRest, preset: preset, keeperIds: burstKeeperIds[$1.id])
                }
                let delFrames = nativeBursts.reduce(0) {
                    $0 + max(0, $1.burstFrames.count - $1.effectiveKeeperIds(overrides: burstKeeperIds[$1.id]).count)
                }
                if let s = makeSuggestion(
                    id: "bursts-native-auto",
                    title: "Apple Bursts (Auto-Picked)",
                    subtitle: "\(nativeBursts.count) burst\(nativeBursts.count == 1 ? "" : "s") · \(delFrames) extra frames · ~\(ByteFmt.compact(reclaim))",
                    group: nativeBursts,
                    decision: .keepBestDeleteRest,
                    actionLabel: "Keep Best (\(nativeBursts.count))",
                    icon: "square.stack.3d.down.right.fill"
                ) {
                    suggestions.append(s)
                }
            }

            let rankedRapid = eligible.filter { item in
                guard item.burstKind == .cameraRapidFire,
                      !item.burstFrames.isEmpty,
                      item.burstFrames.allSatisfy({ $0.qualityScore != nil })
                else { return false }
                let keepers = item.effectiveKeeperIds(overrides: burstKeeperIds[item.id])
                return item.burstFrames.count > keepers.count
            }
            if !rankedRapid.isEmpty {
                let reclaim = rankedRapid.reduce(Int64(0)) {
                    $0 + $1.reclaimableBytes(for: .keepBestDeleteRest, preset: preset, keeperIds: burstKeeperIds[$1.id])
                }
                if let s = makeSuggestion(
                    id: "bursts-a4000-ranked",
                    title: "A4000-Ranked Rapid-Fire",
                    subtitle: "\(rankedRapid.count) sequence\(rankedRapid.count == 1 ? "" : "s") · save ~\(ByteFmt.compact(reclaim))",
                    group: rankedRapid,
                    decision: .keepBestDeleteRest,
                    actionLabel: "Keep Best (\(rankedRapid.count))",
                    icon: "sparkles"
                ) {
                    suggestions.append(s)
                }
            }

        case .standaloneRaw:
            let nonLive = eligible.filter { !$0.isLivePhoto }
            let largeNasRaws = nonLive.filter { $0.primaryBytes >= 35_000_000 && $0.nasBackupVerified }
            if !largeNasRaws.isEmpty {
                let reclaim = largeNasRaws.reduce(Int64(0)) { $0 + $1.reclaimableBytes(for: .downscale, preset: preset) }
                if let s = makeSuggestion(
                    id: "sraw-large-nas",
                    title: "Large RAWs on NAS (35 MB+)",
                    subtitle: "\(largeNasRaws.count) file\(largeNasRaws.count == 1 ? "" : "s") · save ~\(ByteFmt.compact(reclaim))",
                    group: largeNasRaws,
                    decision: .downscale,
                    actionLabel: "Convert \(largeNasRaws.count)",
                    icon: "wand.and.stars"
                ) {
                    suggestions.append(s)
                }
            }

            let dngs = nonLive.filter { $0.fileExtension.caseInsensitiveCompare("DNG") == .orderedSame }
            if dngs.count >= 2 {
                let reclaim = dngs.reduce(Int64(0)) { $0 + $1.reclaimableBytes(for: .downscale, preset: preset) }
                if let s = makeSuggestion(
                    id: "sraw-proraw-dng",
                    title: "DNG RAW Files",
                    subtitle: "\(dngs.count) DNGs · save ~\(ByteFmt.compact(reclaim))",
                    group: dngs,
                    decision: .downscale,
                    actionLabel: "Convert \(dngs.count)",
                    icon: "camera.aperture"
                ) {
                    suggestions.append(s)
                }
            }
        }

        return Array(suggestions.sorted { $0.estimatedReclaimBytes > $1.estimatedReclaimBytes }.prefix(4))
    }
}
