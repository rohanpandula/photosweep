import Foundation

public final class ReceiptStore: @unchecked Sendable {
    public let baseDirectory: URL
    public let receiptsDirectory: URL
    public let auditCacheURL: URL

    public init(baseDirectory: URL? = nil) {
        let resolved: URL
        if let baseDirectory {
            resolved = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            resolved = appSupport.appendingPathComponent("PhotoSweep", isDirectory: true)
        }
        self.baseDirectory = resolved
        self.receiptsDirectory = resolved.appendingPathComponent("receipts", isDirectory: true)
        self.auditCacheURL = resolved.appendingPathComponent("last_audit.json")
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: receiptsDirectory, withIntermediateDirectories: true)
    }

    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    public func saveReceipt(_ receipt: ActionReceipt) throws {
        try ensureDirectories()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: receipt.createdAt)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        let kind = receipt.dryRun ? "dry" : (receipt.canary ? "canary" : "live")
        let filename = "receipt_\(stamp)_\(kind)_\(receipt.id.prefix(8)).json"
        let url = receiptsDirectory.appendingPathComponent(filename)
        let data = try Self.makeEncoder().encode(receipt)
        try data.write(to: url, options: .atomic)
    }

    public func loadReceipts(limit: Int = 50) -> [ActionReceipt] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: receiptsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let decoder = Self.makeDecoder()
        var loaded: [ActionReceipt] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               let receipt = try? decoder.decode(ActionReceipt.self, from: data) {
                loaded.append(receipt)
            }
        }
        return Array(loaded.sorted { $0.createdAt > $1.createdAt }.prefix(limit))
    }

    public func saveAuditCache(_ snapshot: AuditSnapshot) throws {
        try ensureDirectories()
        let data = try Self.makeEncoder().encode(snapshot)
        try data.write(to: auditCacheURL, options: .atomic)
    }

    public func loadAuditCache() -> AuditSnapshot? {
        guard let data = try? Data(contentsOf: auditCacheURL) else { return nil }
        return try? Self.makeDecoder().decode(AuditSnapshot.self, from: data)
    }
}
