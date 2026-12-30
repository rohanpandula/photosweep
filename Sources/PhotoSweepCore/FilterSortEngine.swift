import Foundation

// MARK: - Sub-filters

public enum RawSubFilter: String, CaseIterable, Identifiable, Sendable {
    case all, stacked, separate
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: return "All Pairs"
        case .stacked: return "Stacked"
        case .separate: return "Separate"
        }
    }
}

public enum VideoSubFilter: String, CaseIterable, Identifiable, Sendable {
    case all, fourK, highBitrate, slomo, screenRec, duplicates
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: return "All"
        case .fourK: return "4K+"
        case .highBitrate: return "High Bitrate"
        case .slomo: return "Slo-Mo"
        case .screenRec: return "Screen Rec"
        case .duplicates: return "Duplicates"
        }
    }
}

public enum PhotoSubFilter: String, CaseIterable, Identifiable, Sendable {
    case all, tiffBmpPng, hugeJpeg, highMP
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: return "All"
        case .tiffBmpPng: return "TIFF / BMP / PNG"
        case .hugeJpeg: return "Huge JPEG"
        case .highMP: return "24+ MP"
        }
    }
}

public enum BurstSubFilter: String, CaseIterable, Identifiable, Sendable {
    case all, native, rapidFire
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: return "All"
        case .native: return "Apple Bursts"
        case .rapidFire: return "Rapid-Fire"
        }
    }
}

public enum StandaloneRawSubFilter: String, CaseIterable, Identifiable, Sendable {
    case all, dngProRaw, cameraRaw
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: return "All RAW Only"
        case .dngProRaw: return "DNG / ProRAW"
        case .cameraRaw: return "Camera RAW"
        }
    }
}

public enum CullFilter: String, CaseIterable, Identifiable, Sendable {
    case all, undecided, queued, kept
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: return "All"
        case .undecided: return "Undecided"
        case .queued: return "Queued"
        case .kept: return "Kept"
        }
    }
}

public enum NASFilter: String, CaseIterable, Identifiable, Sendable {
    case all, backedUpOnly, notBackedUp
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: return "All"
        case .backedUpOnly: return "NAS Backed Up"
        case .notBackedUp: return "Not on NAS"
        }
    }
}

public struct FilterCriteria: Equatable, Sendable {
    public var category: CleanupCategory = .rawPlusJpeg
    public var rawSubFilter: RawSubFilter = .all
    public var videoSubFilter: VideoSubFilter = .all
    public var photoSubFilter: PhotoSubFilter = .all
    public var burstSubFilter: BurstSubFilter = .all
    public var standaloneRawSubFilter: StandaloneRawSubFilter = .all
    public var cullFilter: CullFilter = .all
    public var nasFilter: NASFilter = .all
    public var extensionFilter: String? = nil
    public var yearFilter: Int? = nil
    public var searchQuery: String = ""
    public var hideEdited: Bool = false
    public var hideFavorites: Bool = false
    public var minVideoMB: Int = 250
    public var minLargePhotoMB: Int = 25
    public var sortOption: SortOption = .largestFirst

    public init() {}
}

// MARK: - Execution Plan

public struct PlannedAction: Sendable, Hashable, Identifiable {
    public let id: String
    public let item: MediaItem
    public let decision: CullDecision
    /// For burst frame deletes, contains the specific frame asset IDs (+ companion IDs).
    public let targetBurstFrameIds: [String]
    public let estimatedBytesReclaimed: Int64

    public init(
        id: String,
        item: MediaItem,
        decision: CullDecision,
        targetBurstFrameIds: [String] = [],
        estimatedBytesReclaimed: Int64
    ) {
        self.id = id
        self.item = item
        self.decision = decision
        self.targetBurstFrameIds = targetBurstFrameIds
        self.estimatedBytesReclaimed = estimatedBytesReclaimed
    }
}

