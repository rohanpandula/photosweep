import Foundation

/// Persisted culling review session so hours of work survive restarts, crashes, and OS updates.
public struct CullSessionState: Codable, Sendable {
    public var decisions: [String: CullDecision]
    public var burstKeeperIds: [String: [String]]
    public var selectedCategory: CleanupCategory
    public var selectedItemId: String?
    public var selectedBurstFrameId: String?
    public var sortOption: SortOption
    public var downscalePreset: DownscalePreset
    public var videoTranscodePreset: VideoTranscodePreset
    public var executionOptions: ActionExecutionOptions
    public var mediaServerURL: String?
    public var autoWarmOnLaunch: Bool?
    public var updatedAt: Date

    public init(
        decisions: [String: CullDecision] = [:],
        burstKeeperIds: [String: [String]] = [:],
        selectedCategory: CleanupCategory = .rawPlusJpeg,
        selectedItemId: String? = nil,
        selectedBurstFrameId: String? = nil,
        sortOption: SortOption = .largestFirst,
        downscalePreset: DownscalePreset = DownscalePreset(),
        videoTranscodePreset: VideoTranscodePreset = VideoTranscodePreset(),
        executionOptions: ActionExecutionOptions = ActionExecutionOptions(),
        mediaServerURL: String? = nil,
        autoWarmOnLaunch: Bool? = nil,
        updatedAt: Date = Date()
    ) {
        self.decisions = decisions
        self.burstKeeperIds = burstKeeperIds
        self.selectedCategory = selectedCategory
        self.selectedItemId = selectedItemId
        self.selectedBurstFrameId = selectedBurstFrameId
        self.sortOption = sortOption
        self.downscalePreset = downscalePreset
        self.videoTranscodePreset = videoTranscodePreset
        self.executionOptions = executionOptions
        self.mediaServerURL = mediaServerURL
        self.autoWarmOnLaunch = autoWarmOnLaunch
        self.updatedAt = updatedAt
    }
}

public enum JournalEntryStatus: String, Codable, Sendable {
    case pending
    case exported
    case replacementCreated
    case deleteCommitted
    case applied
    case skipped
    case failed
}

public struct JournalEntry: Codable, Hashable, Sendable {
    public let actionId: String
    public let filename: String
    public let decision: CullDecision
    public var status: JournalEntryStatus
    public var originalAssetIds: [String]
    public var committedDeleteAssetIds: [String]?
    public var replacementAssetId: String?
    public var exportedResources: [ExportedResourceRecord]
    public var bytesReclaimed: Int64
    public var detail: String
    public var updatedAt: Date

    public init(
        actionId: String,
        filename: String,
        decision: CullDecision,
        status: JournalEntryStatus = .pending,
        originalAssetIds: [String] = [],
        committedDeleteAssetIds: [String]? = nil,
        replacementAssetId: String? = nil,
        exportedResources: [ExportedResourceRecord] = [],
        bytesReclaimed: Int64 = 0,
        detail: String = "",
        updatedAt: Date = Date()
    ) {
        self.actionId = actionId
        self.filename = filename
        self.decision = decision
        self.status = status
        self.originalAssetIds = originalAssetIds
        self.committedDeleteAssetIds = committedDeleteAssetIds
        self.replacementAssetId = replacementAssetId
        self.exportedResources = exportedResources
        self.bytesReclaimed = bytesReclaimed
        self.detail = detail
        self.updatedAt = updatedAt
    }
}

/// Durable per-asset execution journal persisted atomically after every export, replacement, or delete chunk.
public struct ExecutionJournal: Codable, Sendable {
    public let runId: String
    public let startedAt: Date
    public var updatedAt: Date
    public let dryRun: Bool
    public let canary: Bool
    public var entries: [String: JournalEntry]

    public init(
        runId: String = UUID().uuidString,
        startedAt: Date = Date(),
        updatedAt: Date = Date(),
        dryRun: Bool = false,
        canary: Bool = false,
        entries: [String: JournalEntry] = [:]
    ) {
        self.runId = runId
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.dryRun = dryRun
        self.canary = canary
        self.entries = entries
    }

    public var committedCount: Int {
        entries.values.filter { $0.status == .applied || $0.status == .deleteCommitted }.count
    }

    public var pendingCount: Int {
        entries.values.filter { $0.status == .pending || $0.status == .exported || $0.status == .replacementCreated }.count
    }

    public var failedCount: Int {
        entries.values.filter { $0.status == .failed }.count
    }

    public var hasIncompleteWork: Bool {
        pendingCount > 0
    }
}

public final class SessionStore: @unchecked Sendable {
    public let baseDirectory: URL
    public let sessionURL: URL
    public let activeJournalURL: URL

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
        self.sessionURL = resolved.appendingPathComponent("session.json")
        self.activeJournalURL = resolved.appendingPathComponent("active_journal.json")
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

    private func ensureDir() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    public func saveSession(_ state: CullSessionState) throws {
        try ensureDir()
        let data = try Self.makeEncoder().encode(state)
        try data.write(to: sessionURL, options: .atomic)
    }

    public func loadSession() -> CullSessionState? {
        guard let data = try? Data(contentsOf: sessionURL) else { return nil }
        return try? Self.makeDecoder().decode(CullSessionState.self, from: data)
    }

    public func clearSession() {
        try? FileManager.default.removeItem(at: sessionURL)
    }

    public func saveJournal(_ journal: ExecutionJournal) throws {
        try ensureDir()
        let data = try Self.makeEncoder().encode(journal)
        try data.write(to: activeJournalURL, options: .atomic)
    }

    public func loadActiveJournal() -> ExecutionJournal? {
        guard let data = try? Data(contentsOf: activeJournalURL) else { return nil }
        return try? Self.makeDecoder().decode(ExecutionJournal.self, from: data)
    }

    public func clearActiveJournal() {
        try? FileManager.default.removeItem(at: activeJournalURL)
    }
}
