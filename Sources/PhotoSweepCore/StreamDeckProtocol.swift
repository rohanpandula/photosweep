import Foundation

/// Discovery record written by PhotoSweepApp to
/// `~/Library/Application Support/PhotoSweep/streamdeck.json` (mode 0600).
public struct StreamDeckDiscovery: Codable, Equatable, Sendable {
    public let host: String
    public let port: Int
    public let token: String
    public let pid: Int32
    public let app: String
    public let version: Int

    public init(
        host: String = "127.0.0.1",
        port: Int,
        token: String,
        pid: Int32,
        app: String = "PhotoSweep",
        version: Int = 1
    ) {
        self.host = host
        self.port = port
        self.token = token
        self.pid = pid
        self.app = app
        self.version = version
    }
}

/// Supported commands sent from the Elgato Stream Deck + plugin to PhotoSweep.
public enum StreamDeckCommandName: String, Codable, CaseIterable, Sendable {
    case keep
    case primaryClean
    case transcodeVideo
    case moveAndDelete
    case delete
    case stage
    case clear
    case undo
    case toggleLoupe
    case toggleZoom
    case togglePlay
    case toggleKeeper
    case navigate
    case navigateBurstGroup
    case nextUndecided
    case cycleCategory
    case cycleSort
    case cycleThresholdOrStatus
    case openApply
    case dismissModal

    public var isMutatingOrDestructive: Bool {
        switch self {
        case .keep, .primaryClean, .transcodeVideo, .moveAndDelete, .delete, .stage, .clear, .undo, .toggleKeeper:
            return true
        case .toggleLoupe, .toggleZoom, .togglePlay, .navigate, .navigateBurstGroup,
             .nextUndecided, .cycleCategory, .cycleSort, .cycleThresholdOrStatus,
             .openApply, .dismissModal:
            return false
        }
    }
}

/// Live snapshot pushed to connected Stream Deck plugins on every state change.
public struct StreamDeckState: Codable, Equatable, Sendable {
    public let category: String
    public let categoryIndex: Int
    public let categoryLabel: String
    public let categoryCount: Int
    public let categoryBytesLabel: String

    public let viewMode: String
    public let itemIndex: Int
    public let itemCount: Int
    public let itemId: String?
    public let filename: String?
    public let sizeLabel: String
    public let savingsLabel: String

    public let decision: String
    public let decisionLabel: String
    public let canPrimaryClean: Bool
    public let canTranscodeVideo: Bool
    public let primaryCleanLabel: String
    public let primaryCleanAccent: String
    public let burstDeleteLabel: String

    public let isBurst: Bool
    public let burstFrameId: String?
    public let burstFrameIndex: Int
    public let burstFrameCount: Int
    public let burstKeeperCount: Int
    public let burstDeleteCount: Int
    public let isCurrentFrameKeeper: Bool

    public let isVideo: Bool
    public let isPlaying: Bool
    public let zoom100: Bool
    public let nasVerified: Bool

    public let sortOption: String
    public let sortLabel: String
    public let thresholdLabel: String
    public let statusFilterLabel: String

    public let queuedCount: Int
    public let queuedBytesLabel: String
    public let canUndo: Bool
    public let undoCount: Int
    public let archiveDirConfigured: Bool
    public let isApplying: Bool
    public let isScanning: Bool
    public let modalOpen: Bool