public struct ExecutionPlan: Sendable {
    public let actions: [PlannedAction]
    public let skippedOutcomes: [ActionItemOutcome]
    public let estimatedBytesReclaimed: Int64

    public init(actions: [PlannedAction], skippedOutcomes: [ActionItemOutcome]) {
        self.actions = actions
        self.skippedOutcomes = skippedOutcomes
        self.estimatedBytesReclaimed = actions.reduce(Int64(0)) { $0 + $1.estimatedBytesReclaimed }
    }
}

// MARK: - Filter, Sort & Queue Engine

public enum FilterSortEngine {
    public static func categoryItems(
        items: [MediaItem],
        criteria: FilterCriteria,
        applySizeThreshold: Bool = true
    ) -> [MediaItem] {
        items.filter { item in
            guard item.category == criteria.category else { return false }
            if applySizeThreshold {
                if item.category == .hugeVideos && criteria.minVideoMB > 0 {
                    if item.totalBytes < Int64(criteria.minVideoMB) * 1_000_000 { return false }
                }
                if item.category == .largePhotos && criteria.minLargePhotoMB > 0 {
                    let meetsMB = item.primaryBytes >= Int64(criteria.minLargePhotoMB) * 1_000_000
                    let meetsMP = item.megapixels >= 24.0 && item.primaryBytes >= 8_000_000
                    if !meetsMB && !meetsMP { return false }
                }
            }
            return true
        }
    }

