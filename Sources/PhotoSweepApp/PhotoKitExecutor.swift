import AppKit
import CryptoKit
import Foundation
import PhotoSweepCore
@preconcurrency import Photos
import UniformTypeIdentifiers

/// Thread-safe control handle allowing the UI to pause cleanly after the current batch.
public final class ExecutionControl: @unchecked Sendable {
    private let lock = NSLock()
    private var _pauseAfterBatch = false
    private var _cancelled = false

    public init() {}

    public func requestPauseAfterBatch() {
        lock.lock()
        _pauseAfterBatch = true
        lock.unlock()
    }

    public func requestCancel() {
        lock.lock()
        _cancelled = true
        _pauseAfterBatch = true
        lock.unlock()
    }

    public var shouldStopAfterBatch: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _pauseAfterBatch || _cancelled
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }
}

public struct ExecutionRunResult: Sendable {
    public let receipt: ActionReceipt
    public let pausedOrIncomplete: Bool
    public let remainingJournal: ExecutionJournal?
    public let receiptSaveError: String?
    public let didStartLiveExecution: Bool

    public init(
        receipt: ActionReceipt,
        pausedOrIncomplete: Bool,
        remainingJournal: ExecutionJournal?,
        receiptSaveError: String?,
        didStartLiveExecution: Bool = false
    ) {
        self.receipt = receipt
        self.pausedOrIncomplete = pausedOrIncomplete
        self.remainingJournal = remainingJournal
        self.receiptSaveError = receiptSaveError
        self.didStartLiveExecution = didStartLiveExecution
    }
}

