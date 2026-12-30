import Foundation

public struct UnraidFileRecord: Codable, Hashable, Sendable {
    public let relPath: String
    public let filename: String
    public let bytes: Int64
    public let sha256: String
    public let dhash: String?
    public let sharpness: Double?
    public let qualityScore: Double?
    public let facesCount: Int?
    public let eyesOpenScore: Double?
    public let exactDupGroupId: String?
    public let nearDupGroupId: String?

    public init(
        relPath: String,
        filename: String,
        bytes: Int64,
        sha256: String,
        dhash: String? = nil,
        sharpness: Double? = nil,
        qualityScore: Double? = nil,
        facesCount: Int? = nil,
        eyesOpenScore: Double? = nil,
        exactDupGroupId: String? = nil,
        nearDupGroupId: String? = nil
    ) {
        self.relPath = relPath
        self.filename = filename
        self.bytes = bytes
        self.sha256 = sha256
        self.dhash = dhash
        self.sharpness = sharpness
        self.qualityScore = qualityScore
        self.facesCount = facesCount
        self.eyesOpenScore = eyesOpenScore
        self.exactDupGroupId = exactDupGroupId
        self.nearDupGroupId = nearDupGroupId
    }
}

public struct UnraidIndexSnapshot: Codable, Sendable {
    public let version: Int
    public let generatedAt: String
    public let gpuName: String
    public let deviceMode: String
    public let totalFiles: Int
    public let exactDupGroups: Int
    public let nearDupGroups: Int
    public let files: [UnraidFileRecord]

    public init(
        version: Int = 1,
        generatedAt: String,
        gpuName: String,
        deviceMode: String,
        totalFiles: Int,
        exactDupGroups: Int,
        nearDupGroups: Int,
        files: [UnraidFileRecord]
    ) {
        self.version = version
        self.generatedAt = generatedAt
        self.gpuName = gpuName
        self.deviceMode = deviceMode
        self.totalFiles = totalFiles
        self.exactDupGroups = exactDupGroups
        self.nearDupGroups = nearDupGroups
        self.files = files
    }
}

/// Fast O(1) read-only lookup index built by Unraid's RTX A4000 indexer (`UnraidIndexer/indexer.py`).
/// Upgrades PhotoSweep from date+size NAS matching to true cryptographic SHA-256 verification,
/// exact/near duplicate detection, and GPU focus/face-weighted burst keeper ranking.
public final class UnraidIndex: Sendable {
    public let snapshot: UnraidIndexSnapshot
    private let byRelPath: [String: UnraidFileRecord]
    private let byDayNameBytes: [String: UnraidFileRecord]
    private let ambiguousDayNameBytes: Set<String>
    private let byNameBytes: [String: UnraidFileRecord]
    private let ambiguousNameBytes: Set<String>

    private struct UnraidIndexHeader: Decodable {
        let version: Int
        let deviceMode: String
        let totalFiles: Int
    }

    private static func dayKey(for date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func formatSummary(deviceMode: String, totalFiles: Int) -> String {
        let gpuShort = deviceMode.hasPrefix("cuda:") ? String(deviceMode.dropFirst(5)) : "CPU"
        return "A4000 Index: \(totalFiles) files (\(gpuShort))"
    }

    public init(snapshot: UnraidIndexSnapshot) {
        self.snapshot = snapshot
        var rp: [String: UnraidFileRecord] = [:]
        var dnb: [String: UnraidFileRecord] = [:]
        var ambDnb: Set<String> = []
        var nb: [String: UnraidFileRecord] = [:]
        var ambNb: Set<String> = []
        rp.reserveCapacity(snapshot.files.count)
        dnb.reserveCapacity(snapshot.files.count)
        nb.reserveCapacity(snapshot.files.count)

        for rec in snapshot.files {
            rp[rec.relPath] = rec
            let lowerName = rec.filename.lowercased()
            let parts = rec.relPath.split(separator: "/")
            if parts.count >= 4 {
                let dayKey = "\(parts[0])/\(parts[1])/\(parts[2])"
                let dKey = "\(dayKey)|\(lowerName)|\(rec.bytes)"
                if ambDnb.contains(dKey) {
                    // Already ambiguous
                } else if dnb[dKey] != nil {
                    dnb.removeValue(forKey: dKey)
                    ambDnb.insert(dKey)
                } else {
                    dnb[dKey] = rec
                }
            }
            let nKey = "\(lowerName)|\(rec.bytes)"
            if ambNb.contains(nKey) {
                // Already ambiguous
            } else if nb[nKey] != nil {
                nb.removeValue(forKey: nKey)
                ambNb.insert(nKey)
            } else {
                nb[nKey] = rec
            }
        }
        self.byRelPath = rp
        self.byDayNameBytes = dnb
        self.ambiguousDayNameBytes = ambDnb
        self.byNameBytes = nb
        self.ambiguousNameBytes = ambNb
    }

    public static func load(from path: String) -> UnraidIndex? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              let snap = try? JSONDecoder().decode(UnraidIndexSnapshot.self, from: data)
        else {
            return nil
        }
        return UnraidIndex(snapshot: snap)
    }