    public static func filterAndSort(
        items: [MediaItem],
        decisions: [String: CullDecision],
        frameDecisions: [String: [String: CullDecision]] = [:],
        criteria: FilterCriteria,
        preset: DownscalePreset
    ) -> [MediaItem] {
        let query = criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = items.filter { item in
            guard item.category == criteria.category else { return false }

            // Category thresholds
            if item.category == .hugeVideos && criteria.minVideoMB > 0 {
                if item.totalBytes < Int64(criteria.minVideoMB) * 1_000_000 { return false }
            }
            if item.category == .largePhotos && criteria.minLargePhotoMB > 0 {
                let meetsMB = item.primaryBytes >= Int64(criteria.minLargePhotoMB) * 1_000_000
                let meetsMP = item.megapixels >= 24.0 && item.primaryBytes >= 8_000_000
                if !meetsMB && !meetsMP { return false }
            }

            // Sub-filters
            switch item.category {
            case .rawPlusJpeg:
                switch criteria.rawSubFilter {
                case .all: break
                case .stacked: if item.rawPairKind != .stacked { return false }
                case .separate: if item.rawPairKind != .separate { return false }
                }
            case .hugeVideos:
                switch criteria.videoSubFilter {
                case .all: break
                case .fourK: if max(item.pixelWidth, item.pixelHeight) < 3600 { return false }
                case .highBitrate: if !item.isHighBitrate { return false }
                case .slomo: if !item.isSlomo { return false }
                case .screenRec: if !item.isScreenRecording { return false }
                case .duplicates: if item.duplicateGroupId == nil { return false }
                }
            case .largePhotos:
                switch criteria.photoSubFilter {
                case .all: break
                case .tiffBmpPng:
                    let ext = item.fileExtension.lowercased()
                    if !["tif", "tiff", "bmp", "png", "psd"].contains(ext) { return false }
                case .hugeJpeg:
                    let ext = item.fileExtension.lowercased()
                    if !["jpg", "jpeg", "heic", "heif"].contains(ext) { return false }
                case .highMP:
                    if item.megapixels < 24.0 { return false }
                }
            case .bursts:
                switch criteria.burstSubFilter {
                case .all: break
                case .native: if item.burstKind != .nativeAppleBurst { return false }
                case .rapidFire: if item.burstKind != .cameraRapidFire { return false }
                }
            case .standaloneRaw:
                switch criteria.standaloneRawSubFilter {
                case .all: break
                case .dngProRaw:
                    if item.fileExtension.caseInsensitiveCompare("DNG") != .orderedSame { return false }
                case .cameraRaw:
                    if item.fileExtension.caseInsensitiveCompare("DNG") == .orderedSame { return false }
                }
            }

            // NAS filter
            switch criteria.nasFilter {
            case .all: break
            case .backedUpOnly: if !item.nasBackupVerified { return false }
            case .notBackedUp: if item.nasBackupVerified { return false }
            }

            // Extension & Year chips
            if let extFilter = criteria.extensionFilter, !extFilter.isEmpty {
                if item.fileExtension.caseInsensitiveCompare(extFilter) != .orderedSame { return false }
            }
            if let yearFilter = criteria.yearFilter {
                if item.year != yearFilter { return false }
            }

            // Guardrail toggles
            if criteria.hideEdited && item.hasUserAdjustments { return false }
            if criteria.hideFavorites && item.isFavorite { return false }

            // Cull filter
            let dec = effectiveDecision(for: item, decisions: decisions, frameDecisions: frameDecisions)
            switch criteria.cullFilter {
            case .all: break
            case .undecided: if dec != .undecided { return false }
            case .queued: if !dec.isQueuedForExecution { return false }
            case .kept: if dec != .keep { return false }
            }

            // Search query
            if !query.isEmpty {
                let inFile = item.filename.lowercased().contains(query)
                let inCompanion = item.companionFilename?.lowercased().contains(query) ?? false
                let inAlbum = item.albums.contains { $0.title.lowercased().contains(query) }
                let inExt = item.fileExtension.lowercased().contains(query)
                let inCaption = item.caption?.lowercased().contains(query) ?? false
                let inKW = item.keywords.contains { $0.lowercased().contains(query) }
                if !(inFile || inCompanion || inAlbum || inExt || inCaption || inKW) {
                    return false
                }
            }

            return true
        }

        return filtered.sorted { a, b in
            switch criteria.sortOption {
            case .largestFirst:
                if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            case .mostReclaimable:
                let ra = a.defaultReclaimableBytes(preset: preset)
                let rb = b.defaultReclaimableBytes(preset: preset)
                if ra != rb { return ra > rb }
            case .highestBitrateOrMP:
                let va = a.category == .hugeVideos ? a.bitrateMbps : a.megapixels
                let vb = b.category == .hugeVideos ? b.bitrateMbps : b.megapixels
                if va != vb { return va > vb }
            case .mostFrames:
                if a.burstFrames.count != b.burstFrames.count { return a.burstFrames.count > b.burstFrames.count }
            case .longestDuration:
                if a.durationSec != b.durationSec { return a.durationSec > b.durationSec }
            case .newestFirst:
                let ta = a.creationDate?.timeIntervalSince1970 ?? 0
                let tb = b.creationDate?.timeIntervalSince1970 ?? 0
                if ta != tb { return ta > tb }
            case .oldestFirst:
                let ta = a.creationDate?.timeIntervalSince1970 ?? Double.greatestFiniteMagnitude
                let tb = b.creationDate?.timeIntervalSince1970 ?? Double.greatestFiniteMagnitude
                if ta != tb { return ta < tb }
            case .filenameAsc:
                let cmp = a.filename.localizedCaseInsensitiveCompare(b.filename)
                if cmp != .orderedSame { return cmp == .orderedAscending }
            }
            return a.id < b.id
        }
    }

    public static func effectiveDecision(
        for item: MediaItem,
        decisions: [String: CullDecision],
        frameDecisions: [String: [String: CullDecision]]
    ) -> CullDecision {
        if item.category == .bursts, let fMap = frameDecisions[item.id] {
            if fMap.values.contains(.delete) { return .delete }
            if fMap.values.contains(.keep) && decisions[item.id] == nil { return .keep }
        }
        return decisions[item.id] ?? .undecided
    }

