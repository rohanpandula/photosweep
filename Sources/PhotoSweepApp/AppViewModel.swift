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
    let frameId: String?
    let previousDecision: CullDecision?
    let previousFrameMap: [String: CullDecision]?
    let bulkRestore: [(String, CullDecision?)]?
}

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var demoMode: Bool
    @Published public var authStatus: PHAuthorizationStatus = .notDetermined
    @Published public var snapshot: AuditSnapshot?
    @Published public var criteria = FilterCriteria()
    @Published public var thresholds = ThresholdConfig()
    @Published public var downscalePreset = DownscalePreset()

    @Published public var decisions: [String: CullDecision] = [:]
    @Published public var burstFrameDecisions: [String: [String: CullDecision]] = [:]
    @Published public var selectedItemId: String?
    @Published public var selectedBurstFrameId: String?
    @Published public var viewMode: ViewMode = .grid
    @Published public var autoAdvance: Bool = true
    @Published public var showInspector: Bool = true
    @Published public var zoom100: Bool = false

    @Published public var isScanning: Bool = false
    @Published public var scanPhase: String = ""
    @Published public var scanFraction: Double = 0
    @Published public var scanDetail: String = ""
    @Published public var scanError: String?

    @Published public var isApplying: Bool = false
    @Published public var applyFraction: Double = 0
    @Published public var applyDetail: String = ""
    @Published public var lastReceipt: ActionReceipt?
    @Published public var receipts: [ActionReceipt] = []

    @Published public var showApplySheet: Bool = false
    @Published public var showReceiptsSheet: Bool = false
    @Published public var showShortcutsHelp: Bool = false
    @Published public var focusSearchTick: Int = 0
    @Published public var videoPlayToggleTick: Int = 0
    @Published public var executionOptions = ActionExecutionOptions()
    @Published public var toastMessage: String?

    public let receiptStore: ReceiptStore
    private var undoStack: [UndoEntry] = []

    public init(demoMode: Bool = false, storeDirectory: URL? = nil) {
        self.demoMode = demoMode
        self.receiptStore = ReceiptStore(baseDirectory: storeDirectory)
        self.receipts = receiptStore.loadReceipts()

        if demoMode {
            self.authStatus = .authorized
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
        }
    }

    public var isAuthorized: Bool {
        demoMode || authStatus == .authorized || authStatus == .limited
    }

    public var allItems: [MediaItem] {
        snapshot?.items ?? []
    }

    public var filteredItems: [MediaItem] {
        FilterSortEngine.filterAndSort(
            items: allItems,
            decisions: decisions,
            frameDecisions: burstFrameDecisions,
            criteria: criteria,
            preset: downscalePreset
        )
    }

    public var selectedItem: MediaItem? {
        guard let id = selectedItemId else { return filteredItems.first }
        return allItems.first(where: { $0.id == id }) ?? filteredItems.first
    }

    public var breakdowns: (byExtension: [BreakdownBucket], byYear: [BreakdownBucket]) {
        let base = FilterSortEngine.categoryItems(items: allItems, criteria: criteria)
        return FilterSortEngine.computeBreakdowns(items: base)
    }

    public var queueSummary: QueueSummary {
        FilterSortEngine.summarizeQueue(
            items: allItems,
            decisions: decisions,
            frameDecisions: burstFrameDecisions,
            preset: downscalePreset
        )
    }

    public var canUndo: Bool { !undoStack.isEmpty }

    public var nasAvailable: Bool {
        if demoMode { return true }
        return NASBackupIndex(rootPath: thresholds.nasPhotosPath).isAvailable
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
        criteria.category = category
        criteria.extensionFilter = nil
        criteria.yearFilter = nil
        if category == .bursts {
            criteria.sortOption = .mostFrames
        } else if criteria.sortOption == .mostFrames {
            criteria.sortOption = .largestFirst
        }
        let first = filteredItems.first
        selectedItemId = first?.id
        selectedBurstFrameId = first?.burstFrames.first?.id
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
        guard !isScanning else { return }
        isScanning = true
        scanError = nil
        scanPhase = "Starting scan"
        scanFraction = 0.02
        scanDetail = "Preparing PhotoKit…"

        if demoMode {
            try? await Task.sleep(nanoseconds: 250_000_000)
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
                    self.scanPhase = prog.phase
                    self.scanFraction = prog.fraction
                    self.scanDetail = prog.detail
                }
            }
            self.snapshot = snap
            try? receiptStore.saveAuditCache(snap)
            self.selectedItemId = filteredItems.first?.id
            self.selectedBurstFrameId = filteredItems.first?.burstFrames.first?.id
            showToast("Scan complete — \(snap.items.count) items found.")
        } catch {
            self.scanError = error.localizedDescription
        }
        isScanning = false
    }

    // MARK: - Culling & Undo

    public func effectiveDecision(for item: MediaItem) -> CullDecision {
        FilterSortEngine.effectiveDecision(for: item, decisions: decisions, frameDecisions: burstFrameDecisions)
    }

    public func setDecision(_ decision: CullDecision, for itemId: String, advanceIfAppropriate: Bool = true) {
        guard let item = allItems.first(where: { $0.id == itemId }) else { return }

        if item.category == .bursts {
            if decision == .stageAlbum || decision == .undecided || decision == .keep {
                let prev = decisions[itemId]
                let prevFrames = burstFrameDecisions[itemId]
                undoStack.append(UndoEntry(itemId: itemId, frameId: nil, previousDecision: prev, previousFrameMap: prevFrames, bulkRestore: nil))
                if decision == .undecided {
                    decisions.removeValue(forKey: itemId)
                    burstFrameDecisions.removeValue(forKey: itemId)
                } else {
                    decisions[itemId] = decision
                }
            } else if decision == .delete {
                // Keep suggested frames, delete rest
                keepPickedAndQueueRestForBurst(itemId: itemId)
            }
            if advanceIfAppropriate && autoAdvance { advanceToNextUndecided(after: itemId) }
            return
        }

        let prev = decisions[itemId]
        undoStack.append(UndoEntry(itemId: itemId, frameId: nil, previousDecision: prev, previousFrameMap: nil, bulkRestore: nil))
        if decision == .undecided {
            decisions.removeValue(forKey: itemId)
        } else {
            decisions[itemId] = decision
        }
        if advanceIfAppropriate && autoAdvance && decision != .undecided {
            advanceToNextUndecided(after: itemId)
        }
    }

    public func setBurstFrameDecision(_ decision: CullDecision, burstId: String, frameId: String) {
        var map = burstFrameDecisions[burstId] ?? [:]
        let prev = map[frameId]
        undoStack.append(UndoEntry(itemId: burstId, frameId: frameId, previousDecision: prev, previousFrameMap: nil, bulkRestore: nil))
        if decision == .undecided {
            map.removeValue(forKey: frameId)
        } else {
            map[frameId] = decision
        }
        burstFrameDecisions[burstId] = map
    }

    public func keepPickedAndQueueRestForBurst(itemId: String) {
        guard let item = allItems.first(where: { $0.id == itemId }), item.category == .bursts else { return }
        let prevDecision = decisions[itemId]
        let prevFrameMap = burstFrameDecisions[itemId]
        var map: [String: CullDecision] = [:]
        var hasKeeper = false
        for f in item.burstFrames {
            if f.isSuggestedKeep || f.isUserPick || f.isAutoPick || f.isFavorite {
                map[f.id] = .keep
                hasKeeper = true
            }
        }
        if !hasKeeper, let first = item.burstFrames.first {
            map[first.id] = .keep
        }
        for f in item.burstFrames where map[f.id] != .keep {
            map[f.id] = .delete
        }
        undoStack.append(UndoEntry(itemId: itemId, frameId: nil, previousDecision: prevDecision, previousFrameMap: prevFrameMap, bulkRestore: nil))
        burstFrameDecisions[itemId] = map
        decisions.removeValue(forKey: itemId)
        showToast("Queued \(map.values.filter { $0 == .delete }.count) frames to delete.")
    }

    public func queueSafeVisible(limit: Int? = nil) {
        let candidates = filteredItems.filter { $0.isSafeDefault }
        let slice = limit.map { Array(candidates.prefix($0)) } ?? candidates
        guard !slice.isEmpty else {
            showToast("No safe undecided items in current view.")
            return
        }
        var backup: [(String, CullDecision?)] = []
        for item in slice {
            if item.category == .bursts {
                keepPickedAndQueueRestForBurst(itemId: item.id)
                continue
            }
            backup.append((item.id, decisions[item.id]))
            decisions[item.id] = item.category.primaryCullAction
        }
        if !backup.isEmpty {
            undoStack.append(UndoEntry(itemId: "", frameId: nil, previousDecision: nil, previousFrameMap: nil, bulkRestore: backup))
        }
        showToast("Queued \(slice.count) safe items.")
    }

    public func clearQueue() {
        decisions.removeAll()
        burstFrameDecisions.removeAll()
        undoStack.removeAll()
        showToast("Cleared cull queue.")
    }

    public func undo() {
        guard let last = undoStack.popLast() else { return }
        if let bulk = last.bulkRestore {
            for (id, prev) in bulk {
                if let prev { decisions[id] = prev } else { decisions.removeValue(forKey: id) }
            }
            return
        }
        if let fid = last.frameId {
            var map = burstFrameDecisions[last.itemId] ?? [:]
            if let prev = last.previousDecision { map[fid] = prev } else { map.removeValue(forKey: fid) }
            burstFrameDecisions[last.itemId] = map
        } else {
            if let prev = last.previousDecision { decisions[last.itemId] = prev } else { decisions.removeValue(forKey: last.itemId) }
            if let prevMap = last.previousFrameMap {
                burstFrameDecisions[last.itemId] = prevMap
            } else if allItems.first(where: { $0.id == last.itemId })?.category == .bursts {
                burstFrameDecisions.removeValue(forKey: last.itemId)
            }
            selectedItemId = last.itemId
        }
    }

    public func selectRelative(offset: Int) {
        let list = filteredItems
        guard !list.isEmpty else { return }
        let currentIdx = list.firstIndex(where: { $0.id == selectedItemId }) ?? 0
        let nextIdx = max(0, min(list.count - 1, currentIdx + offset))
        selectedItemId = list[nextIdx].id
        selectedBurstFrameId = list[nextIdx].burstFrames.first?.id
    }

    public func jumpToNextUndecided() {
        let list = filteredItems
        guard !list.isEmpty else { return }
        let start = list.firstIndex(where: { $0.id == selectedItemId }).map { $0 + 1 } ?? 0
        if start < list.count {
            for item in list[start...] where effectiveDecision(for: item) == .undecided {
                selectedItemId = item.id
                selectedBurstFrameId = item.burstFrames.first?.id
                return
            }
        }
        // Wrap around from beginning
        if start > 0 {
            for item in list[..<min(start, list.count)] where effectiveDecision(for: item) == .undecided {
                selectedItemId = item.id
                selectedBurstFrameId = item.burstFrames.first?.id
                return
            }
        }
        showToast("All visible items decided.")
    }

    private func advanceToNextUndecided(after itemId: String) {
        let list = filteredItems
        guard let idx = list.firstIndex(where: { $0.id == itemId }) else { return }
        for next in list[(idx + 1)...] where effectiveDecision(for: next) == .undecided {
            selectedItemId = next.id
            selectedBurstFrameId = next.burstFrames.first?.id
            return
        }
        if idx + 1 < list.count {
            selectedItemId = list[idx + 1].id
            selectedBurstFrameId = list[idx + 1].burstFrames.first?.id
        }
    }

    // MARK: - Execution

    public func runExecution(dryRun: Bool, canary: Bool) async {
        guard !isApplying else { return }
        var opts = executionOptions
        opts.dryRun = dryRun
        opts.canary = canary
        opts.downscalePreset = downscalePreset

        let plan = FilterSortEngine.buildExecutionPlan(
            items: allItems,
            decisions: decisions,
            frameDecisions: burstFrameDecisions,
            options: opts
        )
        isApplying = true
        applyFraction = 0.05
        applyDetail = dryRun ? "Simulating plan…" : "Executing \(plan.actions.count) action(s)…"

        let receipt = await PhotoKitExecutor.execute(
            plan: plan,
            options: opts,
            demoMode: demoMode,
            receiptStore: receiptStore
        ) { frac, detail in
            Task { @MainActor in
                self.applyFraction = frac
                self.applyDetail = detail
            }
        }

        self.lastReceipt = receipt
        self.receipts = receiptStore.loadReceipts()
        if !self.receipts.contains(where: { $0.id == receipt.id }) {
            self.receipts.insert(receipt, at: 0)
        }

        // If live apply succeeded, prune deleted/replaced items (including 1-frame canary burst deletes) from snapshot
        if !dryRun, var snap = snapshot {
            let appliedIds = Set(receipt.outcomes.filter {
                $0.status == .applied && $0.action.isDestructiveOrReplacing
            }.map(\.id))
            var deletedBurstFramesByItem: [String: Set<String>] = [:]
            for act in plan.actions where act.item.category == .bursts && act.decision == .delete && appliedIds.contains(act.id) {
                deletedBurstFramesByItem[act.id, default: []].formUnion(act.targetBurstFrameIds)
            }

            if !appliedIds.isEmpty {
                var remaining: [MediaItem] = []
                for var item in snap.items {
                    if item.category == .bursts {
                        if let removedFrames = deletedBurstFramesByItem[item.id] {
                            item.burstFrames.removeAll { removedFrames.contains($0.id) }
                            var fMap = burstFrameDecisions[item.id] ?? [:]
                            for rf in removedFrames { fMap.removeValue(forKey: rf) }
                            if fMap.isEmpty {
                                burstFrameDecisions.removeValue(forKey: item.id)
                            } else {
                                burstFrameDecisions[item.id] = fMap
                            }
                            if !canary {
                                decisions.removeValue(forKey: item.id)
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
                        remaining.append(item)
                    }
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
            }
        }

        isApplying = false
        applyFraction = 1.0
        showToast(dryRun
            ? "Dry run complete: \(receipt.appliedCount) simulated, \(ByteFmt.string(receipt.totalBytesReclaimed)) reclaimable."
            : "Applied \(receipt.appliedCount) item(s) — reclaimed \(ByteFmt.string(receipt.totalBytesReclaimed)).")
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