    public init(
        category: String,
        categoryIndex: Int,
        categoryLabel: String,
        categoryCount: Int,
        categoryBytesLabel: String,
        viewMode: String,
        itemIndex: Int,
        itemCount: Int,
        itemId: String?,
        filename: String?,
        sizeLabel: String,
        savingsLabel: String,
        decision: String,
        decisionLabel: String,
        canPrimaryClean: Bool,
        canTranscodeVideo: Bool = false,
        primaryCleanLabel: String,
        primaryCleanAccent: String,
        burstDeleteLabel: String = "DEL ALL",
        isBurst: Bool,
        burstFrameId: String? = nil,
        burstFrameIndex: Int,
        burstFrameCount: Int,
        burstKeeperCount: Int,
        burstDeleteCount: Int,
        isCurrentFrameKeeper: Bool,
        isVideo: Bool,
        isPlaying: Bool,
        zoom100: Bool,
        nasVerified: Bool,
        sortOption: String,
        sortLabel: String,
        thresholdLabel: String,
        statusFilterLabel: String,
        queuedCount: Int,
        queuedBytesLabel: String,
        canUndo: Bool,
        undoCount: Int,
        archiveDirConfigured: Bool,
        isApplying: Bool,
        isScanning: Bool,
        modalOpen: Bool
    ) {
        self.category = category
        self.categoryIndex = categoryIndex
        self.categoryLabel = categoryLabel
        self.categoryCount = categoryCount
        self.categoryBytesLabel = categoryBytesLabel
        self.viewMode = viewMode
        self.itemIndex = itemIndex
        self.itemCount = itemCount
        self.itemId = itemId
        self.filename = filename
        self.sizeLabel = sizeLabel
        self.savingsLabel = savingsLabel
        self.decision = decision
        self.decisionLabel = decisionLabel
        self.canPrimaryClean = canPrimaryClean
        self.canTranscodeVideo = canTranscodeVideo
        self.primaryCleanLabel = primaryCleanLabel
        self.primaryCleanAccent = primaryCleanAccent
        self.burstDeleteLabel = burstDeleteLabel
        self.isBurst = isBurst
        self.burstFrameId = burstFrameId
        self.burstFrameIndex = burstFrameIndex
        self.burstFrameCount = burstFrameCount
        self.burstKeeperCount = burstKeeperCount
        self.burstDeleteCount = burstDeleteCount
        self.isCurrentFrameKeeper = isCurrentFrameKeeper
        self.isVideo = isVideo
        self.isPlaying = isPlaying
        self.zoom100 = zoom100
        self.nasVerified = nasVerified
        self.sortOption = sortOption
        self.sortLabel = sortLabel
        self.thresholdLabel = thresholdLabel
        self.statusFilterLabel = statusFilterLabel
        self.queuedCount = queuedCount
        self.queuedBytesLabel = queuedBytesLabel
        self.canUndo = canUndo
        self.undoCount = undoCount
        self.archiveDirConfigured = archiveDirConfigured
        self.isApplying = isApplying
        self.isScanning = isScanning
        self.modalOpen = modalOpen
    }
}

public struct StreamDeckCommandPayload: Codable, Equatable, Sendable {
    public let ticks: Int?
    public let index: Int?
    public let expectedItemId: String?
    public let expectedFrameId: String?

    public init(ticks: Int? = nil, index: Int? = nil, expectedItemId: String? = nil, expectedFrameId: String? = nil) {
        self.ticks = ticks
        self.index = index
        self.expectedItemId = expectedItemId
        self.expectedFrameId = expectedFrameId
    }
}

public struct StreamDeckInbound: Codable, Equatable, Sendable {
    public let type: String
    public let token: String?
    public let client: String?
    public let id: String?
    public let command: String?
    public let payload: StreamDeckCommandPayload?

    public init(
        type: String,
        token: String? = nil,
        client: String? = nil,
        id: String? = nil,
        command: String? = nil,
        payload: StreamDeckCommandPayload? = nil
    ) {
        self.type = type
        self.token = token
        self.client = client
        self.id = id
        self.command = command
        self.payload = payload
    }
}

public struct StreamDeckOutbound: Codable, Equatable, Sendable {
    public let type: String
    public let ok: Bool?
    public let id: String?
    public let error: String?
    public let state: StreamDeckState?

    public init(
        type: String,
        ok: Bool? = nil,
        id: String? = nil,
        error: String? = nil,
        state: StreamDeckState? = nil
    ) {
        self.type = type
        self.ok = ok
        self.id = id
        self.error = error
        self.state = state
    }

    public static func helloAck(ok: Bool, error: String? = nil) -> StreamDeckOutbound {
        StreamDeckOutbound(type: "hello_ack", ok: ok, error: error)
    }

    public static func ack(id: String, ok: Bool, error: String? = nil) -> StreamDeckOutbound {
        StreamDeckOutbound(type: "ack", ok: ok, id: id, error: error)
    }

    public static func state(_ snapshot: StreamDeckState) -> StreamDeckOutbound {
        StreamDeckOutbound(type: "state", state: snapshot)
    }
}

public enum StreamDeckCodec {
    public static func encodeLine<T: Encodable>(_ value: T) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard var data = try? enc.encode(value) else { return nil }
        data.append(0x0A) // '\n'
        return data
    }

    public static func decodeInbound(_ line: Data) -> StreamDeckInbound? {
        try? JSONDecoder().decode(StreamDeckInbound.self, from: line)
    }

    /// Constant-time string comparison for bearer token authentication.
    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count, !ab.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count {
            diff |= ab[i] ^ bb[i]
        }
        return diff == 0
    }
}