    public static func computeBreakdowns(
        items: [MediaItem]
    ) -> (byExtension: [BreakdownBucket], byYear: [BreakdownBucket]) {
        var extMap: [String: (Int, Int64)] = [:]
        var yearMap: [Int: (Int, Int64)] = [:]

        for item in items {
            let e = extMap[item.fileExtension] ?? (0, 0)
            extMap[item.fileExtension] = (e.0 + 1, e.1 + item.totalBytes)
            if let y = item.year {
                let cur = yearMap[y] ?? (0, 0)
                yearMap[y] = (cur.0 + 1, cur.1 + item.totalBytes)
            }
        }

        let byExt = extMap
            .map { BreakdownBucket(key: $0.key, label: $0.key, count: $0.value.0, bytes: $0.value.1) }
            .sorted { $0.bytes > $1.bytes }
            .prefix(7)

        let byYear = yearMap
            .map { BreakdownBucket(key: String($0.key), label: String($0.key), count: $0.value.0, bytes: $0.value.1) }
            .sorted { Int($0.key)! > Int($1.key)! }
            .prefix(7)

        return (Array(byExt), Array(byYear))
    }

    public static func summarizeQueue(
        items: [MediaItem],
        decisions: [String: CullDecision],
        frameDecisions: [String: [String: CullDecision]] = [:],
        preset: DownscalePreset
    ) -> QueueSummary {
        var summary = QueueSummary()
        for item in items {
            if item.category == .bursts {
                let fMap = frameDecisions[item.id] ?? [:]
                let itemDec = decisions[item.id] ?? .undecided
                if itemDec == .stageAlbum {
                    summary.stageAlbumCount += 1
                    continue
                }
                let delFrames = item.burstFrames.filter { frame in
                    fMap[frame.id] == .delete || (itemDec == .delete && fMap[frame.id] != .keep)
                }
                if !delFrames.isEmpty {
                    summary.burstFrameDeleteCount += delFrames.count
                    summary.estimatedBytesReclaimed += delFrames.reduce(Int64(0)) { $0 + $1.bytes }
                    let edited = delFrames.filter(\.hasUserAdjustments).count
                    summary.skippedEditedCount += edited
                    let nasBacked = delFrames.filter { $0.nasBackupPath != nil }.count
                    summary.nasBackedUpQueuedCount += nasBacked
                    summary.notBackedUpQueuedCount += (delFrames.count - nasBacked)
                }
                continue
            }

            guard let dec = decisions[item.id], dec.isQueuedForExecution else { continue }
            if item.hasUserAdjustments && dec.isDestructiveOrReplacing {
                summary.skippedEditedCount += 1
            }
            if item.nasBackupVerified {
                summary.nasBackedUpQueuedCount += 1
            } else {
                summary.notBackedUpQueuedCount += 1
            }
            summary.estimatedBytesReclaimed += item.reclaimableBytes(for: dec, preset: preset)

            switch dec {
            case .stripRaw: summary.stripRawCount += 1
            case .downscale: summary.downscaleCount += 1
            case .delete: summary.deleteCount += 1
            case .archiveAndDelete: summary.archiveAndDeleteCount += 1
            case .archiveOnly: summary.archiveOnlyCount += 1
            case .stageAlbum: summary.stageAlbumCount += 1
            case .undecided, .keep: break
            }
        }
        return summary
    }

