import Foundation
import UniformTypeIdentifiers

// MARK: - Pairing Engine Inputs

public struct RawAssetCandidate: Sendable, Hashable {
    public let id: String
    public let filename: String
    public let uti: String
    public let creationDate: Date?
    public let bytes: Int64
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isFavorite: Bool
    public let isHidden: Bool
    public let hasUserAdjustments: Bool
    public let isLivePhoto: Bool
    public let hasLocation: Bool
    public let caption: String?
    public let keywords: [String]
    public let albums: [AlbumRef]
    public let canDelete: Bool

    public init(
        id: String,
        filename: String,
        uti: String,
        creationDate: Date?,
        bytes: Int64,
        pixelWidth: Int,
        pixelHeight: Int,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        hasUserAdjustments: Bool = false,
        isLivePhoto: Bool = false,
        hasLocation: Bool = false,
        caption: String? = nil,
        keywords: [String] = [],
        albums: [AlbumRef] = [],
        canDelete: Bool = true
    ) {
        self.id = id
        self.filename = filename
        self.uti = uti
        self.creationDate = creationDate
        self.bytes = bytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasUserAdjustments = hasUserAdjustments
        self.isLivePhoto = isLivePhoto
        self.hasLocation = hasLocation
        self.caption = caption
        self.keywords = keywords
        self.albums = albums
        self.canDelete = canDelete
    }
}

public struct ImageIndexEntry: Sendable, Hashable {
    public let id: String
    public let filename: String
    public let uti: String?
    public let creationDate: Date?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isFavorite: Bool
    public let isScreenshot: Bool
    public let hasUserAdjustments: Bool
    public let hasLocation: Bool
    public let caption: String?
    public let keywords: [String]
    public let albums: [AlbumRef]

    public init(
        id: String,
        filename: String,
        uti: String? = nil,
        creationDate: Date?,
        pixelWidth: Int,
        pixelHeight: Int,
        isFavorite: Bool = false,
        isScreenshot: Bool = false,
        hasUserAdjustments: Bool = false,
        hasLocation: Bool = false,
        caption: String? = nil,
        keywords: [String] = [],
        albums: [AlbumRef] = []
    ) {
        self.id = id
        self.filename = filename
        self.uti = uti
        self.creationDate = creationDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isFavorite = isFavorite
        self.isScreenshot = isScreenshot
        self.hasUserAdjustments = hasUserAdjustments
        self.hasLocation = hasLocation
        self.caption = caption
        self.keywords = keywords
        self.albums = albums
    }
}

public struct UnstackedMatch: Sendable, Hashable {
    public let raw: RawAssetCandidate
    public let jpeg: ImageIndexEntry
    public let reason: String
    public let confidence: MatchConfidence
    public let timeDeltaSec: Double
    public let metadataToSync: [String]

    public init(
        raw: RawAssetCandidate,
        jpeg: ImageIndexEntry,
        reason: String,
        confidence: MatchConfidence,
        timeDeltaSec: Double,
        metadataToSync: [String]
    ) {
        self.raw = raw
        self.jpeg = jpeg
        self.reason = reason
        self.confidence = confidence
        self.timeDeltaSec = timeDeltaSec
        self.metadataToSync = metadataToSync
    }
}

// MARK: - Pairing Engine

public enum PairingEngine {
    public static let rawExtensions: Set<String> = [
        "arw", "nef", "nrw", "raf", "cr2", "cr3", "crw", "dng",
        "orf", "rw2", "pef", "srw", "rwl", "iiq", "3fr", "fff",
        "mrw", "erf", "x3f"
    ]

    public static let compressedPhotoExtensions: Set<String> = [
        "jpg", "jpeg", "heic", "heif"
    ]

    public static let largeCandidateExtensions: Set<String> = [
        "tif", "tiff", "png", "bmp", "psd", "heif"
    ]