public enum PhotoKitExecutor {
    public static func execute(
        plan: ExecutionPlan,
        options: ActionExecutionOptions,
        demoMode: Bool,
        receiptStore: ReceiptStore,
        sessionStore: SessionStore? = nil,
        resumeJournal: ExecutionJournal? = nil,
        control: ExecutionControl? = nil,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async -> ExecutionRunResult {
        if options.dryRun || demoMode {
            var outcomes = plan.skippedOutcomes
            let total = max(1, plan.actions.count)
            for (idx, act) in plan.actions.enumerated() {
                if control?.shouldStopAfterBatch == true { break }
                progress(Double(idx + 1) / Double(total), "\(options.dryRun ? "Simulating" : "Applying") \(act.item.filename)…")
                if demoMode && !options.dryRun {
                    try? await Task.sleep(nanoseconds: 140_000_000)
                }
                let status: OutcomeStatus = options.dryRun ? .simulated : .applied
                let detail = simulatedDetail(for: act, options: options)
                outcomes.append(ActionItemOutcome(
                    id: act.id,
                    filename: act.item.filename,
                    action: act.decision,
                    status: status,
                    detail: detail,
                    bytesReclaimed: act.estimatedBytesReclaimed
                ))
            }
            let receipt = ActionReceipt(dryRun: options.dryRun, canary: options.canary, outcomes: outcomes)
            var saveErr: String? = nil
            do {
                try receiptStore.saveReceipt(receipt)
            } catch {
                saveErr = error.localizedDescription
            }
            return ExecutionRunResult(receipt: receipt, pausedOrIncomplete: false, remainingJournal: nil, receiptSaveError: saveErr)
        }

        // Validate output directories upfront if needed
        if let backupDir = options.backupDirectory {
            do {
                try PathValidator.validateOutputDirectory(backupDir)
            } catch {
                return failImmediately(
                    skipped: plan.skippedOutcomes,
                    id: "backup-dir", filename: backupDir.path,
                    action: .stripRaw, detail: error.localizedDescription,
                    canary: options.canary, receiptStore: receiptStore
                )
            }
        }
        let needsArchive = plan.actions.contains {
            $0.decision == .archiveOnly ||
            $0.decision == .archiveAndDelete ||
            ($0.decision == .transcodeVideo && options.videoTranscodePreset.requireArchiveBeforeReplace)
        }
        if needsArchive {
            guard let archiveDir = options.archiveDirectory else {
                return failImmediately(
                    skipped: plan.skippedOutcomes,
                    id: "archive-dir", filename: "Archive",
                    action: .archiveOnly, detail: "No archive directory selected.",
                    canary: options.canary, receiptStore: receiptStore
                )
            }
            do {
                try PathValidator.validateOutputDirectory(archiveDir)
            } catch {
                return failImmediately(
                    skipped: plan.skippedOutcomes,
                    id: "archive-dir", filename: archiveDir.path,
                    action: .archiveOnly, detail: error.localizedDescription,
                    canary: options.canary, receiptStore: receiptStore
                )
            }
        }

        // Local free-disk-space preflight guard (for temp downloads, replacements, transcodes, and exports)
        let needsLocalTemp = plan.actions.contains {
            $0.decision == .downscale ||
            $0.decision == .transcodeVideo ||
            ($0.decision == .stripRaw && $0.item.rawPairKind == .stacked) ||
            $0.decision == .archiveAndDelete ||
            $0.decision == .archiveOnly
        }
        if needsLocalTemp {
            let minBytes = Int64(max(1, options.minLocalFreeDiskGB)) * 1_000_000_000
            if let free = PathValidator.availableDiskBytes(at: FileManager.default.temporaryDirectory), free < minBytes {
                return failImmediately(
                    skipped: plan.skippedOutcomes,
                    id: "disk-preflight", filename: "Local Storage",
                    action: .downscale,
                    detail: "Low local disk space: \(ByteFmt.string(free)) available, need at least \(options.minLocalFreeDiskGB) GB for safe downloads/replacements.",
                    canary: options.canary, receiptStore: receiptStore
                )
            }
        }

        let batchSize = max(5, min(100, options.maxBatchSize))

        return await Task.detached(priority: .userInitiated) {
            var outcomes = plan.skippedOutcomes
            let total = max(1, plan.actions.count)
            var done = 0
            var pausedOrCancelled = false

            // Build or resume durable per-asset ExecutionJournal.
            // When resuming, restrict strictly to incomplete entries recorded in the interrupted journal.
            var journal = resumeJournal ?? ExecutionJournal(dryRun: false, canary: options.canary)
            let activePlanActions: [PlannedAction]
            if let existing = resumeJournal {
                activePlanActions = plan.actions.filter { act in
                    guard let entry = existing.entries[act.id] else { return false }
                    return entry.status == .pending || entry.status == .exported || entry.status == .replacementCreated || entry.status == .failed
                }
            } else {
                activePlanActions = plan.actions
                for act in activePlanActions where journal.entries[act.id] == nil {
                    journal.entries[act.id] = JournalEntry(
                        actionId: act.id,
                        filename: act.item.filename,
                        decision: act.decision,
                        status: .pending,
                        originalAssetIds: originalAssetIds(for: act),
                        bytesReclaimed: act.estimatedBytesReclaimed
                    )
                }
                for sk in plan.skippedOutcomes {
                    journal.entries[sk.id] = JournalEntry(
                        actionId: sk.id,
                        filename: sk.filename,
                        decision: sk.action,
                        status: .skipped,
                        detail: sk.detail
                    )
                }
            }
            do {
                try persistJournal(journal, sessionStore: sessionStore)
            } catch {
                return failImmediately(
                    skipped: outcomes,
                    id: "journal-write",
                    filename: "Execution Journal",
                    action: .stageAlbum,
                    detail: "Aborted before modifying Photos: could not write journal (\(error.localizedDescription)).",
                    canary: options.canary,
                    receiptStore: receiptStore
                )
            }

            // Build album index once for the whole execution batch (O(1) per asset lookup)
            let albumCache = buildAssetAlbumIndex()

            // Helper: skip already-committed entries when resuming an interrupted journal
            func alreadyCompleted(_ act: PlannedAction) -> Bool {
                guard let e = journal.entries[act.id] else { return false }
                return e.status == .applied || e.status == .deleteCommitted
            }

            // Partition actions by flow
            let stageActions = activePlanActions.filter { $0.decision == .stageAlbum && !alreadyCompleted($0) }
            let deleteActions = activePlanActions.filter { ($0.decision == .delete || $0.decision == .keepBestDeleteRest) && !alreadyCompleted($0) }
            let stripActions = activePlanActions.filter { $0.decision == .stripRaw && !alreadyCompleted($0) }
            let downscaleActions = activePlanActions.filter { $0.decision == .downscale && !alreadyCompleted($0) }
            let transcodeActions = activePlanActions.filter { $0.decision == .transcodeVideo && !alreadyCompleted($0) }
            let archiveActions = activePlanActions.filter { ($0.decision == .archiveOnly || $0.decision == .archiveAndDelete) && !alreadyCompleted($0) }

            // 1. Stage to Album
            if !stageActions.isEmpty && !pausedOrCancelled {
                let ids = stageActions.flatMap { act -> [String] in
                    if act.item.category == .bursts { return act.targetBurstFrameIds }
                    var list = [act.item.primaryAssetId]
                    if let comp = act.item.companionAssetId { list.append(comp) }
                    return list
                }
                progress(Double(done) / Double(total), "Staging \(ids.count) assets into '\(options.stageAlbumName)'…")
                do {
                    try stageAssets(ids: ids, albumTitle: options.stageAlbumName)
                    for act in stageActions {
                        let detail = "Added to album '\(options.stageAlbumName)'."
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stageAlbum, status: .applied, detail: detail))
                        journal.entries[act.id]?.status = .applied
                        journal.entries[act.id]?.detail = detail
                        journal.entries[act.id]?.updatedAt = Date()
                        done += 1
                    }
                } catch {
                    for act in stageActions {
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stageAlbum, status: .failed, detail: error.localizedDescription))
                        journal.entries[act.id]?.status = .failed
                        journal.entries[act.id]?.detail = error.localizedDescription
                        journal.entries[act.id]?.updatedAt = Date()
                        done += 1
                    }
                }
                try? persistJournal(journal, sessionStore: sessionStore)
                if control?.shouldStopAfterBatch == true { pausedOrCancelled = true }
            }

            // 2. Direct Deletes & Burst Frame Deletes (tracks committedDeleteAssetIds across partial retries)
            for chunkStart in stride(from: 0, to: deleteActions.count, by: batchSize) {
                if pausedOrCancelled || control?.shouldStopAfterBatch == true {
                    pausedOrCancelled = true
                    break
                }
                let chunk = Array(deleteActions[chunkStart..<min(deleteActions.count, chunkStart + batchSize)])
                var actionAssetIds: [String: [String]] = [:]
                var allPendingIds: [String] = []
                for act in chunk {
                    let ids = originalAssetIds(for: act)
                    let alreadyCommitted = Set(journal.entries[act.id]?.committedDeleteAssetIds ?? [])
                    actionAssetIds[act.id] = ids
                    allPendingIds.append(contentsOf: ids.filter { !alreadyCommitted.contains($0) })
                }
                progress(Double(done) / Double(total), "Moving \(allPendingIds.count) assets to Recently Deleted…")
                let delRes = allPendingIds.isEmpty ? DeleteBatchResult() : deleteAssetsBatched(ids: allPendingIds, chunkSize: batchSize)
                for act in chunk {
                    let ids = actionAssetIds[act.id] ?? []
                    var committed = Set(journal.entries[act.id]?.committedDeleteAssetIds ?? [])
                    committed.formUnion(ids.filter { delRes.committedIds.contains($0) })
                    journal.entries[act.id]?.committedDeleteAssetIds = Array(committed).sorted()

                    if !ids.isEmpty && ids.allSatisfy({ committed.contains($0) }) {
                        let detail = act.decision == .keepBestDeleteRest
                            ? "Kept best frame(s); moved \(act.targetBurstFrameIds.count) frame(s) to Recently Deleted."
                            : "Moved to Apple Photos Recently Deleted."
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: act.decision, status: .applied, detail: detail, bytesReclaimed: act.estimatedBytesReclaimed))
                        journal.entries[act.id]?.status = .applied
                        journal.entries[act.id]?.detail = detail
                    } else {
                        let msg = delRes.userCancelled
                            ? "Stopped: delete confirmation cancelled by user (\(committed.count)/\(ids.count) committed)."
                            : (delRes.error?.localizedDescription ?? "Delete incomplete — original(s) remain in Photos.")
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: act.decision, status: .failed, detail: msg))
                        journal.entries[act.id]?.status = .failed
                        journal.entries[act.id]?.detail = msg
                    }
                    journal.entries[act.id]?.updatedAt = Date()
                    done += 1
                }
                do {
                    try persistJournal(journal, sessionStore: sessionStore)
                } catch {
                    pausedOrCancelled = true
                    break
                }
                if delRes.userCancelled || control?.shouldStopAfterBatch == true {
                    pausedOrCancelled = true
                    break
                }
            }

            // 3. Strip RAW (separate pairs)
            let separateStrips = stripActions.filter { $0.item.rawPairKind == .separate }
            for chunkStart in stride(from: 0, to: separateStrips.count, by: batchSize) {
                if pausedOrCancelled || control?.shouldStopAfterBatch == true {
                    pausedOrCancelled = true
                    break
                }
                let chunk = Array(separateStrips[chunkStart..<min(separateStrips.count, chunkStart + batchSize)])
                var verifiedRawIds: [String] = []
                var pendingActions: [PlannedAction] = []

                for act in chunk {
                    progress(Double(done) / Double(total), "Verifying companion JPEG & syncing \(act.item.filename)…")
                    guard let jpegId = act.item.companionAssetId else {
                        let detail = "No surviving JPEG companion recorded; RAW kept untouched."
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .failed, detail: detail))
                        journal.entries[act.id]?.status = .failed
                        journal.entries[act.id]?.detail = detail
                        done += 1
                        continue
                    }
                    guard let liveRaw = PHAsset.fetchAssets(withLocalIdentifiers: [act.item.primaryAssetId], options: nil).firstObject,
                          let liveJpeg = PHAsset.fetchAssets(withLocalIdentifiers: [jpegId], options: nil).firstObject
                    else {
                        let detail = "RAW or surviving JPEG no longer exists; RAW kept untouched."
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .failed, detail: detail))
                        journal.entries[act.id]?.status = .failed
                        journal.entries[act.id]?.detail = detail
                        done += 1
                        continue
                    }
                    if !options.allowEdited && (PhotoKitHelpers.hasUserAdjustments(liveRaw) || PhotoKitHelpers.hasUserAdjustments(liveJpeg)) {
                        let detail = "Skipped: RAW or JPEG has live user edits."
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .skipped, detail: detail))
                        journal.entries[act.id]?.status = .skipped
                        journal.entries[act.id]?.detail = detail
                        done += 1
                        continue
                    }
                    if options.syncMetadataOnSeparatePair {
                        do {
                            try syncMetadata(fromAssetId: liveRaw.localIdentifier, toAssetId: liveJpeg.localIdentifier, albumCache: albumCache)
                        } catch {
                            let detail = "Metadata sync failed (RAW untouched): \(error.localizedDescription)"
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .failed, detail: detail))
                            journal.entries[act.id]?.status = .failed
                            journal.entries[act.id]?.detail = detail
                            done += 1
                            continue
                        }
                    }
                    verifiedRawIds.append(act.item.primaryAssetId)
                    pendingActions.append(act)
                    done += 1
                }

                if !verifiedRawIds.isEmpty {
                    let delRes = deleteAssetsBatched(ids: verifiedRawIds, chunkSize: batchSize)
                    for act in pendingActions {
                        if delRes.committedIds.contains(act.item.primaryAssetId) {
                            let detail = "JPEG verified intact\(options.syncMetadataOnSeparatePair ? " (metadata synced)" : ""). RAW moved to Recently Deleted."
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .applied, detail: detail, bytesReclaimed: act.estimatedBytesReclaimed))
                            journal.entries[act.id]?.status = .applied
                            journal.entries[act.id]?.detail = detail
                        } else {
                            let msg = delRes.userCancelled ? "Stopped: delete cancelled by user." : (delRes.error?.localizedDescription ?? "Delete incomplete.")
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .failed, detail: msg))
                            journal.entries[act.id]?.status = .failed
                            journal.entries[act.id]?.detail = msg
                        }
                        journal.entries[act.id]?.updatedAt = Date()
                    }
                    if delRes.userCancelled { pausedOrCancelled = true }
                }
                do {
                    try persistJournal(journal, sessionStore: sessionStore)
                } catch {
                    pausedOrCancelled = true
                    break
                }
            }

            // 3b. Strip RAW (stacked pairs — journal replacementCreated so resume never duplicates!)
            let stackedStrips = stripActions.filter { $0.item.rawPairKind == .stacked }
            for chunkStart in stride(from: 0, to: stackedStrips.count, by: batchSize) {
                if pausedOrCancelled || control?.shouldStopAfterBatch == true {
                    pausedOrCancelled = true
                    break
                }
                let chunk = Array(stackedStrips[chunkStart..<min(stackedStrips.count, chunkStart + batchSize)])
                var verifiedOriginals: [String] = []
                var pendingPairs: [(PlannedAction, String)] = []

                for act in chunk {
                    progress(Double(done) / Double(total), "Extracting JPEG from \(act.item.filename)…")
                    if let existingRepl = journal.entries[act.id]?.replacementAssetId,
                       PHAsset.fetchAssets(withLocalIdentifiers: [existingRepl], options: nil).firstObject != nil {
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingPairs.append((act, existingRepl))
                        done += 1
                        continue
                    }
                    do {
                        let newId = try replaceStackedRawWithJpeg(item: act.item, backupDir: options.backupDirectory, allowEdited: options.allowEdited, albumCache: albumCache)
                        journal.entries[act.id]?.status = .replacementCreated
                        journal.entries[act.id]?.replacementAssetId = newId
                        journal.entries[act.id]?.updatedAt = Date()
                        do {
                            try persistJournal(journal, sessionStore: sessionStore)
                        } catch {
                            pausedOrCancelled = true
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .failed, detail: "Stopped: journal write failed after replacement created (\(error.localizedDescription)). Original kept untouched.", replacementAssetId: newId))
                            done += 1
                            break
                        }
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingPairs.append((act, newId))
                    } catch {
                        let detail = "Kept original untouched: \(error.localizedDescription)"
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .failed, detail: detail))
                        journal.entries[act.id]?.status = .failed
                        journal.entries[act.id]?.detail = detail
                    }
                    done += 1
                }

                if !verifiedOriginals.isEmpty {
                    let delRes = deleteAssetsBatched(ids: verifiedOriginals, chunkSize: batchSize)
                    for (act, newId) in pendingPairs {
                        if delRes.committedIds.contains(act.item.primaryAssetId) {
                            let detail = "Created verified JPEG (\(newId.prefix(8))…) with albums & metadata; original moved to Recently Deleted."
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .applied, detail: detail, bytesReclaimed: act.estimatedBytesReclaimed, replacementAssetId: newId))
                            journal.entries[act.id]?.status = .applied
                            journal.entries[act.id]?.detail = detail
                        } else {
                            let msg = "Replacement (\(newId.prefix(8))…) already created; delete not committed (\(delRes.userCancelled ? "cancelled" : (delRes.error?.localizedDescription ?? "error"))). Resume to finish delete safely."
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .stripRaw, status: .failed, detail: msg, replacementAssetId: newId))
                            journal.entries[act.id]?.status = .replacementCreated
                            journal.entries[act.id]?.detail = msg
                        }
                        journal.entries[act.id]?.updatedAt = Date()
                    }
                    if delRes.userCancelled { pausedOrCancelled = true }
                }
                do {
                    try persistJournal(journal, sessionStore: sessionStore)
                } catch {
                    pausedOrCancelled = true
                    break
                }
            }

            // 4. Downscale Large Photos / Standalone RAWs
            for chunkStart in stride(from: 0, to: downscaleActions.count, by: batchSize) {
                if pausedOrCancelled || control?.shouldStopAfterBatch == true {
                    pausedOrCancelled = true
                    break
                }
                let chunk = Array(downscaleActions[chunkStart..<min(downscaleActions.count, chunkStart + batchSize)])
                var verifiedOriginals: [String] = []
                var pendingItems: [(PlannedAction, String, Int64, String)] = []

                for act in chunk {
                    progress(Double(done) / Double(total), "Downscaling \(act.item.filename)…")
                    if let existingRepl = journal.entries[act.id]?.replacementAssetId,
                       PHAsset.fetchAssets(withLocalIdentifiers: [existingRepl], options: nil).firstObject != nil {
                        let saved = journal.entries[act.id]?.bytesReclaimed ?? act.estimatedBytesReclaimed
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingItems.append((act, existingRepl, saved, "Resumed: replacement already verified; original moved to Recently Deleted."))
                        done += 1
                        continue
                    }
                    do {
                        let (res, newId) = try replaceWithDownscaled(item: act.item, options: options, albumCache: albumCache)
                        let detail = "Encoded \(res.outputWidth)×\(res.outputHeight) \(options.downscalePreset.format.label) (\(ByteFmt.string(res.outputBytes)), saved \(ByteFmt.string(res.savedBytes))). Original moved to Recently Deleted."
                        journal.entries[act.id]?.status = .replacementCreated
                        journal.entries[act.id]?.replacementAssetId = newId
                        journal.entries[act.id]?.bytesReclaimed = res.savedBytes
                        journal.entries[act.id]?.updatedAt = Date()
                        do {
                            try persistJournal(journal, sessionStore: sessionStore)
                        } catch {
                            pausedOrCancelled = true
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .downscale, status: .failed, detail: "Stopped: journal write failed after downscale created (\(error.localizedDescription)). Original kept untouched.", replacementAssetId: newId))
                            done += 1
                            break
                        }
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingItems.append((act, newId, res.savedBytes, detail))
                    } catch {
                        let detail = "Kept original untouched: \(error.localizedDescription)"
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .downscale, status: .failed, detail: detail))
                        journal.entries[act.id]?.status = .failed
                        journal.entries[act.id]?.detail = detail
                    }
                    done += 1
                }

                if !verifiedOriginals.isEmpty {
                    let delRes = deleteAssetsBatched(ids: verifiedOriginals, chunkSize: batchSize)
                    for (act, newId, saved, okDetail) in pendingItems {
                        if delRes.committedIds.contains(act.item.primaryAssetId) {
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .downscale, status: .applied, detail: okDetail, bytesReclaimed: saved, replacementAssetId: newId))
                            journal.entries[act.id]?.status = .applied
                            journal.entries[act.id]?.detail = okDetail
                        } else {
                            let msg = "Downscaled copy (\(newId.prefix(8))…) created; delete not committed (\(delRes.userCancelled ? "cancelled" : (delRes.error?.localizedDescription ?? "error"))). Resume to finish delete safely."
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .downscale, status: .failed, detail: msg, replacementAssetId: newId))
                            journal.entries[act.id]?.status = .replacementCreated
                            journal.entries[act.id]?.detail = msg
                        }
                        journal.entries[act.id]?.updatedAt = Date()
                    }
                    if delRes.userCancelled { pausedOrCancelled = true }
                }
                do {
                    try persistJournal(journal, sessionStore: sessionStore)
                } catch {
                    pausedOrCancelled = true
                    break
                }
            }

            // 5. Video HEVC Transcode (archive original first if required -> transcode -> import -> verify -> delete original)
            for chunkStart in stride(from: 0, to: transcodeActions.count, by: batchSize) {
                if pausedOrCancelled || control?.shouldStopAfterBatch == true {
                    pausedOrCancelled = true
                    break
                }
                let chunk = Array(transcodeActions[chunkStart..<min(transcodeActions.count, chunkStart + batchSize)])
                var verifiedOriginals: [String] = []
                var pendingVideos: [(PlannedAction, String, Int64, String, [ExportedResourceRecord])] = []

                for act in chunk {
                    progress(Double(done) / Double(total), "Transcoding \(act.item.filename) → \(options.videoTranscodePreset.summaryLabel)…")
                    if let existingRepl = journal.entries[act.id]?.replacementAssetId,
                       PHAsset.fetchAssets(withLocalIdentifiers: [existingRepl], options: nil).firstObject != nil {
                        let recs = journal.entries[act.id]?.exportedResources ?? []
                        if options.videoTranscodePreset.requireArchiveBeforeReplace && (recs.isEmpty || !verifyExportedRecords(recs)) {
                            let detail = "Resume blocked: required archive missing or failed SHA-256 verification; original kept untouched."
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .transcodeVideo, status: .failed, detail: detail, replacementAssetId: existingRepl))
                            journal.entries[act.id]?.status = .failed
                            journal.entries[act.id]?.detail = detail
                            done += 1
                            continue
                        }
                        let saved = journal.entries[act.id]?.bytesReclaimed ?? act.estimatedBytesReclaimed
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingVideos.append((act, existingRepl, saved, "Resumed: HEVC replacement & archive verified; original moved to Recently Deleted.", recs))
                        done += 1
                        continue
                    }
                    do {
                        var archived: [ExportedResourceRecord] = []
                        if options.videoTranscodePreset.requireArchiveBeforeReplace, let archiveDir = options.archiveDirectory {
                            let exp = try exportAndVerifyItem(item: act.item, rootDir: archiveDir, targetBurstFrameIds: [])
                            archived = exp.records
                            journal.entries[act.id]?.status = .exported
                            journal.entries[act.id]?.exportedResources = archived
                            try persistJournal(journal, sessionStore: sessionStore)
                        }
                        let (res, newId) = try await replaceVideoWithHEVC(item: act.item, options: options, albumCache: albumCache)
                        let detail = "Transcoded \(res.outputWidth)×\(res.outputHeight) HEVC (\(ByteFmt.string(res.outputBytes)), saved \(ByteFmt.string(res.savedBytes))).\(archived.isEmpty ? "" : " Original archived & SHA-256 verified.")"
                        journal.entries[act.id]?.status = .replacementCreated
                        journal.entries[act.id]?.replacementAssetId = newId
                        journal.entries[act.id]?.bytesReclaimed = res.savedBytes
                        journal.entries[act.id]?.updatedAt = Date()
                        do {
                            try persistJournal(journal, sessionStore: sessionStore)
                        } catch {
                            pausedOrCancelled = true
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .transcodeVideo, status: .failed, detail: "Stopped: journal write failed after HEVC replacement created (\(error.localizedDescription)). Original kept untouched.", replacementAssetId: newId))
                            done += 1
                            break
                        }
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingVideos.append((act, newId, res.savedBytes, detail, archived))
                    } catch {
                        let detail = "HEVC transcode skipped/failed (original untouched): \(error.localizedDescription)"
                        outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: .transcodeVideo, status: .failed, detail: detail))
                        journal.entries[act.id]?.status = .failed
                        journal.entries[act.id]?.detail = detail
                    }
                    done += 1
                }

                if !verifiedOriginals.isEmpty {
                    let delRes = deleteAssetsBatched(ids: verifiedOriginals, chunkSize: batchSize)
                    for (act, newId, saved, okDetail, recs) in pendingVideos {
                        let firstRec = recs.first
                        if delRes.committedIds.contains(act.item.primaryAssetId) {
                            outcomes.append(ActionItemOutcome(
                                id: act.id, filename: act.item.filename,
                                action: .transcodeVideo, status: .applied, detail: okDetail,
                                bytesReclaimed: saved, sha256: firstRec?.sha256, outputPath: firstRec?.outputPath,
                                exportedResources: recs.isEmpty ? nil : recs, replacementAssetId: newId
                            ))
                            journal.entries[act.id]?.status = .applied
                            journal.entries[act.id]?.detail = okDetail
                        } else {
                            let msg = "HEVC copy (\(newId.prefix(8))…) created; delete not committed. Resume to finish safely."
                            outcomes.append(ActionItemOutcome(
                                id: act.id, filename: act.item.filename,
                                action: .transcodeVideo, status: .failed, detail: msg,
                                sha256: firstRec?.sha256, outputPath: firstRec?.outputPath,
                                exportedResources: recs.isEmpty ? nil : recs, replacementAssetId: newId
                            ))
                            journal.entries[act.id]?.status = .replacementCreated
                            journal.entries[act.id]?.detail = msg
                        }
                        journal.entries[act.id]?.updatedAt = Date()
                    }
                    if delRes.userCancelled { pausedOrCancelled = true }
                }
                do {
                    try persistJournal(journal, sessionStore: sessionStore)
                } catch {
                    pausedOrCancelled = true
                    break
                }
            }

            // 6. Universal Move & Delete / Export Copy (atomic .tmp -> rename + full per-resource SHA-256 manifest)
            if !archiveActions.isEmpty, let archiveDir = options.archiveDirectory {
                for chunkStart in stride(from: 0, to: archiveActions.count, by: batchSize) {
                    if pausedOrCancelled || control?.shouldStopAfterBatch == true {
                        pausedOrCancelled = true
                        break
                    }
                    let chunk = Array(archiveActions[chunkStart..<min(archiveActions.count, chunkStart + batchSize)])
                    var verifiedDeletes: [String] = []
                    var pendingDeletes: [(PlannedAction, ExportResult)] = []

                    for act in chunk {
                        progress(Double(done) / Double(total), "Exporting & verifying \(act.item.filename)…")
                        if act.decision == .archiveAndDelete,
                           let existing = journal.entries[act.id],
                           existing.status == .exported,
                           !existing.exportedResources.isEmpty {
                            let authorizedIds = Set(originalAssetIds(for: act))
                            let journalIds = Set(existing.originalAssetIds)
                            guard journalIds == authorizedIds else {
                                let detail = "Resume skipped: authorized asset targets changed (e.g. a Keep decision was added). Original kept untouched."
                                outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: act.decision, status: .skipped, detail: detail))
                                journal.entries[act.id]?.status = .skipped
                                journal.entries[act.id]?.detail = detail
                                done += 1
                                continue
                            }
                            guard verifyExportedRecords(existing.exportedResources) else {
                                let detail = "Resume blocked: exported archive missing or failed SHA-256 re-verification; original kept untouched."
                                outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: act.decision, status: .failed, detail: detail))
                                journal.entries[act.id]?.status = .failed
                                journal.entries[act.id]?.detail = detail
                                done += 1
                                continue
                            }
                            let res = ExportResult(
                                assetIds: existing.originalAssetIds,
                                records: existing.exportedResources
                            )
                            verifiedDeletes.append(contentsOf: res.assetIds)
                            pendingDeletes.append((act, res))
                            done += 1
                            continue
                        }
                        do {
                            let exportRes = try exportAndVerifyItem(
                                item: act.item,
                                rootDir: archiveDir,
                                targetBurstFrameIds: act.targetBurstFrameIds
                            )
                            if act.decision == .archiveAndDelete {
                                journal.entries[act.id]?.status = .exported
                                journal.entries[act.id]?.exportedResources = exportRes.records
                                journal.entries[act.id]?.originalAssetIds = exportRes.assetIds
                                journal.entries[act.id]?.updatedAt = Date()
                                try persistJournal(journal, sessionStore: sessionStore)
                                verifiedDeletes.append(contentsOf: exportRes.assetIds)
                                pendingDeletes.append((act, exportRes))
                            } else {
                                let detail = "Exported \(exportRes.fileCount) file(s) (SHA-256 \(exportRes.primarySHA.prefix(12))…); kept in Photos."
                                outcomes.append(ActionItemOutcome(
                                    id: act.id, filename: act.item.filename,
                                    action: .archiveOnly, status: .applied, detail: detail,
                                    bytesReclaimed: 0, sha256: exportRes.primarySHA, outputPath: exportRes.destinationPath,
                                    exportedResources: exportRes.records
                                ))
                                journal.entries[act.id]?.status = .applied
                                journal.entries[act.id]?.exportedResources = exportRes.records
                                journal.entries[act.id]?.detail = detail
                            }
                        } catch {
                            let detail = "Export failed (kept in Photos): \(error.localizedDescription)"
                            outcomes.append(ActionItemOutcome(id: act.id, filename: act.item.filename, action: act.decision, status: .failed, detail: detail))
                            journal.entries[act.id]?.status = .failed
                            journal.entries[act.id]?.detail = detail
                        }
                        done += 1
                    }

                    if !verifiedDeletes.isEmpty {
                        let alreadyCommittedAll = Set(pendingDeletes.flatMap { journal.entries[$0.0.id]?.committedDeleteAssetIds ?? [] })
                        let pendingIds = verifiedDeletes.filter { !alreadyCommittedAll.contains($0) }
                        let delRes = pendingIds.isEmpty ? DeleteBatchResult() : deleteAssetsBatched(ids: pendingIds, chunkSize: batchSize)
                        for (act, exp) in pendingDeletes {
                            var committed = Set(journal.entries[act.id]?.committedDeleteAssetIds ?? [])
                            committed.formUnion(exp.assetIds.filter { delRes.committedIds.contains($0) })
                            journal.entries[act.id]?.committedDeleteAssetIds = Array(committed).sorted()
                            if !exp.assetIds.isEmpty && exp.assetIds.allSatisfy({ committed.contains($0) }) {
                                let detail = "Moved \(exp.fileCount) file(s) (SHA-256 \(exp.primarySHA.prefix(12))…) to archive & moved library asset(s) to Recently Deleted."
                                outcomes.append(ActionItemOutcome(
                                    id: act.id, filename: act.item.filename,
                                    action: .archiveAndDelete, status: .applied, detail: detail,
                                    bytesReclaimed: act.estimatedBytesReclaimed,
                                    sha256: exp.primarySHA, outputPath: exp.destinationPath,
                                    exportedResources: exp.records
                                ))
                                journal.entries[act.id]?.status = .applied
                                journal.entries[act.id]?.detail = detail
                            } else {
                                let msg = "Exported \(exp.fileCount) file(s) safely; delete not committed (\(delRes.userCancelled ? "cancelled" : (delRes.error?.localizedDescription ?? "error"))). Resume to finish delete safely."
                                outcomes.append(ActionItemOutcome(
                                    id: act.id, filename: act.item.filename,
                                    action: .archiveAndDelete, status: .failed, detail: msg,
                                    sha256: exp.primarySHA, outputPath: exp.destinationPath,
                                    exportedResources: exp.records
                                ))
                                journal.entries[act.id]?.status = .exported
                                journal.entries[act.id]?.detail = msg
                            }
                            journal.entries[act.id]?.updatedAt = Date()
                        }
                        if delRes.userCancelled { pausedOrCancelled = true }
                    }
                    do {
                        try persistJournal(journal, sessionStore: sessionStore)
                    } catch {
                        pausedOrCancelled = true
                        break
                    }
                }
            }

            let incomplete = pausedOrCancelled || journal.hasIncompleteWork
            if incomplete {
                try? persistJournal(journal, sessionStore: sessionStore)
            } else {
                sessionStore?.clearActiveJournal()
            }

            progress(1.0, incomplete ? "Paused — \(journal.pendingCount) item(s) saved for resume." : "Completed \(outcomes.count) actions.")
            let receipt = ActionReceipt(dryRun: false, canary: options.canary, outcomes: outcomes)
            var saveErr: String? = nil
            do {
                try receiptStore.saveReceipt(receipt)
            } catch {
                saveErr = error.localizedDescription
            }
            return ExecutionRunResult(
                receipt: receipt,
                pausedOrIncomplete: incomplete,
                remainingJournal: incomplete ? journal : nil,
                receiptSaveError: saveErr,
                didStartLiveExecution: true
            )
        }.value
    }

    // MARK: - Helpers

    private static func failImmediately(
        skipped: [ActionItemOutcome],
        id: String,
        filename: String,
        action: CullDecision,
        detail: String,
        canary: Bool,
        receiptStore: ReceiptStore
    ) -> ExecutionRunResult {
        var outcomes = skipped
        outcomes.append(ActionItemOutcome(id: id, filename: filename, action: action, status: .failed, detail: detail))
        let receipt = ActionReceipt(dryRun: false, canary: canary, outcomes: outcomes)
        var saveErr: String? = nil
        do {
            try receiptStore.saveReceipt(receipt)
        } catch {
            saveErr = error.localizedDescription
        }
        return ExecutionRunResult(receipt: receipt, pausedOrIncomplete: false, remainingJournal: nil, receiptSaveError: saveErr)
    }

    private static func persistJournal(_ journal: ExecutionJournal, sessionStore: SessionStore?) throws {
        guard let sessionStore else { return }
        var mutable = journal
        mutable.updatedAt = Date()
        try sessionStore.saveJournal(mutable)
    }

    private static func verifyExportedRecords(_ records: [ExportedResourceRecord]) -> Bool {
        let fm = FileManager.default
        for rec in records {
            let url = URL(fileURLWithPath: rec.outputPath)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size == rec.bytes,
                  size > 0,
                  let sha = try? PathValidator.sha256Hex(of: url),
                  sha == rec.sha256
            else {
                return false
            }
        }
        return true
    }

    private static func originalAssetIds(for act: PlannedAction) -> [String] {
        if act.item.category == .bursts {
            var ids = act.targetBurstFrameIds
            for fid in act.targetBurstFrameIds {
                if let frame = act.item.burstFrames.first(where: { $0.id == fid }),
                   let comp = frame.companionAssetId {
                    ids.append(comp)
                }
            }
            return Array(Set(ids))
        }
        var ids = [act.item.primaryAssetId]
        if (act.decision == .delete || act.decision == .archiveAndDelete),
           let comp = act.item.companionAssetId {
            ids.append(comp)
        }
        return Array(Set(ids))
    }

    private static func simulatedDetail(for act: PlannedAction, options: ActionExecutionOptions) -> String {
        switch act.decision {
        case .stripRaw:
            if act.item.rawPairKind == .stacked {
                return "Would extract verified JPEG, preserve metadata/albums, and move RAW+JPEG original to Recently Deleted."
            }
            return "Would\(options.syncMetadataOnSeparatePair ? " sync metadata to JPEG and" : "") move RAW asset to Recently Deleted."
        case .downscale:
            return "Would encode \(options.downscalePreset.summaryLabel), verify pixels, preserve EXIF/GPS/albums, and move original to Recently Deleted."
        case .transcodeVideo:
            let arch = options.videoTranscodePreset.requireArchiveBeforeReplace ? "archive original (SHA-256), " : ""
            return "Would \(arch)transcode to \(options.videoTranscodePreset.summaryLabel), verify playback, and move original to Recently Deleted."
        case .keepBestDeleteRest:
            return "Would keep best frame(s) and move \(act.targetBurstFrameIds.count) frame(s) to Recently Deleted."
        case .delete:
            if act.item.category == .bursts {
                return "Would move \(act.targetBurstFrameIds.count) burst frame(s) to Recently Deleted."
            }
            return "Would move asset to Apple Photos Recently Deleted."
        case .archiveAndDelete:
            return "Would atomically export original file(s), verify SHA-256, and move library asset(s) to Recently Deleted."
        case .archiveOnly:
            return "Would export verified copy to chosen folder (keeping original in Photos)."
        case .stageAlbum:
            return "Would add asset(s) to album '\(options.stageAlbumName)'."
        case .undecided, .keep:
            return "No change."
        }
    }

    private static func fetchAssets(ids: [String]) -> [PHAsset] {
        let unique = Array(Set(ids))
        let result = PHAsset.fetchAssets(withLocalIdentifiers: unique, options: nil)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        for i in 0..<result.count {
            assets.append(result.object(at: i))
        }
        return assets
    }

    private struct DeleteBatchResult {
        var committedIds: Set<String> = []
        var failedIds: Set<String> = []
        var userCancelled: Bool = false
        var error: Error? = nil
    }

    private static func isUserCancelError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == PHPhotosError.errorDomain && ns.code == PHPhotosError.userCancelled.rawValue {
            return true
        }
        if ns.code == 3072 { return true }
        if ns.localizedDescription.lowercased().contains("cancel") { return true }
        return false
    }

    private static func deleteAssetsBatched(ids: [String], chunkSize: Int) -> DeleteBatchResult {
        var res = DeleteBatchResult()
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return res }

        let allFetched = fetchAssets(ids: unique)
        let foundMap = Dictionary(uniqueKeysWithValues: allFetched.map { ($0.localIdentifier, $0) })
        let deletable = unique.compactMap { id -> PHAsset? in
            guard let a = foundMap[id], a.canPerform(.delete) else {
                res.failedIds.insert(id)
                return nil
            }
            return a
        }

        guard !deletable.isEmpty else {
            res.error = NSError(domain: "PhotoSweep", code: 20, userInfo: [NSLocalizedDescriptionKey: "No deletable assets found for batch."])
            return res
        }

        for start in stride(from: 0, to: deletable.count, by: chunkSize) {
            let slice = Array(deletable[start..<min(deletable.count, start + chunkSize)])
            let sliceIds = slice.map(\.localIdentifier)
            do {
                try PHPhotoLibrary.shared().performChangesAndWait {
                    PHAssetChangeRequest.deleteAssets(slice as NSArray)
                }
                res.committedIds.formUnion(sliceIds)
            } catch {
                res.failedIds.formUnion(sliceIds)
                res.error = error
                if isUserCancelError(error) {
                    res.userCancelled = true
                }
                break
            }
        }
        return res
    }

    private static func stageAssets(ids: [String], albumTitle: String) throws {
        let title = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: "PhotoSweep", code: 2, userInfo: [NSLocalizedDescriptionKey: "Album name cannot be empty."])
        }
        let assets = fetchAssets(ids: ids)
        guard !assets.isEmpty else { return }

        let fetchOpts = PHFetchOptions()
        fetchOpts.predicate = NSPredicate(format: "title == %@", title)
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: fetchOpts).firstObject

        var existingIds: Set<String> = []
        if let existing {
            let inCol = PHAsset.fetchAssets(in: existing, options: nil)
            for i in 0..<inCol.count {
                existingIds.insert(inCol.object(at: i).localIdentifier)
            }
        }
        let missing = assets.filter { !existingIds.contains($0.localIdentifier) }
        guard !missing.isEmpty else { return }

        try PHPhotoLibrary.shared().performChangesAndWait {
            if let existing, let req = PHAssetCollectionChangeRequest(for: existing) {
                req.addAssets(missing as NSArray)
            } else {
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                req.addAssets(missing as NSArray)
            }
        }
    }

    private static func buildAssetAlbumIndex() -> [String: [PHAssetCollection]] {
        var map: [String: [PHAssetCollection]] = [:]
        let allAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        for i in 0..<allAlbums.count {
            autoreleasepool {
                let col = allAlbums.object(at: i)
                let opts = PHFetchOptions()
                opts.includeHiddenAssets = true
                let inCol = PHAsset.fetchAssets(in: col, options: opts)
                for j in 0..<inCol.count {
                    map[inCol.object(at: j).localIdentifier, default: []].append(col)
                }
            }
        }
        return map
    }

    private static func syncMetadata(fromAssetId: String, toAssetId: String, albumCache: [String: [PHAssetCollection]]) throws {
        guard let src = PHAsset.fetchAssets(withLocalIdentifiers: [fromAssetId], options: nil).firstObject,
              let dst = PHAsset.fetchAssets(withLocalIdentifiers: [toAssetId], options: nil).firstObject
        else {
            throw NSError(domain: "PhotoSweep", code: 22, userInfo: [NSLocalizedDescriptionKey: "RAW or companion JPEG missing during metadata sync."])
        }

        let srcExt = PhotoKitHelpers.extendedInfo(src)
        let dstExt = PhotoKitHelpers.extendedInfo(dst)

        let srcAlbums = albumCache[fromAssetId] ?? []
        let dstAlbumIds = Set((albumCache[toAssetId] ?? []).map(\.localIdentifier))
        let missingAlbums = srcAlbums.filter { !dstAlbumIds.contains($0.localIdentifier) }

        try PHPhotoLibrary.shared().performChangesAndWait {
            let req = PHAssetChangeRequest(for: dst)
            if src.isFavorite && !dst.isFavorite { req.isFavorite = true }
            if dst.location == nil, let loc = src.location { req.location = loc }
            if #available(macOS 27, *) {
                if (dstExt.caption ?? "").isEmpty, let c = srcExt.caption, !c.isEmpty {
                    req.caption = c
                }
                let dstKW = Set(dstExt.keywords.map { $0.lowercased() })
                for kw in srcExt.keywords where !dstKW.contains(kw.lowercased()) {
                    req.addKeyword(kw)
                }
                if dst.rating == .unset && src.rating != .unset {
                    req.rating = src.rating
                }
            }
            for col in missingAlbums {
                PHAssetCollectionChangeRequest(for: col)?.addAssets([dst] as NSArray)
            }
        }
    }

    private final class ErrorBox: @unchecked Sendable {
        var error: Error?
    }

    private static func exportResource(_ resource: PHAssetResource, to destURL: URL) throws {
        _ = try exportResourceWithStreamSHA(resource, to: destURL)
    }

    private static func exportResourceWithStreamSHA(_ resource: PHAssetResource, to destURL: URL) throws -> (sha256: String, bytes: Int64) {
        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        guard fm.createFile(atPath: destURL.path, contents: nil) else {
            throw NSError(domain: "PhotoSweep", code: 23, userInfo: [NSLocalizedDescriptionKey: "Could not create file at \(destURL.path)."])
        }
        let handle = try FileHandle(forWritingTo: destURL)
        var hasher = SHA256()
        var totalBytes: Int64 = 0
        let streamBox = ErrorBox()

        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        let sema = DispatchSemaphore(value: 0)

        PHAssetResourceManager.default().requestData(for: resource, options: opts) { chunk in
            guard streamBox.error == nil else { return }
            do {
                try handle.write(contentsOf: chunk)
                hasher.update(data: chunk)
                totalBytes += Int64(chunk.count)
            } catch {
                streamBox.error = error
            }
        } completionHandler: { err in
            if streamBox.error == nil, let err {
                streamBox.error = err
            }
            sema.signal()
        }
        sema.wait()
        try? handle.close()

        if let err = streamBox.error {
            try? fm.removeItem(at: destURL)
            throw err
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, totalBytes)
    }

    private static func replaceStackedRawWithJpeg(item: MediaItem, backupDir: URL?, allowEdited: Bool, albumCache: [String: [PHAssetCollection]]) throws -> String {
        guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [item.primaryAssetId], options: nil).firstObject else {
            throw NSError(domain: "PhotoSweep", code: 3, userInfo: [NSLocalizedDescriptionKey: "Original asset not found."])
        }
        if !allowEdited && PhotoKitHelpers.hasUserAdjustments(original) {
            throw NSError(domain: "PhotoSweep", code: 24, userInfo: [NSLocalizedDescriptionKey: "Asset has live user edits; kept original untouched."])
        }
        let resources = PHAssetResource.assetResources(for: original)
        guard let jpegRes = resources.first(where: {
            ($0.type == .photo || $0.type == .alternatePhoto) &&
            PairingEngine.isCompressedPhotoUTI(PhotoKitHelpers.resourceUTI($0), filename: PhotoKitHelpers.resourceFilename($0))
        }) else {
            throw NSError(domain: "PhotoSweep", code: 4, userInfo: [NSLocalizedDescriptionKey: "Compressed JPEG/HEIC resource not found on stacked asset."])
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("photosweep_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let jpegName = PhotoKitHelpers.resourceFilename(jpegRes)
        let jpegURL = tmpDir.appendingPathComponent(jpegName)
        try exportResource(jpegRes, to: jpegURL)

        guard Downscaler.verifyImageFile(at: jpegURL) != nil else {
            throw NSError(domain: "PhotoSweep", code: 5, userInfo: [NSLocalizedDescriptionKey: "Extracted JPEG failed pixel-decode integrity check."])
        }

        if let backupDir,
           let rawRes = resources.first(where: {
               ($0.type == .photo || $0.type == .alternatePhoto) &&
               PairingEngine.isRawUTI(PhotoKitHelpers.resourceUTI($0), filename: PhotoKitHelpers.resourceFilename($0))
           }) {
            let fm = FileManager.default
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let dest = PathValidator.collisionSafeDestination(in: backupDir, filename: PhotoKitHelpers.resourceFilename(rawRes))
            let tmp = PathValidator.tempSiblingURL(for: dest)
            _ = try exportResourceWithStreamSHA(rawRes, to: tmp)
            try fm.moveItem(at: tmp, to: dest)
        }

        let albums = albumCache[item.primaryAssetId] ?? []
        let extInfo = PhotoKitHelpers.extendedInfo(original)
        var createdId: String?

        try PHPhotoLibrary.shared().performChangesAndWait {
            let req = PHAssetCreationRequest.forAsset()
            let createOpts = PHAssetResourceCreationOptions()
            createOpts.originalFilename = jpegName
            req.addResource(with: .photo, fileURL: jpegURL, options: createOpts)
            req.creationDate = original.creationDate
            req.location = original.location
            req.isFavorite = original.isFavorite
            req.isHidden = original.isHidden
            if #available(macOS 27, *) {
                if let c = extInfo.caption, !c.isEmpty { req.caption = c }
                req.rating = original.rating
                for kw in extInfo.keywords { req.addKeyword(kw) }
            }
            guard let placeholder = req.placeholderForCreatedAsset else { return }
            createdId = placeholder.localIdentifier
            for col in albums {
                PHAssetCollectionChangeRequest(for: col)?.addAssets([placeholder] as NSArray)
            }
        }

        guard let newId = createdId,
              let verified = PHAsset.fetchAssets(withLocalIdentifiers: [newId], options: nil).firstObject
        else {
            throw NSError(domain: "PhotoSweep", code: 6, userInfo: [NSLocalizedDescriptionKey: "New JPEG asset could not be verified after import."])
        }
        let newResources = PHAssetResource.assetResources(for: verified)
        if newResources.contains(where: { PairingEngine.isRawUTI(PhotoKitHelpers.resourceUTI($0), filename: PhotoKitHelpers.resourceFilename($0)) }) {
            throw NSError(domain: "PhotoSweep", code: 7, userInfo: [NSLocalizedDescriptionKey: "Replacement unexpectedly contained a RAW resource."])
        }
        return newId
    }

    private static func replaceWithDownscaled(item: MediaItem, options: ActionExecutionOptions, albumCache: [String: [PHAssetCollection]]) throws -> (DownscaleResult, String) {
        guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [item.primaryAssetId], options: nil).firstObject else {
            throw NSError(domain: "PhotoSweep", code: 8, userInfo: [NSLocalizedDescriptionKey: "Original asset not found."])
        }
        if !options.allowEdited && PhotoKitHelpers.hasUserAdjustments(original) {
            throw NSError(domain: "PhotoSweep", code: 25, userInfo: [NSLocalizedDescriptionKey: "Asset has live user edits; kept original untouched."])
        }
        let resources = PHAssetResource.assetResources(for: original)
        let originalRes = resources.first(where: { $0.type == .photo }) ?? resources.first
        let preferred: PHAssetResource? = (options.allowEdited && PhotoKitHelpers.hasUserAdjustments(original))
            ? (resources.first(where: { $0.type == .fullSizePhoto }) ?? originalRes)
            : originalRes
        guard let sourceRes = preferred else {
            throw NSError(domain: "PhotoSweep", code: 9, userInfo: [NSLocalizedDescriptionKey: "No source image resource found."])
        }

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("photosweep_ds_\(UUID().uuidString)", isDirectory: true)
        let srcDir = tmpRoot.appendingPathComponent("src", isDirectory: true)
        let outDir = tmpRoot.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let srcFilename = PhotoKitHelpers.resourceFilename(sourceRes)
        let srcURL = srcDir.appendingPathComponent(srcFilename)
        try exportResource(sourceRes, to: srcURL)

        let stem = (srcFilename as NSString).deletingPathExtension
        let outFilename = "\(stem).\(options.downscalePreset.format.fileExtension)"
        let outURL = outDir.appendingPathComponent(outFilename)

        let isRawSource = item.category == .standaloneRaw || PairingEngine.isRawUTI(PhotoKitHelpers.resourceUTI(sourceRes), filename: srcFilename)
        let result: DownscaleResult
        if isRawSource {
            let fallbackCG = renderAssetFallbackCGImage(
                original,
                maxLongEdge: options.downscalePreset.maxLongEdge,
                allowEdited: options.allowEdited && PhotoKitHelpers.hasUserAdjustments(original)
            )
            result = try Downscaler.convertRawToImage(
                sourceURL: srcURL,
                destURL: outURL,
                preset: options.downscalePreset,
                fallbackCGImage: fallbackCG,
                requireMinSavingsRatio: 0.10
            )
        } else {
            result = try Downscaler.downscaleImage(
                sourceURL: srcURL,
                destURL: outURL,
                preset: options.downscalePreset,
                requireMinSavingsRatio: 0.10
            )
        }

        guard Downscaler.verifyImageFile(at: outURL) != nil else {
            throw NSError(domain: "PhotoSweep", code: 28, userInfo: [NSLocalizedDescriptionKey: "Encoded image failed pixel-decode verification."])
        }

        if let backupDir = options.backupDirectory, let backupRes = originalRes {
            let fm = FileManager.default
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let dest = PathValidator.collisionSafeDestination(in: backupDir, filename: PhotoKitHelpers.resourceFilename(backupRes))
            let tmp = PathValidator.tempSiblingURL(for: dest)
            if backupRes.type == sourceRes.type && PhotoKitHelpers.resourceFilename(backupRes) == srcFilename {
                try fm.copyItem(at: srcURL, to: tmp)
            } else {
                try exportResource(backupRes, to: tmp)
            }
            try fm.moveItem(at: tmp, to: dest)
        }

        let albums = albumCache[item.primaryAssetId] ?? []
        let extInfo = PhotoKitHelpers.extendedInfo(original)
        var createdId: String?

        try PHPhotoLibrary.shared().performChangesAndWait {
            let req = PHAssetCreationRequest.forAsset()
            let createOpts = PHAssetResourceCreationOptions()
            createOpts.originalFilename = outFilename
            req.addResource(with: .photo, fileURL: outURL, options: createOpts)
            req.creationDate = original.creationDate
            req.location = original.location
            req.isFavorite = original.isFavorite
            req.isHidden = original.isHidden
            if #available(macOS 27, *) {
                if let c = extInfo.caption, !c.isEmpty { req.caption = c }
                req.rating = original.rating
                for kw in extInfo.keywords { req.addKeyword(kw) }
            }
            guard let placeholder = req.placeholderForCreatedAsset else { return }
            createdId = placeholder.localIdentifier
            for col in albums {
                PHAssetCollectionChangeRequest(for: col)?.addAssets([placeholder] as NSArray)
            }
        }

        guard let newId = createdId,
              let verified = PHAsset.fetchAssets(withLocalIdentifiers: [newId], options: nil).firstObject
        else {
            throw NSError(domain: "PhotoSweep", code: 10, userInfo: [NSLocalizedDescriptionKey: "Downscaled asset could not be verified after import."])
        }
        if isRawSource {
            let newResources = PHAssetResource.assetResources(for: verified)
            if newResources.contains(where: { PairingEngine.isRawUTI(PhotoKitHelpers.resourceUTI($0), filename: PhotoKitHelpers.resourceFilename($0)) }) {
                throw NSError(domain: "PhotoSweep", code: 15, userInfo: [NSLocalizedDescriptionKey: "Converted asset unexpectedly contained a RAW resource."])
            }
        }
        return (result, newId)
    }

    private static func replaceVideoWithHEVC(item: MediaItem, options: ActionExecutionOptions, albumCache: [String: [PHAssetCollection]]) async throws -> (VideoTranscodeResult, String) {
        guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [item.primaryAssetId], options: nil).firstObject else {
            throw NSError(domain: "PhotoSweep", code: 30, userInfo: [NSLocalizedDescriptionKey: "Original video asset not found."])
        }
        if PhotoKitHelpers.hasUserAdjustments(original) {
            throw NSError(domain: "PhotoSweep", code: 31, userInfo: [NSLocalizedDescriptionKey: "Edited videos are protected from HEVC transcoding to preserve edits; use Move & Delete or Keep."])
        }
        let resources = PHAssetResource.assetResources(for: original)
        guard let videoRes = resources.first(where: { $0.type == .video }) ?? resources.first else {
            throw NSError(domain: "PhotoSweep", code: 32, userInfo: [NSLocalizedDescriptionKey: "No source video resource found."])
        }

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("photosweep_hevc_\(UUID().uuidString)", isDirectory: true)
        let srcDir = tmpRoot.appendingPathComponent("src", isDirectory: true)
        let outDir = tmpRoot.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let srcFilename = PhotoKitHelpers.resourceFilename(videoRes)
        let srcURL = srcDir.appendingPathComponent(srcFilename)
        try exportResource(videoRes, to: srcURL)

        let stem = (srcFilename as NSString).deletingPathExtension
        let outFilename = "\(stem)_HEVC.mov"
        let outURL = outDir.appendingPathComponent(outFilename)

        let transcodeRes = try await VideoTranscoder.transcodeToHEVC(
            sourceURL: srcURL,
            destURL: outURL,
            preset: options.videoTranscodePreset,
            requireMinSavingsRatio: 0.15
        )

        let albums = albumCache[item.primaryAssetId] ?? []
        let extInfo = PhotoKitHelpers.extendedInfo(original)
        var createdId: String?

        try PHPhotoLibrary.shared().performChangesAndWait {
            let req = PHAssetCreationRequest.forAsset()
            let createOpts = PHAssetResourceCreationOptions()
            createOpts.originalFilename = outFilename
            req.addResource(with: .video, fileURL: outURL, options: createOpts)
            req.creationDate = original.creationDate
            req.location = original.location
            req.isFavorite = original.isFavorite
            req.isHidden = original.isHidden
            if #available(macOS 27, *) {
                if let c = extInfo.caption, !c.isEmpty { req.caption = c }
                req.rating = original.rating
                for kw in extInfo.keywords { req.addKeyword(kw) }
            }
            guard let placeholder = req.placeholderForCreatedAsset else { return }
            createdId = placeholder.localIdentifier
            for col in albums {
                PHAssetCollectionChangeRequest(for: col)?.addAssets([placeholder] as NSArray)
            }
        }

        guard let newId = createdId,
              PHAsset.fetchAssets(withLocalIdentifiers: [newId], options: nil).firstObject != nil
        else {
            throw NSError(domain: "PhotoSweep", code: 33, userInfo: [NSLocalizedDescriptionKey: "HEVC replacement video could not be verified after import."])
        }
        return (transcodeRes, newId)
    }

    private final class ImageBox: @unchecked Sendable {
        var image: CGImage?
    }

    private static func renderAssetFallbackCGImage(_ asset: PHAsset, maxLongEdge: Int?, allowEdited: Bool) -> CGImage? {
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .exact
        opts.version = allowEdited ? .current : .unadjusted
        let longEdge = maxLongEdge.map { CGFloat($0) } ?? max(CGFloat(asset.pixelWidth), CGFloat(asset.pixelHeight))
        let targetSize = CGSize(width: max(64, longEdge), height: max(64, longEdge))
        let box = ImageBox()
        PHImageManager.default().requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFit, options: opts) { img, _ in
            guard let img else { return }
            var rect = CGRect(origin: .zero, size: img.size)
            box.image = img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        return box.image
    }

    private struct ExportResult {
        let assetIds: [String]
        let records: [ExportedResourceRecord]
        var fileCount: Int { records.count }
        var primarySHA: String { records.first?.sha256 ?? "" }
        var destinationPath: String { records.first?.outputPath ?? "" }
    }

    private static func exportAndVerifyItem(
        item: MediaItem,
        rootDir: URL,
        targetBurstFrameIds: [String]
    ) throws -> ExportResult {
        let yearFolder = item.year.map(String.init) ?? "Unknown"
        let categorySlug: String = {
            switch item.category {
            case .rawPlusJpeg: return "RAW+JPEG"
            case .hugeVideos: return "Videos"
            case .largePhotos: return "LargePhotos"
            case .bursts: return "Bursts"
            case .standaloneRaw: return "RAWOnly"
            }
        }()
        var destDir = rootDir
            .appendingPathComponent(yearFolder, isDirectory: true)
            .appendingPathComponent(categorySlug, isDirectory: true)

        var targetAssetIds: [String] = []
        if item.category == .bursts {
            let folderName = PairingEngine.normalizedStem(item.filename)
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            destDir = destDir.appendingPathComponent(folderName.isEmpty ? "burst" : String(folderName.prefix(48)), isDirectory: true)
            let frameIds = targetBurstFrameIds.isEmpty ? item.burstFrames.map(\.id) : targetBurstFrameIds
            targetAssetIds.append(contentsOf: frameIds)
            for fid in frameIds {
                if let f = item.burstFrames.first(where: { $0.id == fid }), let comp = f.companionAssetId {
                    targetAssetIds.append(comp)
                }
            }
        } else {
            targetAssetIds.append(item.primaryAssetId)
            if let comp = item.companionAssetId {
                targetAssetIds.append(comp)
            }
        }

        let uniqueIds = Array(Set(targetAssetIds))
        let assets = fetchAssets(ids: uniqueIds)
        guard !assets.isEmpty else {
            throw NSError(domain: "PhotoSweep", code: 11, userInfo: [NSLocalizedDescriptionKey: "Original asset(s) not found."])
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        var records: [ExportedResourceRecord] = []
        var exportedAssetIds: [String] = []

        for asset in assets {
            let resources = PHAssetResource.assetResources(for: asset)
            var exportable: [PHAssetResource]
            if asset.mediaType == .video {
                exportable = resources.filter { $0.type == .video }
            } else {
                exportable = resources.filter { $0.type == .photo || $0.type == .alternatePhoto }
                if asset.mediaSubtypes.contains(.photoLive) {
                    let paired = resources.filter { $0.type == .pairedVideo }
                    let fullPaired = resources.filter { $0.type == .fullSizePairedVideo }
                    let motionResources = paired.isEmpty ? fullPaired : paired
                    guard !motionResources.isEmpty else {
                        throw NSError(
                            domain: "PhotoSweep",
                            code: 27,
                            userInfo: [NSLocalizedDescriptionKey: "Live Photo motion video (.pairedVideo) is unavailable; kept original in Photos."]
                        )
                    }
                    exportable.append(contentsOf: motionResources)
                }
            }
            let chosen = exportable.isEmpty ? (resources.first.map { [$0] } ?? []) : exportable
            guard !chosen.isEmpty else {
                throw NSError(domain: "PhotoSweep", code: 12, userInfo: [NSLocalizedDescriptionKey: "No exportable original resource found."])
            }

            for res in chosen {
                let finalURL = PathValidator.collisionSafeDestination(in: destDir, filename: PhotoKitHelpers.resourceFilename(res))
                let tmpURL = PathValidator.tempSiblingURL(for: finalURL)
                let streamRes = try exportResourceWithStreamSHA(res, to: tmpURL)
                let attrs = try fm.attributesOfItem(atPath: tmpURL.path)
                let writtenBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard writtenBytes > 0, writtenBytes == streamRes.bytes else {
                    try? fm.removeItem(at: tmpURL)
                    throw NSError(domain: "PhotoSweep", code: 13, userInfo: [NSLocalizedDescriptionKey: "Exported file size mismatch: \(finalURL.lastPathComponent)"])
                }
                let expected = PhotoKitHelpers.resourceByteSize(res)
                if expected > 0 && writtenBytes != expected {
                    try? fm.removeItem(at: tmpURL)
                    throw NSError(domain: "PhotoSweep", code: 14, userInfo: [NSLocalizedDescriptionKey: "Byte count mismatch (\(writtenBytes) != \(expected)) for \(finalURL.lastPathComponent)."])
                }
                let diskSHA = try PathValidator.sha256Hex(of: tmpURL)
                guard diskSHA == streamRes.sha256 else {
                    try? fm.removeItem(at: tmpURL)
                    throw NSError(domain: "PhotoSweep", code: 26, userInfo: [NSLocalizedDescriptionKey: "SHA-256 mismatch on exported file \(finalURL.lastPathComponent); kept original in Photos."])
                }
                // Atomic finalize rename only AFTER full SHA-256 verification succeeds
                try fm.moveItem(at: tmpURL, to: finalURL)
                records.append(ExportedResourceRecord(
                    filename: finalURL.lastPathComponent,
                    resourceType: String(res.type.rawValue),
                    bytes: writtenBytes,
                    sha256: diskSHA,
                    outputPath: finalURL.path
                ))
            }
            exportedAssetIds.append(asset.localIdentifier)
        }

        guard !records.isEmpty else {
            throw NSError(domain: "PhotoSweep", code: 16, userInfo: [NSLocalizedDescriptionKey: "No files were exported."])
        }
        return ExportResult(assetIds: exportedAssetIds, records: records)
    }
}
