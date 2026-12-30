import CryptoKit
import Foundation

public enum PathValidationError: Error, LocalizedError, Sendable {
    case notFileURL
    case insidePhotosLibrary
    case parentNotWritable(String)

    public var errorDescription: String? {
        switch self {
        case .notFileURL: return "Destination must be a local file directory."
        case .insidePhotosLibrary: return "Refusing to write inside an Apple Photos .photoslibrary bundle."
        case .parentNotWritable(let path): return "Destination is not writable: \(path)"
        }
    }
}

public enum PathValidator {
    /// Rejects paths inside any `.photoslibrary` bundle and ensures directory exists or parent is writable.
    public static func validateOutputDirectory(_ url: URL) throws {
        guard url.isFileURL else { throw PathValidationError.notFileURL }
        let standardized = url.standardizedFileURL
        for component in standardized.pathComponents {
            if component.lowercased().hasSuffix(".photoslibrary") {
                throw PathValidationError.insidePhotosLibrary
            }
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: standardized.path, isDirectory: &isDir) {
            if !isDir.boolValue || !fm.isWritableFile(atPath: standardized.path) {
                throw PathValidationError.parentNotWritable(standardized.path)
            }
            return
        }
        // Walk up to first existing ancestor and check writability
        var ancestor = standardized.deletingLastPathComponent()
        while !fm.fileExists(atPath: ancestor.path) {
            let next = ancestor.deletingLastPathComponent()
            if next.path == ancestor.path { break }
            ancestor = next
        }
        if !fm.isWritableFile(atPath: ancestor.path) {
            throw PathValidationError.parentNotWritable(ancestor.path)
        }
    }

    /// Returns a collision-safe URL inside `directory`, appending `_2`, `_3`, ... before extension.
    public static func collisionSafeDestination(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let safeBase = (filename as NSString).lastPathComponent
        let candidate = directory.appendingPathComponent(safeBase)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = (safeBase as NSString).deletingPathExtension
        let ext = (safeBase as NSString).pathExtension
        var index = 2
        while true {
            let nextName = ext.isEmpty ? "\(stem)_\(index)" : "\(stem)_\(index).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName)
            if !fm.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            index += 1
        }
    }

    /// Streaming SHA-256 (1 MB chunks) safe for multi-GB videos.
    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1_048_576
        while true {
            let chunk = try handle.read(upToCount: chunkSize)
            if let chunk, !chunk.isEmpty {
                hasher.update(data: chunk)
            } else {
                break
            }
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Returns available disk bytes for the volume containing `url` (best effort).
    public static func availableDiskBytes(at url: URL) -> Int64? {
        let fm = FileManager.default
        var target = url.standardizedFileURL
        while !fm.fileExists(atPath: target.path) {
            let parent = target.deletingLastPathComponent()
            if parent.path == target.path { break }
            target = parent
        }
        let values = try? target.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let basic = values?.volumeAvailableCapacity, basic > 0 {
            return Int64(basic)
        }
        return nil
    }

    /// Sibling temp filename used for atomic write -> verify -> rename exports.
    public static func tempSiblingURL(for finalURL: URL) -> URL {
        let dir = finalURL.deletingLastPathComponent()
        let name = ".\(finalURL.lastPathComponent).photosweep.\(UUID().uuidString.prefix(8)).tmp"
        return dir.appendingPathComponent(name)
    }
}
