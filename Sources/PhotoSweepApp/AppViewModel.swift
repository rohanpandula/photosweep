import AppKit
import Foundation
import PhotoSweepCore
@preconcurrency import Photos
import SwiftUI

public enum ViewMode: String, CaseIterable, Identifiable {
    case grid
    case loupe
    public var id: String { rawValue }
    public var label: String { self == .grid ? "Grid" : "Loupe" }
    public var systemImage: String { self == .grid ? "square.grid.2x2" : "rectangle.split.2x1" }
}

struct UndoEntry {
    let itemId: String
    let previousDecision: CullDecision?
    let previousKeepers: Set<String>?
    let previousSelectedBurstFrameId: String?
    let bulkRestore: [(String, CullDecision?)]?
    let bulkKeeperRestore: [(String, Set<String>?)]?
}

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var demoMode: Bool
    @Published public var authStatus: PHAuthorizationStatus = .notDetermined
    @Published public var snapshot: AuditSnapshot? {
        didSet { invalidateDerivedCaches() }
    }
    @Published public var criteria = FilterCriteria() {
        didSet {
            if criteria != oldValue {
                invalidateFilterCache()
                if let owner = compareSiblingOwnerId, selectedItem?.id != owner {
                    compareSibling = nil
                    compareSiblingOwnerId = nil
                }
                scheduleInspectSelectedItem()
            }
        }
    }
    @Published public var thresholds = ThresholdConfig() {
        didSet {
            if thresholds.nasPhotosPath != oldValue.nasPhotosPath {
                refreshNASAvailability()
            }
            if thresholds.mediaServerURL != oldValue.mediaServerURL {
                if !isRestoringSession {
                    resetMediaServerState()
                }
                let url = thresholds.mediaServerURL
                let root = thresholds.nasPhotosPath
                Task { await ThumbnailService.shared.configureMediaServer(baseURL: url, nasRootPath: root, enabled: false) }
            } else if thresholds.nasPhotosPath != oldValue.nasPhotosPath {
                let url = thresholds.mediaServerURL
                let root = thresholds.nasPhotosPath
                let enabled = mediaServerReachable
                Task { await ThumbnailService.shared.configureMediaServer(baseURL: url, nasRootPath: root, enabled: enabled) }
            }
            if thresholds.mediaServerURL != oldValue.mediaServerURL ||
                thresholds.autoWarmOnLaunch != oldValue.autoWarmOnLaunch {
                scheduleSessionSave()
            }
        }
    }
    @Published public var downscalePreset = DownscalePreset() {
        didSet {
            if downscalePreset != oldValue {
                lastReceipt = nil
                invalidateQueueCache()
                invalidateFilterCache()
                scheduleSessionSave()
            }
        }
    }

    @Published public var decisions: [String: CullDecision] = [:] {
        didSet {
            invalidateDerivedCaches()
            scheduleSessionSave()
        }
    }
    @Published public var burstKeeperIds: [String: Set<String>] = [:] {
        didSet {
            invalidateQueueCache()
            scheduleSessionSave()
        }
    }
    @Published public var selectedItemId: String? {
        didSet {
            if oldValue != selectedItemId {
                compareSibling = nil
                compareSiblingOwnerId = nil
            }
            scheduleSessionSave()
            scheduleInspectSelectedItem()
        }
    }
    @Published public var selectedItemIds: Set<String> = []
    public var selectionAnchorId: String? = nil
    private var selectionExplicitlyCleared: Bool = false
    @Published public var selectedBurstFrameId: String?
    @Published public var viewMode: ViewMode = .grid {
        didSet {
            if viewMode == .grid {
                compareSibling = nil
                compareSiblingOwnerId = nil
            }
        }
    }
    @Published public var liveProvenance: [String: ImageProvenance] = [:]
    @Published public var liveSiblings: [String: [SiblingAssetRef]] = [:]
    @Published public var compareSibling: SiblingAssetRef? = nil
    private var compareSiblingOwnerId: String? = nil
    @Published public var autoAdvance: Bool = true
    @Published public var showInspector: Bool = true
    @Published public var zoom100: Bool = false
    @Published public var isPlayingVideo: Bool = false
    @Published public var streamDeckConnected: Bool = false
    @Published public var nasAvailable: Bool = false
    @Published public var unraidIndexSummary: String? = nil
    @Published public var mediaServerReachable: Bool = false
    @Published public var mediaServerCachedCount: Int = 0
    @Published public var mediaServerCacheBytes: Int64 = 0
    @Published public var mediaServerWarmStatus: MediaServerWarmStatus? = nil
    @Published public var indexerStatus: MediaServerIndexerStatus? = nil
    @Published public var showStartupWarmBanner: Bool = false
    @Published public var isStartingServerWarm: Bool = false

    @Published public var isScanning: Bool = false
    @Published public var scanPhase: String = ""
    @Published public var scanFraction: Double = 0
    @Published public var scanDetail: String = ""
    @Published public var scanError: String?

    @Published public var isApplying: Bool = false
    @Published public var pauseRequested: Bool = false
    @Published public var applyFraction: Double = 0
    @Published public var applyDetail: String = ""
    @Published public var lastReceipt: ActionReceipt?
    @Published public var receipts: [ActionReceipt] = []
    @Published public var pendingJournal: ExecutionJournal?

    @Published public var showApplySheet: Bool = false
    @Published public var showReceiptsSheet: Bool = false
    @Published public var showShortcutsHelp: Bool = false
    @Published public var focusSearchTick: Int = 0
    @Published public var videoPlayToggleTick: Int = 0
    @Published public var executionOptions = ActionExecutionOptions() {
        didSet {
            if executionOptions.allowEdited != oldValue.allowEdited ||
                executionOptions.allowLivePhotos != oldValue.allowLivePhotos ||
                executionOptions.allowSharedAssets != oldValue.allowSharedAssets ||
                executionOptions.syncMetadataOnSeparatePair != oldValue.syncMetadataOnSeparatePair ||
                executionOptions.stageAlbumName != oldValue.stageAlbumName ||
                executionOptions.maxBatchSize != oldValue.maxBatchSize ||
                executionOptions.minLocalFreeDiskGB != oldValue.minLocalFreeDiskGB ||
                executionOptions.backupDirectory != oldValue.backupDirectory ||
                executionOptions.archiveDirectory != oldValue.archiveDirectory ||
                executionOptions.downscalePreset != oldValue.downscalePreset ||
                executionOptions.videoTranscodePreset != oldValue.videoTranscodePreset {
                lastReceipt = nil
                invalidateQueueCache()
                scheduleSessionSave()
            }
        }
    }
    @Published public var toastMessage: String?

    public let receiptStore: ReceiptStore
    public let sessionStore: SessionStore
    private var executionControl: ExecutionControl?
    private var undoStack: [UndoEntry] = []
    private var scanGeneration: Int = 0
    private var isRestoringSession = false
    private var saveSessionTask: Task<Void, Never>?
    private var inspectTask: Task<Void, Never>?
    private var warmPollTask: Task<Void, Never>?
    private var indexerPollTask: Task<Void, Never>?
    private var lastObservedIndexerStatus: String? = nil
    private var lastObservedIndexGeneratedAt: String? = nil
    private var serverGeneration: Int = 0

    // Revision-cached derived collections so 68k+ libraries & Stream Deck dials stay fast
    private var filterRevision: Int = 1
    private var cachedFilterRevision: Int = -1
    private var cachedFilteredItems: [MediaItem] = []
    private var cachedBreakdowns: (byExtension: [BreakdownBucket], byYear: [BreakdownBucket], byAlbum: [BreakdownBucket]) = ([], [], [])
    private var queueRevision: Int = 1
    private var cachedQueueRevision: Int = -1
    private var cachedQueueSummary = QueueSummary()
    private var cachedSmartBatchFilterRev: Int = -1
    private var cachedSmartBatchQueueRev: Int = -1
    private var cachedSmartBatches: [SmartBatchSuggestion] = []

    public init(demoMode: Bool = false, storeDirectory: URL? = nil) {
        self.demoMode = demoMode
        self.receiptStore = ReceiptStore(baseDirectory: storeDirectory)
        self.sessionStore = SessionStore(baseDirectory: storeDirectory)
        self.receipts = receiptStore.loadReceipts()
        self.pendingJournal = sessionStore.loadActiveJournal()

        if demoMode {
            self.authStatus = .authorized
            self.nasAvailable = true
            self.unraidIndexSummary = "A4000 Index: 155,776 files (RTX A4000)"
            let mock = MockLibraryGenerator.makeSnapshot(thresholds: thresholds)
            self.snapshot = mock
            self.selectedItemId = mock.items.first(where: { $0.category == .rawPlusJpeg })?.id
            if self.receipts.isEmpty {
                self.receipts = MockLibraryGenerator.makeSampleReceipts()
            }
        } else {
            self.authStatus = PhotoKitScanner.authorizationStatus()
            if let cached = receiptStore.loadAuditCache() {
                self.snapshot = cached
                self.thresholds = cached.thresholds
                self.criteria.minVideoMB = cached.thresholds.minVideoMB
                self.criteria.minLargePhotoMB = cached.thresholds.minLargePhotoMB
                self.selectedItemId = cached.items.first(where: { $0.category == .rawPlusJpeg })?.id
            }
            if let saved = sessionStore.loadSession() {
                restoreSession(saved)
            }
            refreshNASAvailability()
        }
    }

    private func invalidateFilterCache() {
        filterRevision &+= 1
    }

    private func invalidateQueueCache() {
        queueRevision &+= 1
    }

    private func invalidateDerivedCaches() {
        filterRevision &+= 1
        queueRevision &+= 1
    }

    private func restoreSession(_ s: CullSessionState) {
        isRestoringSession = true
        decisions = s.decisions
        burstKeeperIds = s.burstKeeperIds.mapValues { Set($0) }
        criteria.category = s.selectedCategory
        criteria.sortOption = s.sortOption
        downscalePreset = s.downscalePreset
        executionOptions = s.executionOptions
        executionOptions.videoTranscodePreset = s.videoTranscodePreset
        if let serverURL = s.mediaServerURL {
            thresholds.mediaServerURL = serverURL
        }
        if let autoWarm = s.autoWarmOnLaunch {
            thresholds.autoWarmOnLaunch = autoWarm
        }
        if let sid = s.selectedItemId, allItems.contains(where: { $0.id == sid }) {
            selectedItemId = sid
        }
        selectedBurstFrameId = s.selectedBurstFrameId
        isRestoringSession = false
        invalidateDerivedCaches()
    }

    private func scheduleSessionSave() {
        guard !demoMode, !isRestoringSession else { return }
        saveSessionTask?.cancel()
        let state = CullSessionState(
            decisions: decisions,
            burstKeeperIds: burstKeeperIds.mapValues { Array($0).sorted() },
            selectedCategory: criteria.category,
            selectedItemId: selectedItemId,
            selectedBurstFrameId: selectedBurstFrameId,
            sortOption: criteria.sortOption,
            downscalePreset: downscalePreset,
            videoTranscodePreset: executionOptions.videoTranscodePreset,
            executionOptions: executionOptions,
            mediaServerURL: thresholds.mediaServerURL,
            autoWarmOnLaunch: thresholds.autoWarmOnLaunch,
            updatedAt: Date()
        )
        let store = sessionStore
        saveSessionTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            try? store.saveSession(state)
        }
    }

    public func refreshNASAvailability() {
        if demoMode {
            nasAvailable = true
            unraidIndexSummary = "A4000 Index: 155,776 files (RTX A4000)"
            return
        }
        let path = thresholds.nasPhotosPath
        let idxPath = thresholds.unraidIndexPath
        Task.detached(priority: .utility) { [weak self] in
            let available = NASBackupIndex(rootPath: path).isAvailable
            let summary = UnraidIndex.loadSummaryLabel(from: idxPath)
            await MainActor.run {
                guard let self, self.thresholds.nasPhotosPath == path else { return }
                self.nasAvailable = available
                self.unraidIndexSummary = summary
            }
        }
    }

    public var isAuthorized: Bool {
        demoMode || authStatus == .authorized || authStatus == .limited
    }

    public var allItems: [MediaItem] {
        snapshot?.items ?? []
    }

    private func ensureFilterCache() {
        if cachedFilterRevision == filterRevision { return }
        cachedFilteredItems = FilterSortEngine.filterAndSort(
            items: allItems,
            decisions: decisions,
            criteria: criteria,
            preset: downscalePreset
        )
        let base = FilterSortEngine.categoryItems(items: allItems, criteria: criteria)
        cachedBreakdowns = FilterSortEngine.computeBreakdowns(items: base)
        cachedFilterRevision = filterRevision
    }

    public var filteredItems: [MediaItem] {
        ensureFilterCache()
        return cachedFilteredItems
    }

    public var selectedItem: MediaItem? {
        let list = filteredItems
        guard let id = selectedItemId else { return list.first }
        return list.first(where: { $0.id == id }) ?? list.first
    }

    public var selectedItems: [MediaItem] {
        if selectionExplicitlyCleared {
            return []
        }
        let list = filteredItems
        if !selectedItemIds.isEmpty {
            let matches = list.filter { selectedItemIds.contains($0.id) }
            if !matches.isEmpty {
                return matches
            }
        }
        return selectedItem.map { [$0] } ?? []
    }

    public var smartBatches: [SmartBatchSuggestion] {
        if cachedSmartBatchFilterRev != filterRevision || cachedSmartBatchQueueRev != queueRevision {
            cachedSmartBatches = SmartBatchEngine.suggestBatches(
                items: filteredItems,
                category: criteria.category,
                decisions: decisions,
                burstKeeperIds: burstKeeperIds,
                preset: downscalePreset,
                videoPreset: executionOptions.videoTranscodePreset
            )
            cachedSmartBatchFilterRev = filterRevision
            cachedSmartBatchQueueRev = queueRevision
        }
        return cachedSmartBatches
    }

    private func focusSingleItem(_ id: String?, burstFrameId: String? = nil) {
        selectedItemId = id
        if let id {
            selectedItemIds = [id]
            selectionAnchorId = id
            selectionExplicitlyCleared = false
        } else {
            selectedItemIds.removeAll()
            selectionAnchorId = nil
        }
        selectedBurstFrameId = burstFrameId
    }

    public var breakdowns: (byExtension: [BreakdownBucket], byYear: [BreakdownBucket], byAlbum: [BreakdownBucket]) {
        ensureFilterCache()
        return cachedBreakdowns
    }

    public var queueSummary: QueueSummary {
        if cachedQueueRevision != queueRevision {
            cachedQueueSummary = FilterSortEngine.summarizeQueue(
                items: allItems,
                decisions: decisions,
                burstKeeperIds: burstKeeperIds,
                preset: downscalePreset,
                videoPreset: executionOptions.videoTranscodePreset
            )
            cachedQueueRevision = queueRevision
        }
        return cachedQueueSummary
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var isModalOpen: Bool { showApplySheet || showReceiptsSheet || showShortcutsHelp }

    public var quickQueueAction: CullDecision {
        switch criteria.category {
        case .hugeVideos:
            return .stageAlbum
        default:
            return criteria.category.primaryCullAction
        }
    }

    public var quickQueueActionLabel: String {
        switch criteria.category {
        case .rawPlusJpeg: return "Strip RAW"
        case .hugeVideos: return "Stage for Review"
        case .largePhotos: return "Downscale"
        case .bursts: return "Keep Best · Del Rest"
        case .standaloneRaw: return "Convert RAW"
        }
    }

    public func eligibleQuickQueueItems() -> [MediaItem] {
        var seenDuplicateGroups: Set<String> = []
        var result: [MediaItem] = []
        for item in filteredItems {
            guard decisions[item.id] == nil else { continue }
            guard item.isSafeDefault && !item.isFavorite else { continue }
            if item.category == .hugeVideos {
                guard item.nasBackupVerified else { continue }
                if let dupId = item.duplicateGroupId {
                    // Always protect at least one copy (first/largest encountered) in each duplicate group
                    if !seenDuplicateGroups.contains(dupId) {
                        seenDuplicateGroups.insert(dupId)
                        continue
                    }
                }
            }
            result.append(item)
        }
        return result
    }

    public func count(for category: CleanupCategory) -> Int {
        allItems.filter { item in
            guard item.category == category else { return false }
            if category == .hugeVideos && criteria.minVideoMB > 0 {
                return item.totalBytes >= Int64(criteria.minVideoMB) * 1_000_000
            }
            if category == .largePhotos && criteria.minLargePhotoMB > 0 {
                return item.primaryBytes >= Int64(criteria.minLargePhotoMB) * 1_000_000 ||
                    (item.megapixels >= 24.0 && item.primaryBytes >= 8_000_000)
            }
            return true
        }.count
    }

    public func bytes(for category: CleanupCategory) -> Int64 {
        allItems.filter { item in
            guard item.category == category else { return false }
            if category == .hugeVideos && criteria.minVideoMB > 0 {
                return item.totalBytes >= Int64(criteria.minVideoMB) * 1_000_000
            }
            if category == .largePhotos && criteria.minLargePhotoMB > 0 {
                return item.primaryBytes >= Int64(criteria.minLargePhotoMB) * 1_000_000 ||
                    (item.megapixels >= 24.0 && item.primaryBytes >= 8_000_000)
            }
            return true
        }.reduce(Int64(0)) { sum, item in
            switch category {
            case .rawPlusJpeg: return sum + item.primaryBytes
            case .largePhotos, .standaloneRaw: return sum + item.primaryBytes
            case .hugeVideos, .bursts: return sum + item.totalBytes
            }
        }
    }

    public func selectCategory(_ category: CleanupCategory) {
        clearSiblingCompare()
        criteria.category = category
        criteria.extensionFilter = nil
        criteria.yearFilter = nil
        if category == .bursts {
            criteria.sortOption = .mostFrames
        } else if criteria.sortOption == .mostFrames {
            criteria.sortOption = .largestFirst
        }
        let first = filteredItems.first
        selectionExplicitlyCleared = false
        focusSingleItem(first?.id, burstFrameId: first?.burstFrames.first?.id)
    }

    // MARK: - Multi-Selection & Smart Batches

    public func provenance(for item: MediaItem) -> ImageProvenance? {
        item.provenance ?? liveProvenance[item.id]
    }

    public func siblings(for item: MediaItem) -> [SiblingAssetRef] {
        let embedded = item.relatedVersions
        return embedded.isEmpty ? (liveSiblings[item.id] ?? []) : embedded
    }

    public var activeCompareSibling: SiblingAssetRef? {
        guard let sib = compareSibling,
              let current = selectedItem,
              compareSiblingOwnerId == current.id,
              siblings(for: current).contains(where: { $0.id == sib.id }) else {
            return nil
        }
        return sib
    }

    public func openSiblingCompare(_ sibling: SiblingAssetRef) {
        compareSiblingOwnerId = selectedItem?.id
        compareSibling = sibling
        viewMode = .loupe
    }

    public func clearSiblingCompare() {
        compareSibling = nil
        compareSiblingOwnerId = nil
    }

    private func resetMediaServerState() {
        serverGeneration += 1
        warmPollTask?.cancel()
        warmPollTask = nil
        indexerPollTask?.cancel()
        indexerPollTask = nil
        lastObservedIndexerStatus = nil
        lastObservedIndexGeneratedAt = nil
        mediaServerReachable = false
        mediaServerCachedCount = 0
        mediaServerCacheBytes = 0
        mediaServerWarmStatus = nil
        indexerStatus = nil
        showStartupWarmBanner = false
        isStartingServerWarm = false
    }

    public func checkMediaServerOnLaunch() {
        performMediaServerCheck(allowLaunchAutoWarm: true, showBannerIfIdle: true)
    }

    public func testMediaServerConnection() {
        performMediaServerCheck(allowLaunchAutoWarm: false, showBannerIfIdle: false)
    }

    private func performMediaServerCheck(allowLaunchAutoWarm: Bool, showBannerIfIdle: Bool) {
        let rawURL = thresholds.mediaServerURL
        let nasRoot = thresholds.nasPhotosPath
        if demoMode {
            if UnraidMediaServerClient.normalizedBaseURL(rawURL) != nil {
                mediaServerReachable = true
            }
            return
        }
        serverGeneration += 1
        let gen = serverGeneration
        guard let baseURL = UnraidMediaServerClient.normalizedBaseURL(rawURL) else {
            resetMediaServerState()
            Task { await ThumbnailService.shared.configureMediaServer(baseURL: rawURL, nasRootPath: nasRoot, enabled: false) }
            return
        }
        Task { await ThumbnailService.shared.configureMediaServer(baseURL: rawURL, nasRootPath: nasRoot, enabled: false) }
        Task { @MainActor in
            guard let health = await UnraidMediaServerClient.checkHealth(baseURL: baseURL), health.ok else {
                guard gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
                self.mediaServerReachable = false
                self.showStartupWarmBanner = false
                await ThumbnailService.shared.configureMediaServer(baseURL: rawURL, nasRootPath: nasRoot, enabled: false)
                if !allowLaunchAutoWarm {
                    self.showToast("Could not reach preview server at \(rawURL).")
                }
                return
            }
            guard gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
            self.mediaServerReachable = true
            self.mediaServerCachedCount = health.cachedCount
            self.mediaServerCacheBytes = health.cacheBytes
            if let idx = health.indexerStatus {
                self.indexerStatus = idx
                self.lastObservedIndexerStatus = idx.status
                self.lastObservedIndexGeneratedAt = idx.indexGeneratedAt
            }
            await ThumbnailService.shared.configureMediaServer(baseURL: rawURL, nasRootPath: nasRoot, enabled: true)
            self.pollIndexerStatus(baseURL: baseURL, rawURL: rawURL, gen: gen)

            let hasNasItems = self.allItems.contains { $0.nasBackupPath != nil }
            if let active = health.activeJob, active.isRunning {
                self.mediaServerWarmStatus = active
                self.showStartupWarmBanner = false
                self.pollWarmStatus(baseURL: baseURL, rawURL: rawURL, gen: gen)
            } else {
                // Reconcile any stale running status on reconnect
                self.warmPollTask?.cancel()
                self.warmPollTask = nil
                self.mediaServerWarmStatus = health.activeJob
                if allowLaunchAutoWarm && self.thresholds.autoWarmOnLaunch && hasNasItems {
                    self.showStartupWarmBanner = false
                    self.startServerWarm()
                } else if showBannerIfIdle && hasNasItems {
                    self.showStartupWarmBanner = true
                } else if !allowLaunchAutoWarm {
                    self.showToast("Connected · \(health.cachedCount) cached (\(ByteFmt.compact(health.cacheBytes)) on SSD).")
                }
            }
            self.hydrateVisibleProvenanceFromServer()
        }
    }

    public func dismissStartupWarmBanner() {
        showStartupWarmBanner = false
    }

    public func startServerWarm() {
        guard !isStartingServerWarm, mediaServerWarmStatus?.isRunning != true else { return }
        showStartupWarmBanner = false
        if demoMode {
            mediaServerReachable = true
            mediaServerWarmStatus = MediaServerWarmStatus(jobId: "demo", status: "running", total: 44573, processed: 18420, cachedHits: 14100, generated: 4320, failed: 0, cacheBytes: 1_420_000_000, ratePerSec: 18.4)
            return
        }
        let rawURL = thresholds.mediaServerURL
        let gen = serverGeneration
        guard let baseURL = UnraidMediaServerClient.normalizedBaseURL(rawURL) else {
            showToast("Set a valid Unraid Preview Server URL first.")
            return
        }
        let paths = UnraidMediaServerClient.prioritizedWarmPaths(items: allItems, nasRootPath: thresholds.nasPhotosPath)
        guard !paths.isEmpty else {
            showToast("No NAS-matched items to warm yet.")
            return
        }
        isStartingServerWarm = true
        Task { @MainActor in
            let st = await UnraidMediaServerClient.startWarm(baseURL: baseURL, relativePaths: paths, maxSide: 640)
            guard gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
            self.isStartingServerWarm = false
            guard let st else {
                self.showToast("Could not reach Unraid Preview Server.")
                return
            }
            self.mediaServerReachable = true
            self.mediaServerWarmStatus = st
            self.showToast("Warming \(st.total) preview(s) & provenance on Unraid SSD.")
            self.pollWarmStatus(baseURL: baseURL, rawURL: rawURL, gen: gen)
        }
    }

    public func cancelServerWarm() {
        if demoMode {
            mediaServerWarmStatus = nil
            return
        }
        let rawURL = thresholds.mediaServerURL
        let gen = serverGeneration
        guard let baseURL = UnraidMediaServerClient.normalizedBaseURL(rawURL) else { return }
        Task { @MainActor in
            guard let st = await UnraidMediaServerClient.cancelWarm(baseURL: baseURL) else {
                guard gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
                self.showToast("Could not confirm cancellation — checking server status.")
                self.pollWarmStatus(baseURL: baseURL, rawURL: rawURL, gen: gen)
                return
            }
            guard gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
            self.mediaServerWarmStatus = st
            if !st.isRunning {
                self.warmPollTask?.cancel()
                self.warmPollTask = nil
                self.showToast("Stopped server preview warm.")
            } else {
                self.pollWarmStatus(baseURL: baseURL, rawURL: rawURL, gen: gen)
            }
        }
    }

    private func pollWarmStatus(baseURL: URL, rawURL: String, gen: Int) {
        warmPollTask?.cancel()
        warmPollTask = Task { @MainActor [weak self] in
            var tick = 0
            var failures = 0
            let nasRoot = self?.thresholds.nasPhotosPath ?? "/Volumes/Media/Photos"
            while let self, !Task.isCancelled, gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL {
                let delaySec = failures == 0 ? 1.5 : Double(min(6, failures * 2))
                try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                guard !Task.isCancelled, gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
                guard let st = await UnraidMediaServerClient.fetchWarmStatus(baseURL: baseURL) else {
                    failures += 1
                    if failures >= 3 {
                        self.mediaServerReachable = false
                        await ThumbnailService.shared.configureMediaServer(baseURL: rawURL, nasRootPath: nasRoot, enabled: false)
                        self.showToast("Lost connection to Unraid Preview Server. Click Test to reconnect.")
                        return
                    }
                    continue
                }
                failures = 0
                self.mediaServerReachable = true
                self.mediaServerWarmStatus = st
                self.mediaServerCacheBytes = st.cacheBytes
                tick += 1
                if tick % 4 == 0 || !st.isRunning {
                    if let h = await UnraidMediaServerClient.checkHealth(baseURL: baseURL),
                       gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL {
                        self.mediaServerCachedCount = h.cachedCount
                        self.mediaServerCacheBytes = h.cacheBytes
                    }
                    self.hydrateVisibleProvenanceFromServer()
                }
                if !st.isRunning {
                    if st.status == "completed" {
                        let okCount = st.cachedHits + st.generated
                        if st.failed > 0 {
                            self.showToast("Unraid server warmed \(okCount) item(s) (\(st.failed) failed) · \(ByteFmt.compact(st.cacheBytes)) on SSD.")
                        } else {
                            self.showToast("Unraid server warmed \(okCount) item(s) (\(ByteFmt.compact(st.cacheBytes)) on SSD).")
                        }
                    }
                    return
                }
            }
        }
    }

    private func pollIndexerStatus(baseURL: URL, rawURL: String, gen: Int) {
        indexerPollTask?.cancel()
        indexerPollTask = Task { @MainActor [weak self] in
            var failures = 0
            var fetchImmediately = (self?.indexerStatus == nil)
            while let self, !Task.isCancelled, gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL {
                if !fetchImmediately {
                    let delaySec: Double = failures > 0
                        ? min(30.0, 3.0 * pow(2.0, Double(min(4, failures - 1))))
                        : ((self.indexerStatus?.isActive == true) ? 3.0 : 15.0)
                    try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                }
                fetchImmediately = false
                guard !Task.isCancelled, gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
                guard let st = await UnraidMediaServerClient.fetchIndexerStatus(baseURL: baseURL) else {
                    guard !Task.isCancelled, gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
                    failures += 1
                    if failures >= 3, let cur = self.indexerStatus, cur.available, cur.status != "disconnected" {
                        self.indexerStatus = MediaServerIndexerStatus(
                            available: true,
                            status: "disconnected",
                            totalFiles: cur.totalFiles,
                            cachedAtStart: cur.cachedAtStart,
                            todoTotal: cur.todoTotal,
                            processedInRun: cur.processedInRun,
                            completedFiles: cur.completedFiles,
                            failedCount: cur.failedCount,
                            ratePerSec: 0,
                            etaSeconds: nil,
                            deviceMode: cur.deviceMode,
                            gpuName: cur.gpuName,
                            updatedAt: cur.updatedAt,
                            exactDupGroups: cur.exactDupGroups,
                            nearDupGroups: cur.nearDupGroups,
                            indexTotalFiles: cur.indexTotalFiles,
                            indexGeneratedAt: cur.indexGeneratedAt,
                            indexBytes: cur.indexBytes,
                            error: "Connection lost — retrying…"
                        )
                    }
                    continue
                }
                guard !Task.isCancelled, gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL else { return }
                failures = 0
                let prevStatus = self.lastObservedIndexerStatus
                let prevGeneratedAt = self.lastObservedIndexGeneratedAt
                self.lastObservedIndexerStatus = st.status
                if let genAt = st.indexGeneratedAt {
                    self.lastObservedIndexGeneratedAt = genAt
                }
                self.indexerStatus = st

                let wasActive = prevStatus == "scanning" || prevStatus == "running" || prevStatus == "exporting" || prevStatus == "stalled" || prevStatus == "disconnected"
                let exportUpdated = (st.indexGeneratedAt != nil && st.indexGeneratedAt != prevGeneratedAt && prevGeneratedAt != nil)
                if (wasActive && (st.status == "completed" || st.status == "partial")) || exportUpdated {
                    self.refreshNASAvailability()
                    if st.status == "completed" {
                        self.showToast("A4000 Index complete — \(st.totalFiles.formatted()) files indexed.")
                    } else if st.status == "partial" {
                        self.showToast("Index finished with \(st.failedCount) failed file(s) — rerun to retry.")
                    }
                }
            }
        }
    }

    public func hydrateVisibleProvenanceFromServer() {
        guard !demoMode,
              mediaServerReachable,
              let baseURL = UnraidMediaServerClient.normalizedBaseURL(thresholds.mediaServerURL) else {
            return
        }
        let rawURL = thresholds.mediaServerURL
        let gen = serverGeneration
        let nasRoot = thresholds.nasPhotosPath
        let candidates = filteredItems.prefix(64)
        var relToIds: [String: [String]] = [:]
        var relPaths: [String] = []
        for item in candidates where item.provenance == nil && liveProvenance[item.id] == nil {
            if let rel = UnraidMediaServerClient.relativeNasPath(nasPath: item.nasBackupPath, nasRootPath: nasRoot) {
                if relToIds[rel] == nil { relPaths.append(rel) }
                relToIds[rel, default: []].append(item.id)
            }
        }
        guard !relPaths.isEmpty else { return }
        Task { @MainActor [weak self] in
            let found = await UnraidMediaServerClient.fetchProvenanceBatch(
                baseURL: baseURL,
                relativePaths: relPaths,
                computeMissing: false
            )
            guard let self, gen == self.serverGeneration, self.thresholds.mediaServerURL == rawURL, !found.isEmpty else { return }
            for (rel, prov) in found {
                for id in (relToIds[rel] ?? []) {
                    if self.liveProvenance[id] == nil {
                        self.liveProvenance[id] = prov
                    }
                }
            }
        }
    }

    public func scheduleInspectSelectedItem() {
        inspectTask?.cancel()
        guard !demoMode,
              let item = selectedItem,
              item.category == .largePhotos || item.category == .standaloneRaw || item.category == .rawPlusJpeg else {
            return
        }
        let itemId = item.id
        let primaryAssetId = item.primaryAssetId
        let filename = item.filename
        let creationDate = item.creationDate
        let nasBackupPath = item.nasBackupPath
        let nasRootPath = thresholds.nasPhotosPath
        let includeHidden = thresholds.includeHiddenAssets
        let serverURL = mediaServerReachable ? UnraidMediaServerClient.normalizedBaseURL(thresholds.mediaServerURL) : nil

        let needProvenance = item.provenance == nil && liveProvenance[itemId] == nil
        let needSiblings = item.relatedVersions.isEmpty && liveSiblings[itemId] == nil && item.category == .largePhotos && creationDate != nil
        guard needProvenance || needSiblings else { return }

        inspectTask = Task.detached(priority: .utility) { [weak self] in
            // Debounce rapid arrow-key / Stream Deck scrubbing before touching disk or PhotoKit.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }

            var foundProv: ImageProvenance? = nil
            if needProvenance {
                if let serverURL,
                   let rel = UnraidMediaServerClient.relativeNasPath(nasPath: nasBackupPath, nasRootPath: nasRootPath) {
                    let batch = await UnraidMediaServerClient.fetchProvenanceBatch(
                        baseURL: serverURL,
                        relativePaths: [rel],
                        computeMissing: true
                    )
                    foundProv = batch[rel]
                }
                if Task.isCancelled { return }
                if foundProv == nil, let path = nasBackupPath, FileManager.default.fileExists(atPath: path) {
                    foundProv = ImageProvenanceReader.read(from: URL(fileURLWithPath: path), sourceLabel: "NAS")
                }
                if Task.isCancelled { return }
                if foundProv == nil,
                   let asset = PHAsset.fetchAssets(withLocalIdentifiers: [primaryAssetId], options: nil).firstObject {
                    let resources = PHAssetResource.assetResources(for: asset)
                    let primaryBytes = resources.first(where: { $0.type == .photo }).map { PhotoKitHelpers.resourceByteSize($0) } ?? 0
                    // Avoid loading >512 MB originals fully into RAM when no NAS copy is available for lazy header reading.
                    if primaryBytes == 0 || primaryBytes <= 512 * 1024 * 1024 {
                        final class ReqBox: @unchecked Sendable {
                            var id: PHImageRequestID = PHInvalidImageRequestID
                        }
                        let box = ReqBox()
                        let localData: Data? = await withTaskCancellationHandler {
                            await withCheckedContinuation { cont in
                                let opts = PHImageRequestOptions()
                                opts.isNetworkAccessAllowed = false
                                opts.isSynchronous = false
                                opts.version = .original
                                var resumed = false
                                box.id = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, info in
                                    let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                                    guard !resumed else { return }
                                    resumed = true
                                    cont.resume(returning: cancelled ? nil : data)
                                }
                            }
                        } onCancel: {
                            if box.id != PHInvalidImageRequestID {
                                PHImageManager.default().cancelImageRequest(box.id)
                            }
                        }
                        if let localData, !Task.isCancelled {
                            foundProv = ImageProvenanceReader.read(from: localData, sourceLabel: "Local Photos")
                        }
                    }
                }
            }
            if Task.isCancelled { return }

            var foundSiblings: [SiblingAssetRef]? = nil
            if needSiblings, let date = creationDate {
                let opts = PHFetchOptions()
                opts.includeHiddenAssets = includeHidden
                opts.includeAssetSourceTypes = .typeUserLibrary
                opts.includeAllBurstAssets = false
                opts.predicate = NSPredicate(
                    format: "creationDate >= %@ AND creationDate <= %@",
                    date.addingTimeInterval(-120) as NSDate,
                    date.addingTimeInterval(120) as NSDate
                )
                let windowAssets = PHAsset.fetchAssets(with: .image, options: opts)
                var entries: [ImageIndexEntry] = []
                var byId: [String: PHAsset] = [:]
                for i in 0..<windowAssets.count {
                    if Task.isCancelled { return }
                    let a = windowAssets.object(at: i)
                    let aid = a.localIdentifier
                    let extInfo = PhotoKitHelpers.extendedInfo(a)
                    var fname = extInfo.filename ?? ""
                    var utiStr: String? = nil
                    if fname.isEmpty {
                        let resources = PHAssetResource.assetResources(for: a)
                        if let best = resources.first(where: { $0.type == .photo }) ?? resources.first {
                            fname = PhotoKitHelpers.resourceFilename(best)
                            utiStr = PhotoKitHelpers.resourceUTI(best)
                        }
                    }
                    // Keep candidate eligibility identical to PhotoKitScanner's nonRawIndex (exclude RAWs).
                    if PairingEngine.isRawUTI(utiStr, filename: fname) { continue }
                    entries.append(ImageIndexEntry(
                        id: aid,
                        filename: fname,
                        uti: utiStr,
                        creationDate: a.creationDate,
                        pixelWidth: a.pixelWidth,
                        pixelHeight: a.pixelHeight,
                        isFavorite: a.isFavorite,
                        isScreenshot: a.mediaSubtypes.contains(.photoScreenshot),
                        hasUserAdjustments: PhotoKitHelpers.hasUserAdjustments(a),
                        hasLocation: a.location != nil,
                        caption: extInfo.caption,
                        keywords: extInfo.keywords
                    ))
                    byId[aid] = a
                }
                let matches = PairingEngine.findSiblingEntries(
                    forId: primaryAssetId,
                    filename: filename,
                    creationDate: date,
                    candidates: entries
                )
                let nasIndex = NASBackupIndex(rootPath: nasRootPath)
                let nasReady = nasIndex.isAvailable
                var refs: [SiblingAssetRef] = []
                for (entry, reason) in matches {
                    if Task.isCancelled { return }
                    var sibBytes: Int64 = 0
                    var sibName = entry.filename
                    var sibUTI = entry.uti ?? "public.jpeg"
                    if let sibAsset = byId[entry.id] {
                        let sRes = PHAssetResource.assetResources(for: sibAsset)
                        if let sBest = sRes.first(where: { $0.type == .photo }) ?? sRes.first {
                            sibBytes = PhotoKitHelpers.resourceByteSize(sBest)
                            sibName = PhotoKitHelpers.resourceFilename(sBest)
                            sibUTI = PhotoKitHelpers.resourceUTI(sBest)
                        }
                    }
                    let sibNas = nasReady ? nasIndex.findBackup(filename: sibName, creationDate: entry.creationDate, expectedBytes: sibBytes) : nil
                    refs.append(SiblingAssetRef(
                        id: entry.id,
                        filename: sibName,
                        uti: sibUTI,
                        bytes: sibBytes,
                        pixelWidth: entry.pixelWidth,
                        pixelHeight: entry.pixelHeight,
                        creationDate: entry.creationDate,
                        hasUserAdjustments: entry.hasUserAdjustments,
                        isFavorite: entry.isFavorite,
                        nasBackupPath: sibNas?.path,
                        matchReason: reason
                    ))
                }
                refs.sort { a, b in
                    let aComp = PairingEngine.isCompressedPhotoUTI(a.uti, filename: a.filename)
                    let bComp = PairingEngine.isCompressedPhotoUTI(b.uti, filename: b.filename)
                    if aComp != bComp { return aComp }
                    return a.bytes < b.bytes
                }
                foundSiblings = refs
            }

            if Task.isCancelled { return }
            let finalProv = foundProv
            let finalSibs = foundSiblings
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                if let finalProv {
                    self.liveProvenance[itemId] = finalProv
                }
                if let finalSibs {
                    self.liveSiblings[itemId] = finalSibs
                }
            }
        }
    }

    public func handleCardClick(itemId: String, commandHeld: Bool, shiftHeld: Bool) {
        let list = filteredItems
        selectionExplicitlyCleared = false
        if shiftHeld {
            let anchorId = selectionAnchorId ?? selectedItemId ?? itemId
            if let aIdx = list.firstIndex(where: { $0.id == anchorId }),
               let bIdx = list.firstIndex(where: { $0.id == itemId }) {
                let rangeIds = Set(list[min(aIdx, bIdx)...max(aIdx, bIdx)].map(\.id))
                selectedItemIds = commandHeld ? selectedItemIds.union(rangeIds) : rangeIds
            } else {
                selectedItemIds = [itemId]
                selectionAnchorId = itemId
            }
            selectedItemId = itemId
            selectedBurstFrameId = list.first(where: { $0.id == itemId })?.burstFrames.first?.id
            return
        }
        if commandHeld {
            toggleItemSelection(itemId)
            return
        }
        focusSingleItem(itemId, burstFrameId: list.first(where: { $0.id == itemId })?.burstFrames.first?.id)
    }

    public func toggleItemSelection(_ itemId: String) {
        if selectedItemIds.isEmpty, !selectionExplicitlyCleared,
           let existing = selectedItemId, filteredItems.contains(where: { $0.id == existing }) {
            selectedItemIds.insert(existing)
        }
        if selectedItemIds.contains(itemId) {
            selectedItemIds.remove(itemId)
            if selectedItemIds.isEmpty {
                selectedItemId = nil
                selectionAnchorId = nil
                selectionExplicitlyCleared = true
                return
            }
            if selectedItemId == itemId {
                selectedItemId = filteredItems.first(where: { selectedItemIds.contains($0.id) })?.id
            }
        } else {
            selectedItemIds.insert(itemId)
            selectedItemId = itemId
            selectionExplicitlyCleared = false
        }
        selectionAnchorId = itemId
        selectedBurstFrameId = filteredItems.first(where: { $0.id == selectedItemId })?.burstFrames.first?.id
    }

    public func selectAllVisible() {
        let list = filteredItems
        guard !list.isEmpty else { return }
        selectionExplicitlyCleared = false
        selectedItemIds = Set(list.map(\.id))
        if selectedItemId == nil || !selectedItemIds.contains(selectedItemId!) {
            selectedItemId = list.first?.id
        }
        selectionAnchorId = list.first?.id
        showToast("Selected \(list.count) visible item(s).")
    }

    public func clearMultiSelection() {
        selectionExplicitlyCleared = false
        if let sid = selectedItemId, filteredItems.contains(where: { $0.id == sid }) {
            focusSingleItem(sid, burstFrameId: filteredItems.first(where: { $0.id == sid })?.burstFrames.first?.id)
        } else if let first = filteredItems.first {
            focusSingleItem(first.id, burstFrameId: first.burstFrames.first?.id)
        } else {
            focusSingleItem(nil)
        }
    }

    public func selectSmartBatch(_ batch: SmartBatchSuggestion) {
        if criteria.category != batch.category {
            selectCategory(batch.category)
        }
        viewMode = .grid
        selectionExplicitlyCleared = false
        let wanted = Set(batch.itemIds)
        selectedItemIds = wanted
        selectedItemId = batch.itemIds.first
        selectionAnchorId = batch.itemIds.first
        selectedBurstFrameId = allItems.first(where: { $0.id == batch.itemIds.first })?.burstFrames.first?.id
        showToast("Selected \(batch.itemIds.count) item(s) from \(batch.title) — press F / D / H / R / X or pick an action.")
    }

    public func setDecisionForItems(_ decision: CullDecision, itemIds: [String], toastLabel: String? = nil) {
        guard !isApplying, !itemIds.isEmpty else { return }
        let byId = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })
        var nextDecisions = decisions
        var nextKeepers = burstKeeperIds
        var keepersChanged = false
        var backup: [(String, CullDecision?)] = []
        var keeperBackup: [(String, Set<String>?)] = []
        var applied = 0
        var skipped = 0

        for id in itemIds {
            guard let item = byId[id] else {
                skipped += 1
                continue
            }
            let valid: Bool = {
                switch decision {
                case .undecided, .keep, .delete, .archiveAndDelete, .archiveOnly, .stageAlbum:
                    return true
                case .stripRaw:
                    return item.category == .rawPlusJpeg
                case .downscale:
                    return item.category == .largePhotos || item.category == .standaloneRaw
                case .transcodeVideo:
                    return item.category == .hugeVideos && !item.isProtectedVideoSubtypeForTranscode
                case .keepBestDeleteRest:
                    return item.category == .bursts
                }
            }()
            guard valid else {
                skipped += 1
                continue
            }
            backup.append((id, nextDecisions[id]))
            if decision == .undecided {
                nextDecisions.removeValue(forKey: id)
            } else {
                nextDecisions[id] = decision
                if decision == .keepBestDeleteRest && item.category == .bursts && nextKeepers[id] == nil {
                    keeperBackup.append((id, nil))
                    nextKeepers[id] = effectiveKeeperIds(for: item)
                    keepersChanged = true
                }
            }
            applied += 1
        }

        guard applied > 0 else {
            showToast("No selected items support that action.")
            return
        }
        undoStack.append(UndoEntry(
            itemId: "",
            previousDecision: nil,
            previousKeepers: nil,
            previousSelectedBurstFrameId: nil,
            bulkRestore: backup,
            bulkKeeperRestore: keeperBackup.isEmpty ? nil : keeperBackup
        ))
        // Publish each dictionary ONCE per batch to avoid O(N^2) cache/session work
        decisions = nextDecisions
        if keepersChanged {
            burstKeeperIds = nextKeepers
        }
        lastReceipt = nil
        let verb = decision == .undecided ? "Cleared" : "Queued \(decision.shortLabel) on"
        let prefix = toastLabel.map { "\($0): " } ?? ""
        let skipSuffix = skipped > 0 ? " (\(skipped) skipped)" : ""
        showToast("\(prefix)\(verb) \(applied) item(s)\(skipSuffix) · ⌘Z to undo")
    }

    public func requestAuthAndScan() {
        Task {
            if !demoMode {
                let status = await PhotoKitScanner.requestAuthorization()
                self.authStatus = status
                if status == .authorized || status == .limited {
                    await runScan()
                }
            } else {
                await runScan()
            }
        }
    }

    public func runScan() async {
        guard !isScanning, !isApplying else {
            if isApplying { showToast("Wait for active apply to finish before scanning.") }
            return
        }
        scanGeneration += 1
        let activeGen = scanGeneration
        isScanning = true
        scanError = nil
        scanPhase = "Starting scan"
        scanFraction = 0.02
        scanDetail = "Preparing PhotoKit…"
        refreshNASAvailability()

        if demoMode {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard activeGen == scanGeneration, !isApplying else {
                isScanning = false
                return
            }
            let snap = MockLibraryGenerator.makeSnapshot(thresholds: thresholds)
            self.snapshot = snap
            self.scanFraction = 1.0
            self.scanPhase = "Complete"
            self.isScanning = false
            self.selectedItemId = filteredItems.first?.id
            showToast("Demo scan complete (\(snap.items.count) items).")
            return
        }

        do {
            let currentThresholds = self.thresholds
            let snap = try await PhotoKitScanner.scanLibrary(thresholds: currentThresholds) { prog in
                Task { @MainActor in
                    guard activeGen == self.scanGeneration else { return }
                    self.scanPhase = prog.phase
                    self.scanFraction = prog.fraction
                    self.scanDetail = prog.detail
                }
            }
            guard activeGen == scanGeneration, !isApplying else {
                isScanning = false
                return
            }
            invalidateChangedBurstDecisions(previous: self.snapshot, next: snap)
            self.liveProvenance.removeAll()
            self.liveSiblings.removeAll()
            self.clearSiblingCompare()
            self.snapshot = snap
            self.lastReceipt = nil
            try? receiptStore.saveAuditCache(snap)
            self.selectedItemId = filteredItems.first?.id
            self.selectedBurstFrameId = filteredItems.first?.burstFrames.first?.id
            showToast("Scan complete — \(snap.items.count) items found.")
        } catch {
            if activeGen == scanGeneration {
                self.scanError = error.localizedDescription
            }
        }
        if activeGen == scanGeneration {
            isScanning = false
        }
    }

    private func invalidateChangedBurstDecisions(previous: AuditSnapshot?, next: AuditSnapshot) {
        guard let previous else { return }
        let toInvalidate = BurstEngine.burstIdsToInvalidateAfterRescan(
            previous: previous,
            next: next,
            decisions: decisions,
            burstKeeperIds: burstKeeperIds
        )
        var invalidated = 0
        for burstId in toInvalidate {
            if decisions.removeValue(forKey: burstId) != nil { invalidated += 1 }
            burstKeeperIds.removeValue(forKey: burstId)
            selectedItemIds.remove(burstId)
        }
        if !toInvalidate.isEmpty {
            undoStack.removeAll { entry in
                if toInvalidate.contains(entry.itemId) { return true }
                if let bulk = entry.bulkRestore, bulk.contains(where: { toInvalidate.contains($0.0) }) { return true }
                if let kBulk = entry.bulkKeeperRestore, kBulk.contains(where: { toInvalidate.contains($0.0) }) { return true }
                return false
            }
        }
        if invalidated > 0 {
            showToast("Cleared \(invalidated) stale burst decision(s) after rescan.")
        }
    }

    // MARK: - Culling & Undo (One unified bulk decision per item across all 5 categories)

    public func effectiveDecision(for item: MediaItem) -> CullDecision {
        FilterSortEngine.effectiveDecision(for: item, decisions: decisions)
    }

    public func effectiveKeeperIds(for item: MediaItem) -> Set<String> {
        item.effectiveKeeperIds(overrides: burstKeeperIds[item.id])
    }

    public func setDecision(_ decision: CullDecision, for itemId: String, advanceIfAppropriate: Bool = true) {
        guard let target = allItems.first(where: { $0.id == itemId }) else { return }

        // Capture successor BEFORE mutating decisions so Undecided mode never jumps to index 0
        let preList = filteredItems
        let preIdx = preList.firstIndex(where: { $0.id == itemId })
        var desiredSuccessorId: String?
        if let idx = preIdx {
            if idx + 1 < preList.count {
                for next in preList[(idx + 1)...] where effectiveDecision(for: next) == .undecided {
                    desiredSuccessorId = next.id
                    break
                }
                if desiredSuccessorId == nil {
                    desiredSuccessorId = preList[idx + 1].id
                }
            } else if idx > 0 {
                desiredSuccessorId = preList[idx - 1].id
            }
        }

        let prev = decisions[itemId]
        undoStack.append(UndoEntry(
            itemId: itemId,
            previousDecision: prev,
            previousKeepers: burstKeeperIds[itemId],
            previousSelectedBurstFrameId: selectedBurstFrameId,
            bulkRestore: nil,
            bulkKeeperRestore: nil
        ))
        if decision == .undecided {
            decisions.removeValue(forKey: itemId)
        } else {
            decisions[itemId] = decision
            if target.category == .bursts && decision == .keepBestDeleteRest && burstKeeperIds[itemId] == nil {
                burstKeeperIds[itemId] = effectiveKeeperIds(for: target)
            }
        }
        lastReceipt = nil

        let postList = filteredItems
        let shouldAdvance = advanceIfAppropriate && autoAdvance && decision != .undecided
        if shouldAdvance || !postList.contains(where: { $0.id == selectedItemId }) {
            if let succ = desiredSuccessorId, let match = postList.first(where: { $0.id == succ }) {
                focusSingleItem(match.id, burstFrameId: match.burstFrames.first?.id)
            } else if let first = postList.first {
                focusSingleItem(first.id, burstFrameId: first.burstFrames.first?.id)
            } else {
                focusSingleItem(nil)
            }
        } else if target.category == .bursts, let fid = selectedBurstFrameId,
                  !target.burstFrames.contains(where: { $0.id == fid }) {
            selectedBurstFrameId = target.burstFrames.first?.id
        }
    }

    public func toggleBurstKeeper(burstId: String, frameId: String) {
        guard let item = allItems.first(where: { $0.id == burstId }), item.category == .bursts else { return }
        guard item.burstFrames.contains(where: { $0.id == frameId }) else { return }
        let prevKeepers = burstKeeperIds[burstId]
        var current = effectiveKeeperIds(for: item)
        if current.contains(frameId) {
            if current.count == 1 {
                showToast("Keep at least 1 frame (or use X to delete entire burst).")
                return
            }
            current.remove(frameId)
        } else {
            current.insert(frameId)
        }
        undoStack.append(UndoEntry(
            itemId: burstId,
            previousDecision: decisions[burstId],
            previousKeepers: prevKeepers,
            previousSelectedBurstFrameId: selectedBurstFrameId,
            bulkRestore: nil,
            bulkKeeperRestore: nil
        ))
        burstKeeperIds[burstId] = current
        lastReceipt = nil
    }

    public func queueSafeVisible(limit: Int? = nil) {
        let candidates = eligibleQuickQueueItems()
        let slice = limit.map { Array(candidates.prefix($0)) } ?? candidates
        guard !slice.isEmpty else {
            showToast("No eligible undecided items in current view.")
            return
        }
        let action = quickQueueAction
        let actionLabel = quickQueueActionLabel
        var nextDecisions = decisions
        var nextKeepers = burstKeeperIds
        var keepersChanged = false
        var backup: [(String, CullDecision?)] = []
        var keeperBackup: [(String, Set<String>?)] = []
        for item in slice {
            backup.append((item.id, nil))
            nextDecisions[item.id] = action
            if action == .keepBestDeleteRest && item.category == .bursts && nextKeepers[item.id] == nil {
                keeperBackup.append((item.id, nil))
                nextKeepers[item.id] = effectiveKeeperIds(for: item)
                keepersChanged = true
            }
        }
        undoStack.append(UndoEntry(
            itemId: "",
            previousDecision: nil,
            previousKeepers: nil,
            previousSelectedBurstFrameId: nil,
            bulkRestore: backup,
            bulkKeeperRestore: keeperBackup.isEmpty ? nil : keeperBackup
        ))
        decisions = nextDecisions
        if keepersChanged {
            burstKeeperIds = nextKeepers
        }
        lastReceipt = nil
        showToast("Queued \(slice.count) undecided item(s): \(actionLabel).")
    }

    public func clearQueue() {
        guard !isApplying else { return }
        // Preserve explicit Keep decisions and burst keeper picks; clear only pending actions
        let keptOnly = decisions.filter { !$0.value.isQueuedForExecution }
        let removed = decisions.count - keptOnly.count
        decisions = keptOnly
        lastReceipt = nil
        showToast("Cleared \(removed) pending action(s). Keep decisions preserved.")
    }

    public func resetAllDecisions() {
        guard !isApplying else { return }
        decisions.removeAll()
        burstKeeperIds.removeAll()
        undoStack.removeAll()
        lastReceipt = nil
        if !demoMode {
            sessionStore.clearSession()
        }
        showToast("Reset all review decisions (including Keeps).")
    }

    public func requestPauseAfterBatch() {
        guard isApplying else { return }
        pauseRequested = true
        executionControl?.requestPauseAfterBatch()
        showToast("Will pause cleanly after current batch finishes.")
    }

    public func discardPendingJournal() {
        sessionStore.clearActiveJournal()
        pendingJournal = nil
        showToast("Discarded interrupted journal.")
    }

    public func undo() {
        guard !isApplying else { return }
        guard let last = undoStack.popLast() else { return }
        lastReceipt = nil
        if let bulk = last.bulkRestore {
            var nextDecisions = decisions
            for (id, prev) in bulk {
                if let prev { nextDecisions[id] = prev } else { nextDecisions.removeValue(forKey: id) }
            }
            decisions = nextDecisions
            if let keeperBulk = last.bulkKeeperRestore {
                var nextKeepers = burstKeeperIds
                for (id, prevKeepers) in keeperBulk {
                    if let prevKeepers {
                        nextKeepers[id] = prevKeepers
                    } else {
                        nextKeepers.removeValue(forKey: id)
                    }
                }
                burstKeeperIds = nextKeepers
            }
            return
        }
        if let prev = last.previousDecision {
            decisions[last.itemId] = prev
        } else {
            decisions.removeValue(forKey: last.itemId)
        }
        if let prevKeepers = last.previousKeepers {
            burstKeeperIds[last.itemId] = prevKeepers
        } else {
            burstKeeperIds.removeValue(forKey: last.itemId)
        }
        // Only jump selection to undone item if it is visible in the current filtered view
        if let item = filteredItems.first(where: { $0.id == last.itemId }) {
            let fid: String?
            if item.category == .bursts {
                if let prevFid = last.previousSelectedBurstFrameId,
                   item.burstFrames.contains(where: { $0.id == prevFid }) {
                    fid = prevFid
                } else {
                    fid = item.burstFrames.first?.id
                }
            } else {
                fid = nil
            }
            focusSingleItem(item.id, burstFrameId: fid)
        }
    }

    public func selectRelative(offset: Int) {
        let list = filteredItems
        guard !list.isEmpty else { return }
        let currentIdx = list.firstIndex(where: { $0.id == selectedItemId }) ?? 0
        let nextIdx = max(0, min(list.count - 1, currentIdx + offset))
        focusSingleItem(list[nextIdx].id, burstFrameId: list[nextIdx].burstFrames.first?.id)
    }

    public func jumpToNextUndecided() {
        let list = filteredItems
        guard !list.isEmpty else { return }
        let start = list.firstIndex(where: { $0.id == selectedItemId }).map { $0 + 1 } ?? 0
        if start < list.count {
            for item in list[start...] where effectiveDecision(for: item) == .undecided {
                focusSingleItem(item.id, burstFrameId: item.burstFrames.first?.id)
                return
            }
        }
        // Wrap around from beginning
        if start > 0 {
            for item in list[..<min(start, list.count)] where effectiveDecision(for: item) == .undecided {
                focusSingleItem(item.id, burstFrameId: item.burstFrames.first?.id)
                return
            }
        }
        showToast("All visible items decided.")
    }

    // MARK: - Execution

    public func runExecution(dryRun: Bool, canary: Bool, resumeJournal: ExecutionJournal? = nil) async {
        guard !isApplying, !isScanning else {
            if isScanning { showToast("Wait for library scan to finish before applying.") }
            return
        }
        // Invalidate any in-flight scan generation
        scanGeneration += 1
        var opts = executionOptions
        opts.dryRun = dryRun
        opts.canary = canary
        opts.downscalePreset = downscalePreset

        let plan = FilterSortEngine.buildExecutionPlan(
            items: allItems,
            decisions: decisions,
            burstKeeperIds: burstKeeperIds,
            options: opts
        )
        let control = ExecutionControl()
        self.executionControl = control
        self.pauseRequested = false
        isApplying = true
        applyFraction = 0.05
        applyDetail = dryRun ? "Simulating plan…" : "Executing \(plan.actions.count) action(s)…"

        let runResult = await PhotoKitExecutor.execute(
            plan: plan,
            options: opts,
            demoMode: demoMode,
            receiptStore: receiptStore,
            sessionStore: demoMode ? nil : sessionStore,
            resumeJournal: resumeJournal,
            control: control
        ) { frac, detail in
            Task { @MainActor in
                self.applyFraction = frac
                self.applyDetail = detail
            }
        }
        let receipt = runResult.receipt
        self.executionControl = nil
        self.pauseRequested = false
        // Preserve pending interrupted journal across Dry Runs and preflight failures!
        if !dryRun && runResult.didStartLiveExecution {
            self.pendingJournal = runResult.remainingJournal
        }

        self.lastReceipt = receipt
        self.receipts = receiptStore.loadReceipts()
        if !self.receipts.contains(where: { $0.id == receipt.id }) {
            self.receipts.insert(receipt, at: 0)
        }
        if let err = runResult.receiptSaveError {
            showToast("Warning: failed to save receipt (\(err)).")
        }

        // If live apply succeeded, clear completed decisions & prune deleted/replaced items from snapshot
        if !dryRun {
            // Clear applied non-destructive actions (.stageAlbum / .archiveOnly) so they don't stay stuck in queue
            for out in receipt.outcomes where out.status == .applied {
                if out.action == .stageAlbum || out.action == .archiveOnly {
                    decisions.removeValue(forKey: out.id)
                }
            }
        }
        if !dryRun, var snap = snapshot {
            let appliedIds = Set(receipt.outcomes.filter {
                $0.status == .applied && $0.action.isDestructiveOrReplacing
            }.map(\.id))
            var removedBurstFramesByItem: [String: Set<String>] = [:]
            var deletedWholeBursts: Set<String> = []
            for act in plan.actions where act.item.category == .bursts && appliedIds.contains(act.id) {
                if act.decision == .keepBestDeleteRest || canary {
                    removedBurstFramesByItem[act.id, default: []].formUnion(act.targetBurstFrameIds)
                } else if act.decision == .delete || act.decision == .archiveAndDelete {
                    deletedWholeBursts.insert(act.id)
                }
            }

            if !appliedIds.isEmpty {
                var removedAssetIds: Set<String> = []
                for act in plan.actions where appliedIds.contains(act.id) {
                    if act.item.category == .bursts {
                        if act.decision == .keepBestDeleteRest || canary {
                            removedAssetIds.formUnion(act.targetBurstFrameIds)
                        } else if act.decision == .delete || act.decision == .archiveAndDelete {
                            removedAssetIds.insert(act.item.primaryAssetId)
                            removedAssetIds.formUnion(act.item.burstFrames.map(\.id))
                        }
                    } else {
                        removedAssetIds.insert(act.item.primaryAssetId)
                        if (act.decision == .delete || act.decision == .archiveAndDelete),
                           let compId = act.item.companionAssetId {
                            removedAssetIds.insert(compId)
                        }
                    }
                }

                var remaining: [MediaItem] = []
                for var item in snap.items {
                    if item.category == .bursts {
                        if deletedWholeBursts.contains(item.id) {
                            decisions.removeValue(forKey: item.id)
                            burstKeeperIds.removeValue(forKey: item.id)
                        } else if let removedFrames = removedBurstFramesByItem[item.id] {
                            item.burstFrames.removeAll { removedFrames.contains($0.id) }
                            if !canary {
                                decisions.removeValue(forKey: item.id)
                                burstKeeperIds.removeValue(forKey: item.id)
                            }
                            if item.burstFrames.count >= 2 {
                                remaining.append(item)
                            }
                        } else {
                            remaining.append(item)
                        }
                    } else if appliedIds.contains(item.id) {
                        decisions.removeValue(forKey: item.id)
                    } else {
                        if let sibs = item.siblingVersions {
                            let keptSibs = sibs.filter { !removedAssetIds.contains($0.id) }
                            item.siblingVersions = keptSibs.isEmpty ? nil : keptSibs
                        }
                        remaining.append(item)
                    }
                }

                // Prune stale sibling/provenance caches and active comparison references
                for id in appliedIds {
                    liveProvenance.removeValue(forKey: id)
                    liveSiblings.removeValue(forKey: id)
                }
                for (ownerId, sibs) in liveSiblings {
                    let keptSibs = sibs.filter { !removedAssetIds.contains($0.id) }
                    if keptSibs.count != sibs.count {
                        liveSiblings[ownerId] = keptSibs
                    }
                }
                if let activeSib = compareSibling,
                   removedAssetIds.contains(activeSib.id) || (compareSiblingOwnerId.map { appliedIds.contains($0) } ?? false) {
                    clearSiblingCompare()
                }

                snap.items = remaining
                snap.stats = AuditSnapshot.computeStats(
                    items: remaining,
                    totalImages: snap.stats.totalLibraryImages,
                    totalVideos: snap.stats.totalLibraryVideos,
                    nasAvailable: snap.stats.nasAvailable
                )
                self.snapshot = snap
                if !demoMode {
                    try? receiptStore.saveAuditCache(snap)
                }
                let remainingIds = Set(remaining.map(\.id))
                selectedItemIds.formIntersection(remainingIds)
                if let sel = selectedItemId, !remainingIds.contains(sel) {
                    let first = filteredItems.first
                    focusSingleItem(first?.id, burstFrameId: first?.burstFrames.first?.id)
                }
            }
        }

        isApplying = false
        applyFraction = 1.0
        showToast(dryRun
            ? "Dry run complete: \(receipt.appliedCount) simulated, \(ByteFmt.string(receipt.totalBytesReclaimed)) reclaimable."
            : "Applied \(receipt.appliedCount) item(s) — reclaimed \(ByteFmt.string(receipt.totalBytesReclaimed)).")
    }

    // MARK: - Stream Deck + Helpers

    public func cycleCategory(delta: Int) {
        let all = CleanupCategory.allCases
        let cur = all.firstIndex(of: criteria.category) ?? 0
        let next = (cur + delta % all.count + all.count) % all.count
        selectCategory(all[next])
    }

    public func cycleSort(delta: Int) {
        let all = SortOption.allCases
        let cur = all.firstIndex(of: criteria.sortOption) ?? 0
        let next = (cur + delta % all.count + all.count) % all.count
        criteria.sortOption = all[next]
    }

    public func cycleThresholdOrStatus(delta: Int) {
        switch criteria.category {
        case .hugeVideos:
            let steps = [0, 50, 100, 250, 500, 1000]
            let cur = steps.firstIndex(of: criteria.minVideoMB) ?? 2
            let next = max(0, min(steps.count - 1, cur + delta))
            criteria.minVideoMB = steps[next]
        case .largePhotos:
            let steps = [0, 10, 15, 25, 50]
            let cur = steps.firstIndex(of: criteria.minLargePhotoMB) ?? 1
            let next = max(0, min(steps.count - 1, cur + delta))
            criteria.minLargePhotoMB = steps[next]
        case .bursts:
            selectRelative(offset: delta)
        case .rawPlusJpeg, .standaloneRaw:
            let all = CullFilter.allCases
            let cur = all.firstIndex(of: criteria.cullFilter) ?? 0
            let next = (cur + delta % all.count + all.count) % all.count
            criteria.cullFilter = all[next]
        }
    }

    public func currentThresholdLabel() -> String {
        switch criteria.category {
        case .hugeVideos:
            return criteria.minVideoMB == 0 ? "All Sizes" : (criteria.minVideoMB >= 1000 ? "1 GB+" : "\(criteria.minVideoMB) MB+")
        case .largePhotos:
            return criteria.minLargePhotoMB == 0 ? "All Sizes" : "\(criteria.minLargePhotoMB) MB+"
        case .bursts:
            let list = filteredItems
            guard !list.isEmpty else { return "0/0" }
            let idx = (list.firstIndex(where: { $0.id == selectedItem?.id }) ?? 0) + 1
            return "Group \(idx)/\(list.count)"
        case .rawPlusJpeg, .standaloneRaw:
            return criteria.cullFilter.label
        }
    }

    public func buildStreamDeckState() -> StreamDeckState {
        let list = filteredItems
        let item = selectedItem
        let itemIdx = item.flatMap { sel in list.firstIndex(where: { $0.id == sel.id }) } ?? -1
        let dec = item.map { effectiveDecision(for: $0) } ?? .undecided
        let q = queueSummary
        let cat = criteria.category
        let catIdx = CleanupCategory.allCases.firstIndex(of: cat) ?? 0

        let isBurst = item?.category == .bursts
        let frames = item?.burstFrames ?? []
        let activeFid = selectedBurstFrameId ?? frames.first?.id
        let bIdx = activeFid.flatMap { fid in frames.firstIndex(where: { $0.id == fid }) } ?? 0
        let keepers = item.map { effectiveKeeperIds(for: $0) } ?? []
        let isKeeper = activeFid.map { keepers.contains($0) } ?? false

        let primaryLabel: String = {
            switch cat {
            case .rawPlusJpeg: return "Strip RAW"
            case .hugeVideos: return "HEVC"
            case .largePhotos: return "Downscale"
            case .bursts: return "Keep Best"
            case .standaloneRaw: return "Convert"
            }
        }()
        let primaryAccent: String = {
            switch cat {
            case .rawPlusJpeg: return "stripRaw"
            case .hugeVideos: return "downscale"
            case .largePhotos: return "downscale"
            case .bursts: return "stage"
            case .standaloneRaw: return "rawOnly"
            }
        }()
        let burstDeleteLbl = isBurst ? "DEL BURST · \(frames.count)" : "DELETE"

        let decLabel: String = {
            if isBurst && dec == .keepBestDeleteRest {
                return "Keep \(keepers.count)"
            }
            if dec == .downscale && cat == .standaloneRaw {
                return "Convert"
            }
            return dec.shortLabel
        }()

        let saveLabel = item.map { ByteFmt.compact($0.defaultReclaimableBytes(preset: downscalePreset)) } ?? "—"

        return StreamDeckState(
            category: cat.rawValue,
            categoryIndex: catIdx,
            categoryLabel: cat.title,
            categoryCount: count(for: cat),
            categoryBytesLabel: ByteFmt.compact(bytes(for: cat)),
            viewMode: viewMode.rawValue,
            itemIndex: itemIdx >= 0 ? itemIdx + 1 : 0,
            itemCount: list.count,
            itemId: item?.id,
            filename: item?.filename,
            sizeLabel: item.map { ByteFmt.compact($0.totalBytes) } ?? "—",
            savingsLabel: saveLabel,
            decision: dec.rawValue,
            decisionLabel: decLabel,
            canPrimaryClean: cat != .hugeVideos,
            canTranscodeVideo: item?.category == .hugeVideos && !(item?.isProtectedVideoSubtypeForTranscode ?? true),
            primaryCleanLabel: primaryLabel,
            primaryCleanAccent: primaryAccent,
            burstDeleteLabel: burstDeleteLbl,
            isBurst: isBurst,
            burstFrameId: activeFid,
            burstFrameIndex: frames.isEmpty ? 0 : bIdx + 1,
            burstFrameCount: frames.count,
            burstKeeperCount: keepers.count,
            burstDeleteCount: max(0, frames.count - keepers.count),
            isCurrentFrameKeeper: isKeeper,
            isVideo: item?.category == .hugeVideos,
            isPlaying: isPlayingVideo,
            zoom100: zoom100,
            nasVerified: item?.nasBackupVerified ?? false,
            sortOption: criteria.sortOption.rawValue,
            sortLabel: criteria.sortOption.label,
            thresholdLabel: currentThresholdLabel(),
            statusFilterLabel: criteria.cullFilter.label,
            queuedCount: q.totalQueuedActions,
            queuedBytesLabel: ByteFmt.compact(q.estimatedBytesReclaimed),
            canUndo: canUndo,
            undoCount: undoCount,
            archiveDirConfigured: executionOptions.archiveDirectory != nil,
            isApplying: isApplying,
            isScanning: isScanning,
            modalOpen: isModalOpen
        )
    }

    public func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    public func showToast(_ text: String) {
        toastMessage = text
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self.toastMessage == text {
                self.toastMessage = nil
            }
        }
    }
}
