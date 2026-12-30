import AppKit
import Combine
import Foundation
import Network
import PhotoSweepCore
import Security

/// Authenticated loopback TCP (`127.0.0.1`) JSON-lines server powering the
/// Elgato Stream Deck + plugin (`dev.photosweep.deck`).
///
/// Writes `~/Library/Application Support/PhotoSweep/streamdeck.json` with mode `0600`
/// on launch and deletes it on clean shutdown. Never starts in `--snapshot-dir` mode.
@MainActor
public final class StreamDeckServer {
    private weak var vm: AppViewModel?
    private let transport: LoopbackTransport
    private var stateSub: AnyCancellable?
    private var termObserver: NSObjectProtocol?
    private var lastStateData: Data?
    private var recentCommandIds: [String] = []
    private var recentCommandIdSet: Set<String> = []
    private var started = false

    public static var discoveryFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("PhotoSweep", isDirectory: true)
            .appendingPathComponent("streamdeck.json", isDirectory: false)
    }

    public init(vm: AppViewModel) {
        self.vm = vm
        let token = Self.generateToken()
        self.transport = LoopbackTransport(
            token: token,
            discoveryURL: Self.discoveryFileURL
        )
    }

    public func start() {
        guard !started, let vm else { return }
        started = true

        transport.onClientCountChanged = { [weak self] count in
            Task { @MainActor in
                self?.vm?.streamDeckConnected = count > 0
                if count > 0 {
                    self?.broadcastState(force: true)
                }
            }
        }
        transport.onCommand = { [weak self] cmdId, cmdName, payload, reply in
            Task { @MainActor in
                guard let self else {
                    reply(false, "Server shutting down.")
                    return
                }
                if self.isDuplicateCommand(cmdId) {
                    reply(true, nil)
                    return
                }
                self.recordCommandId(cmdId)
                let result = self.handleCommand(cmdName, payload: payload)
                reply(result.ok, result.error)
                self.broadcastState(force: false)
            }
        }

        transport.start()

        stateSub = vm.objectWillChange
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.broadcastState(force: false)
                }
            }

        termObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stop()
            }
        }
    }

    public func stop() {
        guard started else { return }
        started = false
        stateSub?.cancel()
        stateSub = nil
        if let obs = termObserver {
            NotificationCenter.default.removeObserver(obs)
            termObserver = nil
        }
        transport.stop()
        vm?.streamDeckConnected = false
    }

    public func broadcastState(force: Bool) {
        guard let vm else { return }
        if !force && !vm.streamDeckConnected { return }
        let snap = vm.buildStreamDeckState()
        guard let line = StreamDeckCodec.encodeLine(StreamDeckOutbound.state(snap)) else { return }
        if !force, line == lastStateData { return }
        lastStateData = line
        transport.broadcast(line)
    }

    private func isDuplicateCommand(_ id: String) -> Bool {
        recentCommandIdSet.contains(id)
    }

    private func recordCommandId(_ id: String) {
        recentCommandIdSet.insert(id)
        recentCommandIds.append(id)
        if recentCommandIds.count > 256 {
            let evicted = recentCommandIds.removeFirst()
            recentCommandIdSet.remove(evicted)
        }
    }

    private func handleCommand(_ rawName: String, payload: StreamDeckCommandPayload?) -> (ok: Bool, error: String?) {
        guard let vm else { return (false, "ViewModel unavailable.") }
        guard let cmd = StreamDeckCommandName(rawValue: rawName) else {
            return (false, "Unknown command: \(rawName)")
        }

        if cmd == .dismissModal {
            if vm.isApplying { return (false, "Cannot dismiss while applying.") }
            vm.showApplySheet = false
            vm.showReceiptsSheet = false
            vm.showShortcutsHelp = false
            return (true, nil)
        }

        if vm.isApplying {
            return (false, "Apply in progress.")
        }

        if vm.isModalOpen && cmd != .openApply {
            return (false, "Close modal sheet first.")
        }

        if cmd.isMutatingOrDestructive && vm.isScanning {
            return (false, "Wait for library scan to finish.")
        }

        // Prevent stale/delayed Stream Deck presses from marking the wrong asset after auto-advance
        if cmd.isMutatingOrDestructive,
           cmd != .undo,
           let expected = payload?.expectedItemId,
           !expected.isEmpty,
           vm.selectedItem?.id != expected {
            return (false, "Selection changed before command arrived.")
        }

        let ticks = payload?.ticks ?? 1

        switch cmd {
        case .keep:
            guard let item = vm.selectedItem else { return (false, "No item selected.") }
            vm.setDecision(.keep, for: item.id)
        case .primaryClean:
            guard let item = vm.selectedItem else { return (false, "No item selected.") }
            switch item.category {
            case .rawPlusJpeg:
                vm.setDecision(.stripRaw, for: item.id)
            case .largePhotos, .standaloneRaw:
                vm.setDecision(.downscale, for: item.id)
            case .bursts:
                vm.setDecision(.keepBestDeleteRest, for: item.id)
            case .hugeVideos:
                return (false, "Use HEVC (H), Delete (X), or Move & Delete (R) for videos.")
            }
        case .transcodeVideo:
            guard let item = vm.selectedItem, item.category == .hugeVideos else {
                return (false, "HEVC transcode applies only to Huge Videos.")
            }
            vm.setDecision(.transcodeVideo, for: item.id)
        case .moveAndDelete:
            guard let item = vm.selectedItem else { return (false, "No item selected.") }
            vm.setDecision(.archiveAndDelete, for: item.id)
        case .delete:
            guard let item = vm.selectedItem else { return (false, "No item selected.") }
            vm.setDecision(.delete, for: item.id)
        case .stage:
            guard let item = vm.selectedItem else { return (false, "No item selected.") }
            vm.setDecision(.stageAlbum, for: item.id)
        case .clear:
            guard let item = vm.selectedItem else { return (false, "No item selected.") }
            vm.setDecision(.undecided, for: item.id, advanceIfAppropriate: false)
        case .undo:
            guard vm.canUndo else { return (false, "Nothing to undo.") }
            vm.undo()
        case .toggleLoupe:
            vm.viewMode = (vm.viewMode == .grid) ? .loupe : .grid
        case .toggleZoom:
            if vm.criteria.category == .hugeVideos && vm.viewMode == .loupe {
                vm.videoPlayToggleTick += 1
            } else {
                vm.zoom100.toggle()
            }
        case .togglePlay:
            vm.videoPlayToggleTick += 1
        case .toggleKeeper:
            guard let item = vm.selectedItem, item.category == .bursts else {
                return (false, "Not viewing a burst.")
            }
            guard let fid = vm.selectedBurstFrameId ?? item.burstFrames.first?.id else {
                return (false, "Burst has no frames.")
            }
            if let expectedFid = payload?.expectedFrameId, !expectedFid.isEmpty, fid != expectedFid {
                return (false, "Active burst frame changed before command arrived.")
            }
            vm.toggleBurstKeeper(burstId: item.id, frameId: fid)
        case .navigate:
            if vm.viewMode == .loupe, let item = vm.selectedItem, item.category == .bursts {
                let frames = item.burstFrames
                guard !frames.isEmpty else { return (false, "Burst has no frames.") }
                let idx = frames.firstIndex(where: { $0.id == vm.selectedBurstFrameId }) ?? 0
                let next = max(0, min(frames.count - 1, idx + ticks))
                vm.selectedBurstFrameId = frames[next].id
            } else {
                vm.selectRelative(offset: ticks)
            }
        case .navigateBurstGroup:
            vm.selectRelative(offset: ticks)
        case .nextUndecided:
            vm.jumpToNextUndecided()
        case .cycleCategory:
            if let idx = payload?.index, idx >= 0, idx < CleanupCategory.allCases.count {
                vm.selectCategory(CleanupCategory.allCases[idx])
            } else {
                vm.cycleCategory(delta: ticks)
            }
        case .cycleSort:
            vm.cycleSort(delta: ticks)
        case .cycleThresholdOrStatus:
            vm.cycleThresholdOrStatus(delta: ticks)
        case .openApply:
            NSApp.activate(ignoringOtherApps: true)
            if vm.queueSummary.totalQueuedActions > 0 {
                vm.showApplySheet = true
            }
        case .dismissModal:
            break
        }
        return (true, nil)
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Queue-confined loopback TCP transport using Network.framework.
private final class LoopbackTransport: @unchecked Sendable {
    private let token: String
    private let discoveryURL: URL
    private let queue = DispatchQueue(label: "com.photosweep.streamdeck.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: ClientSession] = [:]

    var onClientCountChanged: ((Int) -> Void)?
    var onCommand: ((String, String, StreamDeckCommandPayload?, @escaping @Sendable (Bool, String?) -> Void) -> Void)?

    private final class ClientSession: @unchecked Sendable {
        let conn: NWConnection
        var buffer = Data()
        var authed = false
        init(conn: NWConnection) { self.conn = conn }
    }

    init(token: String, discoveryURL: URL) {
        self.token = token
        self.discoveryURL = discoveryURL
    }

    func start() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            for session in self.clients.values {
                session.conn.cancel()
            }
            self.clients.removeAll()
            self.removeDiscoveryFile()
        }
    }

    func broadcast(_ line: Data) {
        queue.async { [weak self] in
            guard let self else { return }
            for session in self.clients.values where session.authed {
                session.conn.send(content: line, completion: .idempotent)
            }
        }
    }

    private func startOnQueue() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: .ipv4(.loopback),
                port: .any
            )
            let lst = try NWListener(using: params)
            lst.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            lst.stateUpdateHandler = { [weak self, weak lst] state in
                guard let self, let lst else { return }
                if case .ready = state, let port = lst.port?.rawValue {
                    self.writeDiscoveryFile(port: Int(port))
                }
            }
            self.listener = lst
            lst.start(queue: queue)
        } catch {
            // Non-fatal: app keeps working cleanly without Stream Deck bridge
        }
    }

    private func accept(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        let session = ClientSession(conn: conn)
        clients[key] = session

        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.removeClient(key)
            default:
                break
            }
        }
        conn.start(queue: queue)
        receiveLoop(key: key, session: session)
    }

    private func receiveLoop(key: ObjectIdentifier, session: ClientSession) {
        session.conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                session.buffer.append(data)
                if session.buffer.count > 131_072 {
                    session.conn.cancel()
                    self.removeClient(key)
                    return
                }
                while let nl = session.buffer.firstIndex(of: 0x0A) {
                    let line = session.buffer.subdata(in: session.buffer.startIndex..<nl)
                    session.buffer.removeSubrange(session.buffer.startIndex...nl)
                    let trimmed = line.split(separator: 0x0D).first.map { Data($0) } ?? line
                    if !trimmed.isEmpty {
                        self.handleLine(trimmed, session: session)
                    }
                }
            }
            if isComplete || error != nil {
                self.removeClient(key)
            } else {
                self.receiveLoop(key: key, session: session)
            }
        }
    }

    private func handleLine(_ data: Data, session: ClientSession) {
        guard let msg = StreamDeckCodec.decodeInbound(data) else { return }
        if msg.type == "hello" {
            let provided = msg.token ?? ""
            if StreamDeckCodec.constantTimeEquals(provided, token) {
                session.authed = true
                send(StreamDeckOutbound.helloAck(ok: true), to: session.conn)
                notifyAuthedCount()
            } else {
                send(StreamDeckOutbound.helloAck(ok: false, error: "Invalid token."), to: session.conn)
                session.conn.cancel()
            }
            return
        }
        guard session.authed, msg.type == "command", let cmdId = msg.id, let cmdName = msg.command else {
            return
        }
        guard let onCommand else {
            send(StreamDeckOutbound.ack(id: cmdId, ok: false, error: "No handler."), to: session.conn)
            return
        }
        onCommand(cmdId, cmdName, msg.payload) { [weak self, weak session] ok, err in
            guard let self, let session else { return }
            self.queue.async {
                self.send(StreamDeckOutbound.ack(id: cmdId, ok: ok, error: err), to: session.conn)
            }
        }
    }

    private func send(_ out: StreamDeckOutbound, to conn: NWConnection) {
        guard let line = StreamDeckCodec.encodeLine(out) else { return }
        conn.send(content: line, completion: .idempotent)
    }

    private func removeClient(_ key: ObjectIdentifier) {
        guard let removed = clients.removeValue(forKey: key) else { return }
        removed.conn.cancel()
        if removed.authed {
            notifyAuthedCount()
        }
    }

    private func notifyAuthedCount() {
        let count = clients.values.filter(\.authed).count
        onClientCountChanged?(count)
    }

    private func writeDiscoveryFile(port: Int) {
        let dir = discoveryURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let record = StreamDeckDiscovery(
            host: "127.0.0.1",
            port: port,
            token: token,
            pid: ProcessInfo.processInfo.processIdentifier
        )
        guard let data = StreamDeckCodec.encodeLine(record) else { return }
        try? data.write(to: discoveryURL, options: .atomic)
        chmod(discoveryURL.path, 0o600)
    }

    private func removeDiscoveryFile() {
        try? FileManager.default.removeItem(at: discoveryURL)
    }
}