    public static func isRawUTI(_ uti: String?, filename: String?) -> Bool {
        if let uti, let type = UTType(uti), type.conforms(to: .rawImage) {
            return true
        }
        if let filename {
            let ext = (filename as NSString).pathExtension.lowercased()
            if rawExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    public static func isCompressedPhotoUTI(_ uti: String?, filename: String?) -> Bool {
        if let uti, let type = UTType(uti) {
            if type.conforms(to: .jpeg) || type.conforms(to: .heic) || type.conforms(to: .heif) {
                return true
            }
        }
        if let filename {
            let ext = (filename as NSString).pathExtension.lowercased()
            if compressedPhotoExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    public static func normalizedStem(_ filename: String) -> String {
        let base = (filename as NSString).lastPathComponent
        let withoutExt = (base as NSString).deletingPathExtension
        return withoutExt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func resolutionLabel(width: Int, height: Int) -> String {
        let longEdge = max(width, height)
        let shortEdge = min(width, height)
        if longEdge == 0 || shortEdge == 0 { return "—" }
        if longEdge >= 7200 || shortEdge >= 4000 { return "8K" }
        if longEdge >= 3600 || shortEdge >= 2000 { return "4K" }
        if longEdge >= 2500 || shortEdge >= 1400 { return "2.7K" }
        if longEdge >= 1800 || shortEdge >= 1000 { return "1080p" }
        if longEdge >= 1200 || shortEdge >= 700 { return "720p" }
        return "SD"
    }

    public static func isLargeDownscalablePhoto(
        bytes: Int64,
        pixelWidth: Int,
        pixelHeight: Int,
        isRaw: Bool,
        minMB: Int,
        minMP: Double = 24.0,
        minMBWithMP: Int = 8
    ) -> Bool {
        guard !isRaw, bytes > 0 else { return false }
        if minMB <= 0 { return true }
        let mp = (Double(pixelWidth) * Double(pixelHeight)) / 1_000_000.0
        if bytes >= Int64(minMB) * 1_000_000 {
            return true
        }
        if mp >= minMP && bytes >= Int64(minMBWithMP) * 1_000_000 {
            return true
        }
        return false
    }

    public static func aspectRatiosMatch(
        w1: Int, h1: Int,
        w2: Int, h2: Int,
        tolerance: Double = 0.02
    ) -> Bool {
        guard w1 > 0, h1 > 0, w2 > 0, h2 > 0 else { return true }
        let r1 = Double(max(w1, h1)) / Double(min(w1, h1))
        let r2 = Double(max(w2, h2)) / Double(min(w2, h2))
        return abs(r1 - r2) / max(r1, r2) <= tolerance
    }

    /// Pairs unstacked RAW assets with non-RAW JPEG/HEIC partners using strict stem + timestamp rules.
    /// Never matches by filename stem alone (prevents false matches from camera counter rollovers).
    public static func pairUnstackedRawAssets(
        raws: [RawAssetCandidate],
        nonRawImages: [ImageIndexEntry]
    ) -> (pairs: [UnstackedMatch], standalone: [RawAssetCandidate]) {
        // Index non-RAW, non-screenshot images by exact stem AND by prefix buckets (for derived exports like DSC01234-Enhanced.jpg)
        var byExactStem: [String: [ImageIndexEntry]] = [:]
        var byPrefix4: [String: [ImageIndexEntry]] = [:]

        for img in nonRawImages where !img.isScreenshot {
            // Only pair with JPEG/HEIC compressed partners (not TIFF/PNG screenshots)
            if !isCompressedPhotoUTI(img.uti, filename: img.filename) { continue }
            let stem = normalizedStem(img.filename)
            guard !stem.isEmpty else { continue }
            byExactStem[stem, default: []].append(img)
            if stem.count >= 4 {
                let pfx = String(stem.prefix(4))
                byPrefix4[pfx, default: []].append(img)
            }
        }

        struct ScoredCandidate {
            let rawIdx: Int
            let jpeg: ImageIndexEntry
            let reason: String
            let confidence: MatchConfidence
            let deltaSec: Double
            let rank: Int // lower is better
        }

        var scored: [ScoredCandidate] = []
        for (rawIdx, raw) in raws.enumerated() {
            guard let rawDate = raw.creationDate else { continue }
            let rawStem = normalizedStem(raw.filename)
            guard !rawStem.isEmpty else { continue }

            // Exact stem matches (high confidence within ±120s, medium confidence timezone hour shift)
            if let exacts = byExactStem[rawStem] {
                for jpeg in exacts {
                    guard let jpegDate = jpeg.creationDate else { continue }
                    let dt = abs(rawDate.timeIntervalSince(jpegDate))
                    if dt <= 120.0 {
                        scored.append(ScoredCandidate(
                            rawIdx: rawIdx, jpeg: jpeg,
                            reason: "stem_and_time", confidence: .high,
                            deltaSec: dt, rank: 0
                        ))
                    } else if dt <= 50_400.0 {
                        let rem = dt.truncatingRemainder(dividingBy: 3600.0)
                        let nearHour = min(rem, 3600.0 - rem) <= 10.0
                        if nearHour && aspectRatiosMatch(w1: raw.pixelWidth, h1: raw.pixelHeight, w2: jpeg.pixelWidth, h2: jpeg.pixelHeight) {
                            scored.append(ScoredCandidate(
                                rawIdx: rawIdx, jpeg: jpeg,
                                reason: "timezone_shift", confidence: .medium,
                                deltaSec: dt, rank: 1
                            ))
                        }
                    }
                }
            }

            // Derived export matches (e.g., DSC04112-Enhanced.jpg within ±5s and matching aspect ratio)
            if rawStem.count >= 4, let bucket = byPrefix4[String(rawStem.prefix(4))] {
                let dashPrefix = rawStem + "-"
                let underPrefix = rawStem + "_"
                for jpeg in bucket {
                    guard let jpegDate = jpeg.creationDate else { continue }
                    let jStem = normalizedStem(jpeg.filename)
                    guard jStem.hasPrefix(dashPrefix) || jStem.hasPrefix(underPrefix) else { continue }
                    let dt = abs(rawDate.timeIntervalSince(jpegDate))
                    if dt <= 5.0 && aspectRatiosMatch(w1: raw.pixelWidth, h1: raw.pixelHeight, w2: jpeg.pixelWidth, h2: jpeg.pixelHeight) {
                        scored.append(ScoredCandidate(
                            rawIdx: rawIdx, jpeg: jpeg,
                            reason: "derived_export", confidence: .medium,
                            deltaSec: dt, rank: 2
                        ))
                    }
                }
            }
        }

        // Greedy 1-to-1 best match (rank asc, time delta asc, deterministic ID tie-break)
        scored.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.deltaSec != b.deltaSec { return a.deltaSec < b.deltaSec }
            return raws[a.rawIdx].id < raws[b.rawIdx].id
        }

        var usedRawIndices: Set<Int> = []
        var usedJpegIds: Set<String> = []
        var pairs: [UnstackedMatch] = []

        for c in scored {
            guard !usedRawIndices.contains(c.rawIdx), !usedJpegIds.contains(c.jpeg.id) else { continue }
            usedRawIndices.insert(c.rawIdx)
            usedJpegIds.insert(c.jpeg.id)
            let raw = raws[c.rawIdx]
            let syncFlags = computeMetadataToSync(raw: raw, jpeg: c.jpeg)
            pairs.append(UnstackedMatch(
                raw: raw,
                jpeg: c.jpeg,
                reason: c.reason,
                confidence: c.confidence,
                timeDeltaSec: c.deltaSec,
                metadataToSync: syncFlags
            ))
        }

        var standalone: [RawAssetCandidate] = []
        for (idx, raw) in raws.enumerated() where !usedRawIndices.contains(idx) {
            standalone.append(raw)
        }
        return (pairs, standalone)
    }

    public static func computeMetadataToSync(raw: RawAssetCandidate, jpeg: ImageIndexEntry) -> [String] {
        var flags: [String] = []
        if raw.isFavorite && !jpeg.isFavorite {
            flags.append("favorite")
        }
        if raw.hasLocation && !jpeg.hasLocation {
            flags.append("location")
        }
        let jpegAlbumIds = Set(jpeg.albums.map(\.id))
        let missingAlbums = raw.albums.filter { !jpegAlbumIds.contains($0.id) }
        if !missingAlbums.isEmpty {
            flags.append(missingAlbums.count == 1 ? "album" : "albums:\(missingAlbums.count)")
        }
        if let rc = raw.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !rc.isEmpty {
            let jc = jpeg.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if jc.isEmpty { flags.append("caption") }
        }
        let jpegKW = Set(jpeg.keywords.map { $0.lowercased() })
        let missingKW = raw.keywords.filter { !jpegKW.contains($0.lowercased()) }
        if !missingKW.isEmpty {
            flags.append("keywords:\(missingKW.count)")
        }
        return flags
    }

    /// Assigns deterministic `duplicateGroupId` to videos: first exact SHA-256 matches (>=2 items),
    /// then metadata fallback sharing exact original byte size, identical pixel dimensions,
    /// and duration within ±0.25s.
    public static func groupDuplicateVideos(_ videos: [MediaItem]) -> [MediaItem] {
        var result = videos
        var pathCounts: [String: Int] = [:]
        for v in result where v.category == .hugeVideos {
            if let p = v.nasBackupPath, !p.isEmpty {
                pathCounts[p, default: 0] += 1
            }
        }

        // Pass 1: SHA-256 exact match (only for videos independently bound to distinct NAS paths)
        var bySha: [String: [Int]] = [:]
        for idx in result.indices {
            result[idx].duplicateGroupId = nil
            let v = result[idx]
            guard v.category == .hugeVideos else { continue }
            guard let p = v.nasBackupPath, !p.isEmpty, pathCounts[p] == 1 else {
                // Missing or shared NAS file binding — not independent SHA-256 evidence
                continue
            }
            if let sha = v.nasSha256, !sha.isEmpty {
                bySha[sha, default: []].append(idx)
            }
        }

        // Pass 1: SHA-256 exact match
        for sha in bySha.keys.sorted() {
            let indices = bySha[sha] ?? []
            guard indices.count >= 2 else { continue }
            let gid = "sha:\(sha.prefix(12))"
            for ci in indices {
                result[ci].duplicateGroupId = gid
            }
        }

        // Pass 2: Metadata fallback for ungrouped videos
        var buckets: [String: [Int]] = [:]
        for idx in result.indices where result[idx].duplicateGroupId == nil {
            let v = result[idx]
            guard v.category == .hugeVideos, v.primaryBytes > 0, v.pixelWidth > 0, v.pixelHeight > 0 else { continue }
            let key = "\(v.primaryBytes)_\(v.pixelWidth)x\(v.pixelHeight)"
            buckets[key, default: []].append(idx)
        }

        func assignMetadataGroup(cluster: [Int], in items: inout [MediaItem], counter: inout Int) {
            guard cluster.count >= 2 else { return }
            let knownShas = Set(cluster.compactMap { idx -> String? in
                guard let s = items[idx].nasSha256, !s.isEmpty else { return nil }
                return s
            })
            guard knownShas.count <= 1 else { return }
            let gid = "dup-\(counter)"
            counter += 1
            for ci in cluster { items[ci].duplicateGroupId = gid }
        }

        var groupCounter = 1
        for (_, indices) in buckets.sorted(by: { $0.key < $1.key }) where indices.count >= 2 {
            let sortedByDur = indices.sorted { result[$0].durationSec < result[$1].durationSec }
            var cluster: [Int] = [sortedByDur[0]]
            for pos in 1..<sortedByDur.count {
                let prev = result[sortedByDur[pos - 1]]
                let curr = result[sortedByDur[pos]]
                if abs(curr.durationSec - prev.durationSec) <= 0.25 {
                    cluster.append(sortedByDur[pos])
                } else {
                    assignMetadataGroup(cluster: cluster, in: &result, counter: &groupCounter)
                    cluster = [sortedByDur[pos]]
                }
            }
            assignMetadataGroup(cluster: cluster, in: &result, counter: &groupCounter)
        }
        return result
    }

    // MARK: - Same-Stem Sibling Detection

    public struct SiblingIndex: Sendable {
        private struct TimedEntry: Sendable {
            let timestamp: TimeInterval
            let entry: ImageIndexEntry
        }

        private let sortedByTime: [TimedEntry]

        public init(entries: [ImageIndexEntry]) {
            var timed: [TimedEntry] = []
            timed.reserveCapacity(entries.count)
            for entry in entries where !entry.isScreenshot {
                guard let date = entry.creationDate else { continue }
                timed.append(TimedEntry(timestamp: date.timeIntervalSince1970, entry: entry))
            }
            timed.sort { $0.timestamp < $1.timestamp }
            self.sortedByTime = timed
        }

        public func matches(
            forId targetId: String,
            filename: String,
            creationDate: Date?
        ) -> [(entry: ImageIndexEntry, reason: String)] {
            guard let targetDate = creationDate, !sortedByTime.isEmpty else { return [] }
            let targetTs = targetDate.timeIntervalSince1970
            let lowTs = targetTs - 120.0
            let highTs = targetTs + 120.0

            // Binary search for lower bound of [targetTs - 120, targetTs + 120]
            var lo = 0
            var hi = sortedByTime.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if sortedByTime[mid].timestamp < lowTs {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }

            var window: [ImageIndexEntry] = []
            var idx = lo
            while idx < sortedByTime.count && sortedByTime[idx].timestamp <= highTs {
                window.append(sortedByTime[idx].entry)
                idx += 1
            }
            guard !window.isEmpty else { return [] }

            return PairingEngine.findSiblingEntries(
                forId: targetId,
                filename: filename,
                creationDate: targetDate,
                candidates: window
            )
        }
    }

    /// Finds related library versions sharing the same normalized stem within ±120s (or derived `-`/`_` export within ±5s).
    /// Requires non-nil creation dates on both sides to prevent camera counter rollover false positives (e.g., IMG_0042 from other years).
    /// Intentionally does NOT require matching aspect ratios so cropped sibling exports remain discoverable.
    public static func findSiblingEntries(
        forId targetId: String,
        filename: String,
        creationDate: Date?,
        candidates: [ImageIndexEntry]
    ) -> [(entry: ImageIndexEntry, reason: String)] {
        guard let targetDate = creationDate else { return [] }
        let targetStem = normalizedStem(filename)
        guard !targetStem.isEmpty else { return [] }

        var matchedById: [String: (entry: ImageIndexEntry, reason: String, delta: Double)] = [:]
        for cand in candidates {
            guard cand.id != targetId, !cand.isScreenshot else { continue }
            guard let candDate = cand.creationDate else { continue }
            let candStem = normalizedStem(cand.filename)
            guard !candStem.isEmpty else { continue }
            let dt = abs(targetDate.timeIntervalSince(candDate))

            var matchReason: String? = nil
            if candStem == targetStem && dt <= 120.0 {
                matchReason = "same_stem_time"
            } else if min(targetStem.count, candStem.count) >= 4 && dt <= 5.0 {
                let targetIsDerived = targetStem.hasPrefix(candStem + "-") || targetStem.hasPrefix(candStem + "_")
                let candIsDerived = candStem.hasPrefix(targetStem + "-") || candStem.hasPrefix(targetStem + "_")
                if targetIsDerived || candIsDerived {
                    matchReason = "derived_export"
                }
            }

            if let reason = matchReason {
                if let existing = matchedById[cand.id] {
                    if reason == "same_stem_time" && existing.reason != "same_stem_time" {
                        matchedById[cand.id] = (cand, reason, dt)
                    }
                } else {
                    matchedById[cand.id] = (cand, reason, dt)
                }
            }
        }

        return matchedById.values
            .sorted { a, b in
                let aComp = isCompressedPhotoUTI(a.entry.uti, filename: a.entry.filename)
                let bComp = isCompressedPhotoUTI(b.entry.uti, filename: b.entry.filename)
                if aComp != bComp { return aComp }
                if a.delta != b.delta { return a.delta < b.delta }
                return a.entry.id < b.entry.id
            }
            .map { ($0.entry, $0.reason) }
    }

    public static func siblingComparisonNote(primary: MediaItem, sibling: SiblingAssetRef) -> String {
        if primary.pixelWidth > 0, primary.pixelHeight > 0,
           sibling.pixelWidth > 0, sibling.pixelHeight > 0,
           (sibling.pixelWidth != primary.pixelWidth || sibling.pixelHeight != primary.pixelHeight) {
            let sibMP = String(format: "%.1f", sibling.megapixels)
            let priMP = String(format: "%.1f", primary.megapixels)
            if !aspectRatiosMatch(w1: primary.pixelWidth, h1: primary.pixelHeight, w2: sibling.pixelWidth, h2: sibling.pixelHeight) {
                return "Different crop & resolution (\(sibMP) MP vs \(priMP) MP) — may have different edits. Compare before deleting."
            }
            return "Different resolution (\(sibMP) MP vs \(priMP) MP) — may have different edits. Compare before deleting."
        }
        if primary.hasUserAdjustments != sibling.hasUserAdjustments {
            return "Edit state differs — compare before deleting."
        }
        let deltaLabel: String = {
            if let pDate = primary.creationDate, let sDate = sibling.creationDate {
                let dt = Int(abs(pDate.timeIntervalSince(sDate)).rounded())
                if dt > 0 { return " (\(dt)s apart)" }
            }
            return ""
        }()
        if sibling.matchReason == "derived_export" {
            return "Derived export match\(deltaLabel) — compare before deleting."
        }
        if !deltaLabel.isEmpty {
            return "Same stem\(deltaLabel) — compare before deleting."
        }
        return "Same stem & capture time — compare before deleting."
    }
}
