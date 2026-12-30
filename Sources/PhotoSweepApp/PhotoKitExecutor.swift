import AppKit
import Foundation
import PhotoSweepCore
@preconcurrency import Photos
import UniformTypeIdentifiers

public enum PhotoKitExecutor {
    private static let chunkSize = 25

    public static func execute(
        plan: ExecutionPlan,
        options: ActionExecutionOptions,
        demoMode: Bool,
        receiptStore: ReceiptStore,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async -> ActionReceipt {
        if options.dryRun || demoMode {
            var outcomes = plan.skippedOutcomes
            let total = max(1, plan.actions.count)
            for (idx, act) in plan.actions.enumerated() {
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
            try? receiptStore.saveReceipt(receipt)
            return receipt
        }

        // Validate output directories upfront if needed
        if let backupDir = options.backupDirectory {
            do {
                try PathValidator.validateOutputDirectory(backupDir)
            } catch {
                var outcomes = plan.skippedOutcomes
                outcomes.append(ActionItemOutcome(id: "backup-dir", filename: backupDir.path, action: .stripRaw, status: .failed, detail: error.localizedDescription))
                let receipt = ActionReceipt(dryRun: false, canary: options.canary, outcomes: outcomes)
                try? receiptStore.saveReceipt(receipt)
                return receipt
            }
        }
        if plan.actions.contains(where: { $0.decision == .archiveOnly || $0.decision == .archiveAndDelete }) {
            guard let archiveDir = options.archiveDirectory else {
                var outcomes = plan.skippedOutcomes
                outcomes.append(ActionItemOutcome(id: "archive-dir", filename: "Archive", action: .archiveOnly, status: .failed, detail: "No archive directory selected."))
                let receipt = ActionReceipt(dryRun: false, canary: options.canary, outcomes: outcomes)
                try? receiptStore.saveReceipt(receipt)
                return receipt
            }
            do {
                try PathValidator.validateOutputDirectory(archiveDir)
            } catch {
                var outcomes = plan.skippedOutcomes
                outcomes.append(ActionItemOutcome(id: "archive-dir", filename: archiveDir.path, action: .archiveOnly, status: .failed, detail: error.localizedDescription))
                let receipt = ActionReceipt(dryRun: false, canary: options.canary, outcomes: outcomes)
                try? receiptStore.saveReceipt(receipt)
                return receipt
            }
        }

        return await Task.detached(priority: .userInitiated) {
            var outcomes = plan.skippedOutcomes
            let total = max(1, plan.actions.count)
            var done = 0

            // Build album index once for the whole execution batch (O(1) per asset lookup)
            let albumCache = buildAssetAlbumIndex()

            // Partition actions by flow for clean BATCHED PHAssetChangeRequest.deleteAssets calls
            let stageActions = plan.actions.filter { $0.decision == .stageAlbum }
            let deleteActions = plan.actions.filter { $0.decision == .delete }
            let stripActions = plan.actions.filter { $0.decision == .stripRaw }
            let downscaleActions = plan.actions.filter { $0.decision == .downscale }
            let archiveActions = plan.actions.filter { $0.decision == .archiveOnly || $0.decision == .archiveAndDelete }

            // 1. Stage to Album
            if !stageActions.isEmpty {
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
                        outcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .stageAlbum, status: .applied,
                            detail: "Added to album '\(options.stageAlbumName)'."
                        ))
                        done += 1
                    }
                } catch {
                    for act in stageActions {
                        outcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .stageAlbum, status: .failed,
                            detail: error.localizedDescription
                        ))
                        done += 1
                    }
                }
            }

            // 2. Direct Deletes & Burst Frame Deletes (batched per chunk)
            for chunkStart in stride(from: 0, to: deleteActions.count, by: chunkSize) {
                let chunk = Array(deleteActions[chunkStart..<min(deleteActions.count, chunkStart + chunkSize)])
                var idsToDelete: [String] = []
                for act in chunk {
                    if act.item.category == .bursts {
                        idsToDelete.append(contentsOf: act.targetBurstFrameIds)
                        for fid in act.targetBurstFrameIds {
                            if let frame = act.item.burstFrames.first(where: { $0.id == fid }),
                               let comp = frame.companionAssetId {
                                idsToDelete.append(comp)
                            }
                        }
                    } else {
                        idsToDelete.append(act.item.primaryAssetId)
                        if let comp = act.item.companionAssetId {
                            idsToDelete.append(comp)
                        }
                    }
                }
                progress(Double(done) / Double(total), "Moving \(idsToDelete.count) assets to Recently Deleted…")
                do {
                    try deleteAssetsBatched(ids: idsToDelete)
                    for act in chunk {
                        outcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .delete, status: .applied,
                            detail: "Moved to Apple Photos Recently Deleted (30-day recovery).",
                            bytesReclaimed: act.estimatedBytesReclaimed
                        ))
                        done += 1
                    }
                } catch {
                    for act in chunk {
                        outcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .delete, status: .failed,
                            detail: error.localizedDescription
                        ))
                        done += 1
                    }
                }
            }

            // 3. Strip RAW (separate pairs: sync metadata -> batch delete RAW; stacked: extract JPEG -> verify -> create -> batch delete)
            let separateStrips = stripActions.filter { $0.item.rawPairKind == .separate }
            for chunkStart in stride(from: 0, to: separateStrips.count, by: chunkSize) {
                let chunk = Array(separateStrips[chunkStart..<min(separateStrips.count, chunkStart + chunkSize)])
                var verifiedRawIds: [String] = []
                var pendingOutcomes: [ActionItemOutcome] = []

                for act in chunk {
                    progress(Double(done) / Double(total), "Syncing metadata & preparing \(act.item.filename)…")
                    if options.syncMetadataOnSeparatePair, let jpegId = act.item.companionAssetId {
                        do {
                            try syncMetadata(fromAssetId: act.item.primaryAssetId, toAssetId: jpegId, albumCache: albumCache)
                        } catch {
                            outcomes.append(ActionItemOutcome(
                                id: act.id, filename: act.item.filename,
                                action: .stripRaw, status: .failed,
                                detail: "Metadata sync failed (RAW untouched): \(error.localizedDescription)"
                            ))
                            done += 1
                            continue
                        }
                    }
                    verifiedRawIds.append(act.item.primaryAssetId)
                    pendingOutcomes.append(ActionItemOutcome(
                        id: act.id, filename: act.item.filename,
                        action: .stripRaw, status: .applied,
                        detail: "JPEG kept intact\(options.syncMetadataOnSeparatePair ? " (metadata synced)" : ""). RAW moved to Recently Deleted.",
                        bytesReclaimed: act.estimatedBytesReclaimed
                    ))
                    done += 1
                }

                if !verifiedRawIds.isEmpty {
                    do {
                        try deleteAssetsBatched(ids: verifiedRawIds)
                        outcomes.append(contentsOf: pendingOutcomes)
                    } catch {
                        for p in pendingOutcomes {
                            outcomes.append(ActionItemOutcome(
                                id: p.id, filename: p.filename,
                                action: .stripRaw, status: .failed,
                                detail: "Delete cancelled or failed: \(error.localizedDescription)"
                            ))
                        }
                    }
                }
            }

            let stackedStrips = stripActions.filter { $0.item.rawPairKind == .stacked }
            for chunkStart in stride(from: 0, to: stackedStrips.count, by: chunkSize) {
                let chunk = Array(stackedStrips[chunkStart..<min(stackedStrips.count, chunkStart + chunkSize)])
                var verifiedOriginals: [String] = []
                var pendingOutcomes: [ActionItemOutcome] = []

                for act in chunk {
                    progress(Double(done) / Double(total), "Extracting JPEG from \(act.item.filename)…")
                    do {
                        let newId = try replaceStackedRawWithJpeg(item: act.item, backupDir: options.backupDirectory, albumCache: albumCache)
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingOutcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .stripRaw, status: .applied,
                            detail: "Created verified JPEG asset (\(newId.prefix(8))…) with albums & metadata; original moved to Recently Deleted.",
                            bytesReclaimed: act.estimatedBytesReclaimed
                        ))
                    } catch {
                        outcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .stripRaw, status: .failed,
                            detail: "Kept original untouched: \(error.localizedDescription)"
                        ))
                    }
                    done += 1
                }

                if !verifiedOriginals.isEmpty {
                    progress(Double(done) / Double(total), "Moving \(verifiedOriginals.count) replaced RAW+JPEG originals to Recently Deleted…")
                    do {
                        try deleteAssetsBatched(ids: verifiedOriginals)
                        outcomes.append(contentsOf: pendingOutcomes)
                    } catch {
                        for p in pendingOutcomes {
                            outcomes.append(ActionItemOutcome(
                                id: p.id, filename: p.filename,
                                action: .stripRaw, status: .failed,
                                detail: "Replacement created, delete cancelled/failed: \(error.localizedDescription)"
                            ))
                        }
                    }
                }
            }

            // 4. Downscale Large Photos / Standalone RAWs (batched delete ONCE per chunk)
            for chunkStart in stride(from: 0, to: downscaleActions.count, by: chunkSize) {
                let chunk = Array(downscaleActions[chunkStart..<min(downscaleActions.count, chunkStart + chunkSize)])
                var verifiedOriginals: [String] = []
                var pendingOutcomes: [ActionItemOutcome] = []

                for act in chunk {
                    progress(Double(done) / Double(total), "Downscaling \(act.item.filename)…")
                    do {
                        let res = try replaceWithDownscaled(item: act.item, options: options, albumCache: albumCache)
                        verifiedOriginals.append(act.item.primaryAssetId)
                        pendingOutcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .downscale, status: .applied,
                            detail: "Encoded \(res.outputWidth)×\(res.outputHeight) \(options.downscalePreset.format.label) (\(ByteFmt.string(res.outputBytes)), saved \(ByteFmt.string(res.savedBytes))). Original moved to Recently Deleted.",
                            bytesReclaimed: res.savedBytes
                        ))
                    } catch {
                        outcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: .downscale, status: .failed,
                            detail: "Kept original untouched: \(error.localizedDescription)"
                        ))
                    }
                    done += 1
                }

                if !verifiedOriginals.isEmpty {
                    progress(Double(done) / Double(total), "Moving \(verifiedOriginals.count) downscaled originals to Recently Deleted…")
                    do {
                        try deleteAssetsBatched(ids: verifiedOriginals)
                        outcomes.append(contentsOf: pendingOutcomes)
                    } catch {
                        for p in pendingOutcomes {
                            outcomes.append(ActionItemOutcome(
                                id: p.id, filename: p.filename,
                                action: .downscale, status: .failed,
                                detail: "Downscaled copy created, delete cancelled/failed: \(error.localizedDescription)"
                            ))
                        }
                    }
                }
            }

            // 5. Archive Videos (+ optional batched delete after SHA-256 verification)
            if !archiveActions.isEmpty, let archiveDir = options.archiveDirectory {
                var verifiedDeletes: [String] = []
                var pendingDeletes: [ActionItemOutcome] = []

                for act in archiveActions {
                    progress(Double(done) / Double(total), "Archiving \(act.item.filename)…")
                    do {
                        let (destURL, sha) = try archiveVideo(item: act.item, rootDir: archiveDir)
                        if act.decision == .archiveAndDelete {
                            verifiedDeletes.append(act.item.primaryAssetId)
                            pendingDeletes.append(ActionItemOutcome(
                                id: act.id, filename: act.item.filename,
                                action: .archiveAndDelete, status: .applied,
                                detail: "Verified archive SHA-256 \(sha.prefix(12))… & moved original to Recently Deleted.",
                                bytesReclaimed: act.estimatedBytesReclaimed,
                                sha256: sha, outputPath: destURL.path
                            ))
                        } else {
                            outcomes.append(ActionItemOutcome(
                                id: act.id, filename: act.item.filename,
                                action: .archiveOnly, status: .applied,
                                detail: "Archived & verified SHA-256 \(sha.prefix(12))… (kept in Photos).",
                                bytesReclaimed: 0,
                                sha256: sha, outputPath: destURL.path
                            ))
                        }
                    } catch {
                        outcomes.append(ActionItemOutcome(
                            id: act.id, filename: act.item.filename,
                            action: act.decision, status: .failed,
                            detail: "Archive failed (kept in Photos): \(error.localizedDescription)"
                        ))
                    }
                    done += 1
                }

                if !verifiedDeletes.isEmpty {
                    do {
                        try deleteAssetsBatched(ids: verifiedDeletes)
                        outcomes.append(contentsOf: pendingDeletes)
                    } catch {
                        for p in pendingDeletes {
                            outcomes.append(ActionItemOutcome(
                                id: p.id, filename: p.filename,
                                action: .archiveAndDelete, status: .failed,
                                detail: "Archived safely, delete cancelled/failed: \(error.localizedDescription)",
                                sha256: p.sha256, outputPath: p.outputPath
                            ))
                        }
                    }
                }
            }

            progress(1.0, "Completed \(outcomes.count) actions.")
            let receipt = ActionReceipt(dryRun: false, canary: options.canary, outcomes: outcomes)
            try? receiptStore.saveReceipt(receipt)
            return receipt
        }.value
    }

    // MARK: - Helpers

    private static func simulatedDetail(for act: PlannedAction, options: ActionExecutionOptions) -> String {
        switch act.decision {
        case .stripRaw:
            if act.item.rawPairKind == .stacked {
                return "Would extract verified JPEG, preserve metadata/albums, and move RAW+JPEG original to Recently Deleted."
            }
            return "Would\(options.syncMetadataOnSeparatePair ? " sync metadata to JPEG and" : "") move RAW asset to Recently Deleted."
        case .downscale:
            return "Would encode \(options.downscalePreset.summaryLabel), verify integrity, preserve EXIF/GPS/albums, and move original to Recently Deleted."
        case .delete:
            if act.item.category == .bursts {
                return "Would move \(act.targetBurstFrameIds.count) rejected burst frame(s) to Recently Deleted."
            }
            return "Would move asset to Apple Photos Recently Deleted (30-day recovery)."
        case .archiveAndDelete:
            return "Would export to archive, verify SHA-256, and move original to Recently Deleted."
        case .archiveOnly:
            return "Would export to archive and verify SHA-256 (keeping original in Photos)."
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

    private static func deleteAssetsBatched(ids: [String]) throws {
        let assets = fetchAssets(ids: ids).filter { $0.canPerform(.delete) }
        guard !assets.isEmpty else { return }
        try PHPhotoLibrary.shared().performChangesAndWait {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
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
        else { return }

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
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        let sema = DispatchSemaphore(value: 0)
        let box = ErrorBox()
        PHAssetResourceManager.default().writeData(for: resource, toFile: destURL, options: opts) { err in
            box.error = err
            sema.signal()
        }
        sema.wait()
        if let err = box.error { throw err }
    }

    private static func userAlbumsContaining(assetId: String) -> [PHAssetCollection] {
        var result: [PHAssetCollection] = []
        let allAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        for i in 0..<allAlbums.count {
            let col = allAlbums.object(at: i)
            let assets = PHAsset.fetchAssets(in: col, options: nil)
            for j in 0..<assets.count {
                if assets.object(at: j).localIdentifier == assetId {
                    result.append(col)
                    break
                }
            }
        }
        return result
    }

    private static func replaceStackedRawWithJpeg(item: MediaItem, backupDir: URL?, albumCache: [String: [PHAssetCollection]]) throws -> String {
        guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [item.primaryAssetId], options: nil).firstObject else {
            throw NSError(domain: "PhotoSweep", code: 3, userInfo: [NSLocalizedDescriptionKey: "Original asset not found."])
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
            throw NSError(domain: "PhotoSweep", code: 5, userInfo: [NSLocalizedDescriptionKey: "Extracted JPEG failed ImageIO integrity check."])
        }

        if let backupDir,
           let rawRes = resources.first(where: {
               ($0.type == .photo || $0.type == .alternatePhoto) &&
               PairingEngine.isRawUTI(PhotoKitHelpers.resourceUTI($0), filename: PhotoKitHelpers.resourceFilename($0))
           }) {
            let fm = FileManager.default
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let dest = PathValidator.collisionSafeDestination(in: backupDir, filename: PhotoKitHelpers.resourceFilename(rawRes))
            try exportResource(rawRes, to: dest)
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

    private static func replaceWithDownscaled(item: MediaItem, options: ActionExecutionOptions, albumCache: [String: [PHAssetCollection]]) throws -> DownscaleResult {
        guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [item.primaryAssetId], options: nil).firstObject else {
            throw NSError(domain: "PhotoSweep", code: 8, userInfo: [NSLocalizedDescriptionKey: "Original asset not found."])
        }
        let resources = PHAssetResource.assetResources(for: original)
        let preferred: PHAssetResource? = (options.allowEdited && item.hasUserAdjustments)
            ? (resources.first(where: { $0.type == .fullSizePhoto }) ?? resources.first(where: { $0.type == .photo }))
            : (resources.first(where: { $0.type == .photo }) ?? resources.first)
        guard let sourceRes = preferred else {
            throw NSError(domain: "PhotoSweep", code: 9, userInfo: [NSLocalizedDescriptionKey: "No source image resource found."])
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("photosweep_ds_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let srcFilename = PhotoKitHelpers.resourceFilename(sourceRes)
        let srcURL = tmpDir.appendingPathComponent(srcFilename)
        try exportResource(sourceRes, to: srcURL)

        let stem = (srcFilename as NSString).deletingPathExtension
        let outFilename = "\(stem).\(options.downscalePreset.format.fileExtension)"
        let outURL = tmpDir.appendingPathComponent(outFilename)

        let isRawSource = item.category == .standaloneRaw || PairingEngine.isRawUTI(PhotoKitHelpers.resourceUTI(sourceRes), filename: srcFilename)
        let result: DownscaleResult
        if isRawSource {
            let fallbackCG = renderAssetFallbackCGImage(
                original,
                maxLongEdge: options.downscalePreset.maxLongEdge,
                allowEdited: options.allowEdited && item.hasUserAdjustments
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

        if let backupDir = options.backupDirectory {
            let fm = FileManager.default
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let dest = PathValidator.collisionSafeDestination(in: backupDir, filename: srcFilename)
            try fm.copyItem(at: srcURL, to: dest)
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
        return result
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

    private static func archiveVideo(item: MediaItem, rootDir: URL) throws -> (URL, String) {
        guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [item.primaryAssetId], options: nil).firstObject else {
            throw NSError(domain: "PhotoSweep", code: 11, userInfo: [NSLocalizedDescriptionKey: "Video asset not found."])
        }
        let resources = PHAssetResource.assetResources(for: original)
        guard let vidRes = resources.first(where: { $0.type == .video }) ?? resources.first else {
            throw NSError(domain: "PhotoSweep", code: 12, userInfo: [NSLocalizedDescriptionKey: "Original video resource not found."])
        }

        let yearFolder = item.year.map(String.init) ?? "Unknown"
        let destDir = rootDir.appendingPathComponent(yearFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destURL = PathValidator.collisionSafeDestination(in: destDir, filename: PhotoKitHelpers.resourceFilename(vidRes))

        try exportResource(vidRes, to: destURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: destURL.path)
        let writtenBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard writtenBytes > 0 else {
            try? FileManager.default.removeItem(at: destURL)
            throw NSError(domain: "PhotoSweep", code: 13, userInfo: [NSLocalizedDescriptionKey: "Exported video file was empty."])
        }
        let expected = PhotoKitHelpers.resourceByteSize(vidRes)
        if expected > 0 && writtenBytes != expected {
            throw NSError(domain: "PhotoSweep", code: 14, userInfo: [NSLocalizedDescriptionKey: "Exported byte count (\(writtenBytes)) did not match expected (\(expected))."])
        }
        let sha = try PathValidator.sha256Hex(of: destURL)
        return (destURL, sha)
    }
}
