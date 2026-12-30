import Foundation

/// Lazily indexes an `icloudpd` directory tree (`YYYY/MM/DD`) with
/// `file_match_policy=name-size-dedup-with-suffix` (`<stem>-<digits>.<ext>`).
/// Thread-safe and caches each day folder in memory to avoid repeated SMB calls.
public final class NASBackupIndex: @unchecked Sendable {
    public struct DirEntry: Sendable {
        public let lowerName: String
        public let stemLower: String
        public let extLower: String
        public let sizeBytes: Int64
        public let url: URL
    }

    public let rootURL: URL
    private let lock = NSLock()
    private var dayCache: [String: [DirEntry]] = [:]

    public init(rootPath: String) {
        self.rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
    }

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    public var isAvailable: Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        return FileManager.default.isReadableFile(atPath: rootURL.path)
    }

    /// Checks exact case-insensitive match or `icloudpd` dedup suffix `<stem>-<digits>.<ext>`.
    public static func matchesIcloudpdFilename(candidate: String, targetFilename: String) -> Bool {
        let cLower = (candidate as NSString).lastPathComponent.lowercased()
        let tLower = (targetFilename as NSString).lastPathComponent.lowercased()
        if cLower == tLower { return true }

        let cExt = (cLower as NSString).pathExtension
        let tExt = (tLower as NSString).pathExtension
        guard cExt == tExt, !tExt.isEmpty else { return false }

        let cStem = (cLower as NSString).deletingPathExtension
        let tStem = (tLower as NSString).deletingPathExtension
        guard cStem.hasPrefix(tStem + "-") else { return false }

        let suffix = cStem.dropFirst(tStem.count + 1)
        return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }

    /// Finds a verified non-empty, non-partial backup file in `<root>/YYYY/MM/DD` (±1 day for TZ boundaries).
    public func findBackup(filename: String, creationDate: Date?, expectedBytes: Int64) -> URL? {
        guard let creationDate, isAvailable else { return nil }
        let cal = Calendar.current
        let offsets = [0, -1, 1]

        var bestMatch: (url: URL, score: Int)?
        for dayOffset in offsets {
            guard let date = cal.date(byAdding: .day, value: dayOffset, to: creationDate) else { continue }
            let comps = cal.dateComponents([.year, .month, .day], from: date)
            guard let y = comps.year, let m = comps.month, let d = comps.day else { continue }
            let key = String(format: "%04d/%02d/%02d", y, m, d)
            let entries = entriesForDay(key)
            guard !entries.isEmpty else { continue }

            let targetLower = (filename as NSString).lastPathComponent.lowercased()
            for entry in entries {
                guard entry.sizeBytes > 0, entry.extLower != "partial" else { continue }
                guard Self.matchesIcloudpdFilename(candidate: entry.lowerName, targetFilename: filename) else { continue }

                let exactName = (entry.lowerName == targetLower)
                let sizeScore: Int
                if expectedBytes > 0 {
                    if entry.sizeBytes == expectedBytes {
                        sizeScore = 0
                    } else {
                        let diffRatio = abs(Double(entry.sizeBytes - expectedBytes)) / Double(expectedBytes)
                        if diffRatio <= 0.02 {
                            sizeScore = 1
                        } else {
                            continue
                        }
                    }
                } else {
                    sizeScore = 2
                }
                let dayPenalty = (dayOffset == 0) ? 0 : 10
                let namePenalty = exactName ? 0 : 1
                let score = sizeScore * 100 + dayPenalty + namePenalty

                if bestMatch == nil || score < bestMatch!.score {
                    bestMatch = (entry.url, score)
                    if score == 0 {
                        return entry.url
                    }
                }
            }
        }
        return bestMatch?.url
    }

    private func entriesForDay(_ key: String) -> [DirEntry] {
        lock.lock()
        if let cached = dayCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let dirURL = rootURL.appendingPathComponent(key, isDirectory: true)
        var loaded: [DirEntry] = []
        if let items = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in items {
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true,
                      let size = values.fileSize,
                      size > 0
                else { continue }
                let lowerName = url.lastPathComponent.lowercased()
                let extLower = url.pathExtension.lowercased()
                guard extLower != "partial" else { continue }
                let stemLower = (lowerName as NSString).deletingPathExtension
                loaded.append(DirEntry(
                    lowerName: lowerName,
                    stemLower: stemLower,
                    extLower: extLower,
                    sizeBytes: Int64(size),
                    url: url
                ))
            }
        }

        lock.lock()
        dayCache[key] = loaded
        lock.unlock()
        return loaded
    }
}