    public static func buildExecutionPlan(
        items: [MediaItem],
        decisions: [String: CullDecision],
        frameDecisions: [String: [String: CullDecision]] = [:],
        options: ActionExecutionOptions
    ) -> ExecutionPlan {
        var actions: [PlannedAction] = []
        var skipped: [ActionItemOutcome] = []

        let sortedItems = items.sorted { $0.totalBytes > $1.totalBytes }
        for item in sortedItems {
            if item.category == .bursts {
                let itemDec = decisions[item.id] ?? .undecided
                let fMap = frameDecisions[item.id] ?? [:]

                if itemDec == .stageAlbum {
                    actions.append(PlannedAction(
                        id: item.id,
                        item: item,
                        decision: .stageAlbum,
                        targetBurstFrameIds: item.burstFrames.map(\.id),
                        estimatedBytesReclaimed: 0
                    ))
                    continue
                }

                let targetFrames = item.burstFrames.filter { frame in
                    fMap[frame.id] == .delete || (itemDec == .delete && fMap[frame.id] != .keep)
                }
                guard !targetFrames.isEmpty else { continue }

                var allowedFrames: [BurstFrame] = []
                for frame in targetFrames {
                    if !frame.canDelete {
                        skipped.append(ActionItemOutcome(
                            id: frame.id, filename: frame.filename,
                            action: .delete, status: .skipped,
                            detail: "Asset cannot be deleted (read-only/shared)."
                        ))
                        continue
                    }
                    if frame.hasUserAdjustments && !options.allowEdited {
                        skipped.append(ActionItemOutcome(
                            id: frame.id, filename: frame.filename,
                            action: .delete, status: .skipped,
                            detail: "Skipped edited burst frame (enable 'Include edited items' to override)."
                        ))
                        continue
                    }
                    allowedFrames.append(frame)
                }
                guard !allowedFrames.isEmpty else { continue }

                if options.canary {
                    let single = allowedFrames[0]
                    actions.append(PlannedAction(
                        id: item.id,
                        item: item,
                        decision: .delete,
                        targetBurstFrameIds: [single.id],
                        estimatedBytesReclaimed: single.bytes
                    ))
                    break
                } else {
                    actions.append(PlannedAction(
                        id: item.id,
                        item: item,
                        decision: .delete,
                        targetBurstFrameIds: allowedFrames.map(\.id),
                        estimatedBytesReclaimed: allowedFrames.reduce(Int64(0)) { $0 + $1.bytes }
                    ))
                }
                continue
            }

            guard let dec = decisions[item.id], dec.isQueuedForExecution else { continue }

            // Category compatibility validation
            if dec == .stripRaw && item.category != .rawPlusJpeg {
                skipped.append(ActionItemOutcome(
                    id: item.id, filename: item.filename,
                    action: dec, status: .skipped,
                    detail: "Strip RAW applies only to RAW+JPEG pairs."
                ))
                continue
            }
            if dec == .downscale && !(item.category == .largePhotos || item.category == .standaloneRaw) {
                skipped.append(ActionItemOutcome(
                    id: item.id, filename: item.filename,
                    action: dec, status: .skipped,
                    detail: "Downscale applies only to Large Photos or Standalone RAWs."
                ))
                continue
            }
            if dec.isDestructiveOrReplacing && !item.canDelete {
                skipped.append(ActionItemOutcome(
                    id: item.id, filename: item.filename,
                    action: dec, status: .skipped,
                    detail: "Asset cannot be deleted (read-only/shared)."
                ))
                continue
            }
            if dec.isDestructiveOrReplacing && item.hasUserAdjustments && !options.allowEdited {
                skipped.append(ActionItemOutcome(
                    id: item.id, filename: item.filename,
                    action: dec, status: .skipped,
                    detail: "Skipped edited item (enable 'Include edited items' to override)."
                ))
                continue
            }
            if dec == .downscale && item.isLivePhoto && !options.allowLivePhotos {
                skipped.append(ActionItemOutcome(
                    id: item.id, filename: item.filename,
                    action: dec, status: .skipped,
                    detail: "Skipped Live Photo to preserve motion video."
                ))
                continue
            }

            actions.append(PlannedAction(
                id: item.id,
                item: item,
                decision: dec,
                estimatedBytesReclaimed: item.reclaimableBytes(for: dec, preset: options.downscalePreset)
            ))

            if options.canary && actions.count >= 1 {
                break
            }
        }

        return ExecutionPlan(actions: actions, skippedOutcomes: skipped)
    }
}