    public static func loadSummaryLabel(from path: String) -> String? {
        guard FileManager.default.fileExists(atPath: path),
              let fh = FileHandle(forReadingAtPath: path)
        else {
            return nil
        }
        defer { try? fh.close() }
        if let prefixData = try? fh.read(upToCount: 4096),
           let prefix = String(data: prefixData, encoding: .utf8),
           let filesRange = prefix.range(of: "\"files\"")
        {
            var head = prefix[..<filesRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if head.hasSuffix(",") {
                head.removeLast()
            }
            head.append("}")
            if let headData = head.data(using: .utf8),
               let header = try? JSONDecoder().decode(UnraidIndexHeader.self, from: headData)
            {
                return Self.formatSummary(deviceMode: header.deviceMode, totalFiles: header.totalFiles)
            }
        }
        return load(from: path)?.summaryLabel
    }

    public var summaryLabel: String {
        Self.formatSummary(deviceMode: snapshot.deviceMode, totalFiles: snapshot.totalFiles)
    }

    /// Looks up the exact record corresponding to a file already matched on the mounted NAS tree.
    public func record(forNasPath path: String, nasRootPath: String, expectedBytes: Int64) -> UnraidFileRecord? {
        var root = nasRootPath
        while root.hasSuffix("/") && root.count > 1 {
            root.removeLast()
        }
        let prefix = root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let relPath = String(path.dropFirst(prefix.count))
        guard let rec = byRelPath[relPath] else { return nil }
        guard expectedBytes <= 0 || rec.bytes == expectedBytes else { return nil }
        return rec
    }

    public func find(filename: String, creationDate: Date?, expectedBytes: Int64) -> UnraidFileRecord? {
        guard expectedBytes > 0 else { return nil }
        let lowerName = filename.lowercased()
        if let date = creationDate {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone.current
            // Same-day exact match wins unambiguously; ambiguous same-day returns nil immediately
            let sameDayKey = "\(Self.dayKey(for: date))|\(lowerName)|\(expectedBytes)"
            if ambiguousDayNameBytes.contains(sameDayKey) {
                return nil
            }
            if let hit = byDayNameBytes[sameDayKey] {
                return hit
            }
            // Otherwise check +/- 1 day for timezone boundaries; reject ties
            var adjHits: [UnraidFileRecord] = []
            for offset in [-1, 1] {
                guard let adj = cal.date(byAdding: .day, value: offset, to: date) else { continue }
                let k = "\(Self.dayKey(for: adj))|\(lowerName)|\(expectedBytes)"
                if ambiguousDayNameBytes.contains(k) { return nil }
                if let hit = byDayNameBytes[k] { adjHits.append(hit) }
            }
            return adjHits.count == 1 ? adjHits[0] : nil
        }
        let nKey = "\(lowerName)|\(expectedBytes)"
        guard !ambiguousNameBytes.contains(nKey) else { return nil }
        return byNameBytes[nKey]
    }
}
