import Foundation
import PhotoSweepCore
@preconcurrency import Photos
import UniformTypeIdentifiers

enum PhotoKitHelpers {
    static func resourceByteSize(_ res: PHAssetResource) -> Int64 {
        if #available(macOS 27, *) {
            if let size = res.dataSize, size > 0 {
                return Int64(size)
            }
        }
        if let num = res.value(forKey: "fileSize") as? NSNumber {
            return max(Int64(0), num.int64Value)
        }
        return 0
    }

    static func resourceUTI(_ res: PHAssetResource) -> String {
        if #available(macOS 26, *) {
            return res.contentType.identifier
        }
        return res.uniformTypeIdentifier
    }

    static func resourceFilename(_ res: PHAssetResource) -> String {
        if #available(macOS 27, *) {
            if let name = res.filename, !name.isEmpty {
                return name
            }
        }
        return res.originalFilename
    }

    static func originalResourceChoiceString(_ asset: PHAsset) -> String {
        if #available(macOS 27, *) {
            return asset.originalResourceChoice == .raw ? "raw" : "compressed"
        }
        return "compressed"
    }

    static func hasUserAdjustments(_ asset: PHAsset) -> Bool {
        if #available(macOS 15, *) {
            return asset.adjustmentsState == .userAdjusted
        }
        return asset.hasAdjustments
    }

    static func baseFetchOptions(includeHidden: Bool) -> PHFetchOptions {
        let opts = PHFetchOptions()
        opts.includeHiddenAssets = includeHidden
        opts.includeAssetSourceTypes = .typeUserLibrary
        return opts
    }

    static func isSharedOrSynced(_ asset: PHAsset) -> Bool {
        let st = asset.sourceType
        if st.contains(.typeCloudShared) || st.contains(.typeiTunesSynced) {
            return true
        }
        return !st.isEmpty && st != .typeUserLibrary
    }

    static func extendedInfo(_ asset: PHAsset) -> (filename: String?, caption: String?, keywords: [String]) {
        if #available(macOS 27, *) {
            let ext = asset.extendedMetadata
            return (ext.originalFilename, ext.caption, ext.keywords)
        }
        return (nil, nil, [])
    }

    @available(macOS 27, *)
    static func assetRating(_ asset: PHAsset) -> PHAsset.Rating {
        asset.rating
    }
}

public enum PhotoKitScanner {
    public static func authorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    public static func requestAuthorization() async -> PHAuthorizationStatus {
        await withCheckedContinuation { cont in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                cont.resume(returning: status)
            }
        }
    }

    public static func scanLibrary(
        thresholds: ThresholdConfig,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> AuditSnapshot {
        let status = authorizationStatus()
        guard status == .authorized || status == .limited else {
            throw NSError(
                domain: "PhotoSweep.Auth",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Full Photos access is required to scan your library."]
            )
        }

        return await Task.detached(priority: .userInitiated) {
            // Step 1: Invert user albums & smart album ID sets
            progress(ScanProgress(phase: "Indexing albums", fraction: 0.05, detail: "Reading album memberships…"))
            var assetAlbums: [String: [AlbumRef]] = [:]
            let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            let albumCount = userAlbums.count
            for i in 0..<albumCount {
                autoreleasepool {
                    let col = userAlbums.object(at: i)
                    let ref = AlbumRef(id: col.localIdentifier, title: col.localizedTitle ?? "Untitled")
                    let fetchOpts = PHFetchOptions()
                    fetchOpts.includeHiddenAssets = true
                    let assets = PHAsset.fetchAssets(in: col, options: fetchOpts)
                    for j in 0..<assets.count {
                        let aid = assets.object(at: j).localIdentifier
                        assetAlbums[aid, default: []].append(ref)
                    }
                }
            }

            var screenRecIds: Set<String> = []
            if let col = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenRecordings, options: nil).firstObject {
                let assets = PHAsset.fetchAssets(in: col, options: nil)
                for i in 0..<assets.count {
                    screenRecIds.insert(assets.object(at: i).localIdentifier)
                }
            }

            // Collect native Apple Photos burst groups
            var nativeBurstIds: Set<String> = []
            var nativeBurstAssetIds: Set<String> = []
            if let col = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumBursts, options: nil).firstObject {
                let assets = PHAsset.fetchAssets(in: col, options: nil)
                for i in 0..<assets.count {
                    autoreleasepool {
                        let a = assets.object(at: i)
                        if let bid = a.burstIdentifier, !bid.isEmpty {
                            nativeBurstIds.insert(bid)
                        }
                    }
                }
            }

            // Step 2: Fetch smartAlbumRAW + all .image assets ONCE
            progress(ScanProgress(phase: "Scanning photos", fraction: 0.14, detail: "Building lightweight image index…"))
            var rawAssetMap: [String: PHAsset] = [:]
            if let rawCol = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil).firstObject {
                let opts = PhotoKitHelpers.baseFetchOptions(includeHidden: thresholds.includeHiddenAssets)
                let rawFetch = PHAsset.fetchAssets(in: rawCol, options: opts)
                for i in 0..<rawFetch.count {
                    autoreleasepool {
                        let a = rawFetch.object(at: i)
                        rawAssetMap[a.localIdentifier] = a
                    }
                }
            }

            let imageOpts = PhotoKitHelpers.baseFetchOptions(includeHidden: thresholds.includeHiddenAssets)
            imageOpts.includeAllBurstAssets = false
            if #available(macOS 27, *) {
                imageOpts.prefetchAssetExtendedMetadata = true
            }
            let allImages = PHAsset.fetchAssets(with: .image, options: imageOpts)
            let totalImages = allImages.count

            var nonRawIndex: [ImageIndexEntry] = []
            nonRawIndex.reserveCapacity(totalImages)
            var assetById: [String: PHAsset] = [:]
            var largePhotoCandidates: [PHAsset] = []
            var rapidFireCandidates: [(PHAsset, String)] = []

            let reportStep = max(1, totalImages / 40)
            for i in 0..<totalImages {
                autoreleasepool {
                    let asset = allImages.object(at: i)
                    let aid = asset.localIdentifier
                    if let bid = asset.burstIdentifier, !bid.isEmpty {
                        nativeBurstIds.insert(bid)
                    }
                    let extInfo = PhotoKitHelpers.extendedInfo(asset)
                    var fname = extInfo.filename ?? ""
                    var utiStr: String? = nil
                    if fname.isEmpty {
                        // macOS 14–26 fallback when extendedMetadata is unavailable
                        let resources = PHAssetResource.assetResources(for: asset)
                        if let best = resources.first(where: { $0.type == .photo }) ?? resources.first {
                            fname = PhotoKitHelpers.resourceFilename(best)
                            utiStr = PhotoKitHelpers.resourceUTI(best)
                        }
                    }
                    let extLower = (fname as NSString).pathExtension.lowercased()

                    if rawAssetMap[aid] != nil || PairingEngine.rawExtensions.contains(extLower) {
                        rawAssetMap[aid] = asset
                    } else {
                        let entry = ImageIndexEntry(
                            id: aid,
                            filename: fname,
                            uti: utiStr,
                            creationDate: asset.creationDate,
                            pixelWidth: asset.pixelWidth,
                            pixelHeight: asset.pixelHeight,
                            isFavorite: asset.isFavorite,
                            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                            hasUserAdjustments: PhotoKitHelpers.hasUserAdjustments(asset),
                            hasLocation: asset.location != nil,
                            caption: extInfo.caption,
                            keywords: extInfo.keywords,
                            albums: assetAlbums[aid] ?? []
                        )
                        nonRawIndex.append(entry)
                        assetById[aid] = asset

                        let mp = (Double(asset.pixelWidth) * Double(asset.pixelHeight)) / 1_000_000.0
                        let aspect = asset.pixelHeight > 0 ? Double(max(asset.pixelWidth, asset.pixelHeight)) / Double(min(asset.pixelWidth, asset.pixelHeight)) : 1.0
                        let isLargeCandidate =
                            thresholds.deepScanAllPhotos ||
                            PairingEngine.largeCandidateExtensions.contains(extLower) ||
                            mp >= 15.0 ||
                            aspect >= 2.3 ||
                            fname.isEmpty
                        if !entry.isScreenshot && isLargeCandidate {
                            largePhotoCandidates.append(asset)
                        }
                    }
                }
                if i % reportStep == 0 {
                    let frac = 0.14 + 0.24 * (Double(i) / Double(max(1, totalImages)))
                    progress(ScanProgress(phase: "Scanning photos", fraction: frac, detail: "Indexed \(i) / \(totalImages) images…"))
                }
            }

            // Step 3: Classify RAW assets (Stacked vs Unstacked candidates)
            let nasIndex = NASBackupIndex(rootPath: thresholds.nasPhotosPath)
            let nasAvailable = nasIndex.isAvailable
            let unraidIndex = UnraidIndex.load(from: thresholds.unraidIndexPath)

            func lookupUnraidRecord(nasURL: URL?, filename: String, creationDate: Date?, expectedBytes: Int64) -> UnraidFileRecord? {
                guard let unraidIndex, expectedBytes > 0 else { return nil }
                if let nasURL {
                    return unraidIndex.record(forNasPath: nasURL.path, nasRootPath: thresholds.nasPhotosPath, expectedBytes: expectedBytes)
                }
                if !nasAvailable {
                    return unraidIndex.find(filename: filename, creationDate: creationDate, expectedBytes: expectedBytes)
                }
                return nil
            }

            var items: [MediaItem] = []
            var stackedById: [String: MediaItem] = [:]
            var unstackedRawCandidates: [RawAssetCandidate] = []
            var unstackedRawAssets: [String: PHAsset] = [:]
            let allRawAssets = Array(rawAssetMap.values)
            let rawStep = max(1, allRawAssets.count / 30)

            progress(ScanProgress(phase: "Classifying RAW + JPEG", fraction: 0.39, detail: "Inspecting \(allRawAssets.count) RAW assets…"))
            for (idx, asset) in allRawAssets.enumerated() {
                autoreleasepool {
                    let aid = asset.localIdentifier
                    let resources = PHAssetResource.assetResources(for: asset)
                    var rawRes: PHAssetResource?
                    var compRes: PHAssetResource?
                    var renderedBytes: Int64 = 0

                    for res in resources {
                        let sz = PhotoKitHelpers.resourceByteSize(res)
                        let uti = PhotoKitHelpers.resourceUTI(res)
                        let fname = PhotoKitHelpers.resourceFilename(res)
                        switch res.type {
                        case .photo, .alternatePhoto:
                            if PairingEngine.isRawUTI(uti, filename: fname) {
                                if rawRes == nil || sz > PhotoKitHelpers.resourceByteSize(rawRes!) {
                                    rawRes = res
                                }
                            } else if PairingEngine.isCompressedPhotoUTI(uti, filename: fname) {
                                if compRes == nil || sz > PhotoKitHelpers.resourceByteSize(compRes!) {
                                    compRes = res
                                }
                            }
                        case .fullSizePhoto:
                            renderedBytes += sz
                        default:
                            break
                        }
                    }

                    guard let primaryRaw = rawRes else { return }
                    let rawName = PhotoKitHelpers.resourceFilename(primaryRaw)
                    let rawUTI = PhotoKitHelpers.resourceUTI(primaryRaw)
                    let rawBytes = PhotoKitHelpers.resourceByteSize(primaryRaw)
                    let extInfo = PhotoKitHelpers.extendedInfo(asset)
                    let albums = assetAlbums[aid] ?? []

                    if let comp = compRes {
                        let compName = PhotoKitHelpers.resourceFilename(comp)
                        let compUTI = PhotoKitHelpers.resourceUTI(comp)
                        let compBytes = PhotoKitHelpers.resourceByteSize(comp)
                        let nasURL = nasAvailable ? nasIndex.findBackup(filename: rawName, creationDate: asset.creationDate, expectedBytes: rawBytes) : nil
                        let aiRec = lookupUnraidRecord(nasURL: nasURL, filename: rawName, creationDate: asset.creationDate, expectedBytes: rawBytes)

                        let stackedItem = MediaItem(
                            id: aid,
                            category: .rawPlusJpeg,
                            primaryAssetId: aid,
                            filename: rawName,
                            companionFilename: compName,
                            uti: rawUTI,
                            companionUti: compUTI,
                            creationDate: asset.creationDate,
                            pixelWidth: asset.pixelWidth,
                            pixelHeight: asset.pixelHeight,
                            totalBytes: rawBytes + compBytes,
                            primaryBytes: rawBytes,
                            companionBytes: compBytes,
                            renderedBytes: renderedBytes,
                            rawPairKind: .stacked,
                            originalResourceChoice: PhotoKitHelpers.originalResourceChoiceString(asset),
                            isFavorite: asset.isFavorite,
                            isHidden: asset.isHidden,
                            hasUserAdjustments: PhotoKitHelpers.hasUserAdjustments(asset),
                            isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
                            isSpatial: asset.mediaSubtypes.contains(.spatialMedia),
                            isHDR: asset.mediaSubtypes.contains(.photoHDR),
                            isSharedOrSynced: PhotoKitHelpers.isSharedOrSynced(asset),
                            canDelete: asset.canPerform(.delete),
                            albums: albums,
                            caption: extInfo.caption,
                            keywords: extInfo.keywords,
                            hasLocation: asset.location != nil,
                            nasBackupPath: nasURL?.path,
                            nasBackupVerified: nasURL != nil,
                            nasSha256: aiRec?.sha256,
                            unraidQualityScore: aiRec?.qualityScore,
                            unraidNearDupGroupId: aiRec?.nearDupGroupId
                        )
                        items.append(stackedItem)
                        stackedById[aid] = stackedItem
                        rapidFireCandidates.append((asset, rawName))
                    } else {
                        let cand = RawAssetCandidate(
                            id: aid,
                            filename: rawName,
                            uti: rawUTI,
                            creationDate: asset.creationDate,
                            bytes: rawBytes,
                            pixelWidth: asset.pixelWidth,
                            pixelHeight: asset.pixelHeight,
                            isFavorite: asset.isFavorite,
                            isHidden: asset.isHidden,
                            hasUserAdjustments: PhotoKitHelpers.hasUserAdjustments(asset),
                            isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
                            hasLocation: asset.location != nil,
                            caption: extInfo.caption,
                            keywords: extInfo.keywords,
                            albums: albums,
                            canDelete: asset.canPerform(.delete)
                        )
                        unstackedRawCandidates.append(cand)
                        unstackedRawAssets[aid] = asset
                    }
                }
                if idx % rawStep == 0 {
                    let frac = 0.39 + 0.16 * (Double(idx) / Double(max(1, allRawAssets.count)))
                    progress(ScanProgress(phase: "Classifying RAW + JPEG", fraction: frac, detail: "Checked \(idx) / \(allRawAssets.count) RAWs…"))
                }
            }

            // Pair unstacked RAWs with non-RAW JPEG/HEIC partners
            let pairing = PairingEngine.pairUnstackedRawAssets(raws: unstackedRawCandidates, nonRawImages: nonRawIndex)
            var pairedJpegIds: Set<String> = []
            var rapidShots: [BurstShotInput] = []

            for match in pairing.pairs {
                autoreleasepool {
                    pairedJpegIds.insert(match.jpeg.id)
                    var compBytes: Int64 = 0
                    var compUTI = "public.jpeg"
                    var compName = match.jpeg.filename
                    if let jAsset = assetById[match.jpeg.id] {
                        let resources = PHAssetResource.assetResources(for: jAsset)
                        if let best = resources.first(where: { $0.type == .photo }) ?? resources.first {
                            compBytes = PhotoKitHelpers.resourceByteSize(best)
                            compUTI = PhotoKitHelpers.resourceUTI(best)
                            compName = PhotoKitHelpers.resourceFilename(best)
                        }
                    }
                    let nasURL = nasAvailable ? nasIndex.findBackup(filename: match.raw.filename, creationDate: match.raw.creationDate, expectedBytes: match.raw.bytes) : nil
                    let compNasURL = nasAvailable ? nasIndex.findBackup(filename: compName, creationDate: match.jpeg.creationDate, expectedBytes: compBytes) : nil
                    let aiRec = lookupUnraidRecord(nasURL: nasURL, filename: match.raw.filename, creationDate: match.raw.creationDate, expectedBytes: match.raw.bytes)
                    let totalBytes = match.raw.bytes + compBytes
                    items.append(MediaItem(
                        id: "pair:\(match.raw.id)",
                        category: .rawPlusJpeg,
                        primaryAssetId: match.raw.id,
                        companionAssetId: match.jpeg.id,
                        filename: match.raw.filename,
                        companionFilename: compName,
                        uti: match.raw.uti,
                        companionUti: compUTI,
                        creationDate: match.raw.creationDate,
                        pixelWidth: match.raw.pixelWidth,
                        pixelHeight: match.raw.pixelHeight,
                        totalBytes: totalBytes,
                        primaryBytes: match.raw.bytes,
                        companionBytes: compBytes,
                        rawPairKind: .separate,
                        matchReason: match.reason,
                        matchConfidence: match.confidence,
                        timeDeltaSec: match.timeDeltaSec,
                        metadataToSync: match.metadataToSync,
                        isFavorite: match.raw.isFavorite,
                        isHidden: match.raw.isHidden,
                        hasUserAdjustments: match.raw.hasUserAdjustments || match.jpeg.hasUserAdjustments,
                        isLivePhoto: match.raw.isLivePhoto,
                        isSharedOrSynced: assetById[match.raw.id].map(PhotoKitHelpers.isSharedOrSynced) ?? false,
                        canDelete: match.raw.canDelete,
                        albums: match.raw.albums,
                        caption: match.raw.caption,
                        keywords: match.raw.keywords,
                        hasLocation: match.raw.hasLocation,
                        nasBackupPath: nasURL?.path,
                        nasBackupVerified: nasURL != nil,
                        companionNasBackupPath: compNasURL?.path,
                        nasSha256: aiRec?.sha256,
                        unraidQualityScore: aiRec?.qualityScore,
                        unraidNearDupGroupId: aiRec?.nearDupGroupId
                    ))
                    rapidShots.append(BurstShotInput(
                        primaryAssetId: match.raw.id,
                        companionAssetId: match.jpeg.id,
                        filename: match.raw.filename,
                        companionFilename: compName,
                        uti: match.raw.uti,
                        creationDate: match.raw.creationDate,
                        totalBytes: totalBytes,
                        primaryBytes: match.raw.bytes,
                        pixelWidth: match.raw.pixelWidth,
                        pixelHeight: match.raw.pixelHeight,
                        isFavorite: match.raw.isFavorite || match.jpeg.isFavorite,
                        hasUserAdjustments: match.raw.hasUserAdjustments || match.jpeg.hasUserAdjustments,
                        canDelete: match.raw.canDelete,
                        albums: match.raw.albums,
                        nasBackupPath: nasURL?.path
                    ))
                }
            }

            // Standalone RAWs
            for raw in pairing.standalone {
                autoreleasepool {
                    let nasURL = nasAvailable ? nasIndex.findBackup(filename: raw.filename, creationDate: raw.creationDate, expectedBytes: raw.bytes) : nil
                    let aiRec = lookupUnraidRecord(nasURL: nasURL, filename: raw.filename, creationDate: raw.creationDate, expectedBytes: raw.bytes)
                    items.append(MediaItem(
                        id: raw.id,
                        category: .standaloneRaw,
                        primaryAssetId: raw.id,
                        filename: raw.filename,
                        uti: raw.uti,
                        creationDate: raw.creationDate,
                        pixelWidth: raw.pixelWidth,
                        pixelHeight: raw.pixelHeight,
                        totalBytes: raw.bytes,
                        primaryBytes: raw.bytes,
                        isFavorite: raw.isFavorite,
                        isHidden: raw.isHidden,
                        hasUserAdjustments: raw.hasUserAdjustments,
                        isLivePhoto: raw.isLivePhoto,
                        isSharedOrSynced: unstackedRawAssets[raw.id].map(PhotoKitHelpers.isSharedOrSynced) ?? false,
                        canDelete: raw.canDelete,
                        albums: raw.albums,
                        caption: raw.caption,
                        keywords: raw.keywords,
                        hasLocation: raw.hasLocation,
                        nasBackupPath: nasURL?.path,
                        nasBackupVerified: nasURL != nil,
                        nasSha256: aiRec?.sha256,
                        unraidQualityScore: aiRec?.qualityScore,
                        unraidNearDupGroupId: aiRec?.nearDupGroupId
                    ))
                    rapidShots.append(BurstShotInput(
                        primaryAssetId: raw.id,
                        filename: raw.filename,
                        uti: raw.uti,
                        creationDate: raw.creationDate,
                        totalBytes: raw.bytes,
                        primaryBytes: raw.bytes,
                        pixelWidth: raw.pixelWidth,
                        pixelHeight: raw.pixelHeight,
                        isFavorite: raw.isFavorite,
                        hasUserAdjustments: raw.hasUserAdjustments,
                        canDelete: raw.canDelete,
                        albums: raw.albums,
                        nasBackupPath: nasURL?.path
                    ))
                }
            }

            // Step 4: Hunt Native Apple Bursts & Camera Rapid-Fire Sequences
            progress(ScanProgress(phase: "Hunting bursts", fraction: 0.58, detail: "Expanding \(nativeBurstIds.count) native bursts & clustering rapid-fire shots…"))
            for bid in nativeBurstIds.sorted() {
                autoreleasepool {
                    let bOpts = PhotoKitHelpers.baseFetchOptions(includeHidden: thresholds.includeHiddenAssets)
                    bOpts.includeAllBurstAssets = true
                    let bAssets = PHAsset.fetchAssets(withBurstIdentifier: bid, options: bOpts)
                    var frames: [BurstFrame] = []
                    var mergedAlbums: [AlbumRef] = []
                    var seenAlb: Set<String> = []

                    for i in 0..<bAssets.count {
                        let a = bAssets.object(at: i)
                        let aid = a.localIdentifier
                        nativeBurstAssetIds.insert(aid)
                        let resources = PHAssetResource.assetResources(for: a)
                        let best = resources.first(where: { $0.type == .photo }) ?? resources.first
                        let bytes = best.map { PhotoKitHelpers.resourceByteSize($0) } ?? 0
                        let fname = best.map { PhotoKitHelpers.resourceFilename($0) } ?? "IMG.JPG"
                        let uti = best.map { PhotoKitHelpers.resourceUTI($0) } ?? "public.jpeg"
                        let nasURL = nasAvailable ? nasIndex.findBackup(filename: fname, creationDate: a.creationDate, expectedBytes: bytes) : nil
                        let aiRec = lookupUnraidRecord(nasURL: nasURL, filename: fname, creationDate: a.creationDate, expectedBytes: bytes)
                        let types = a.burstSelectionTypes

                        frames.append(BurstFrame(
                            id: aid,
                            filename: fname,
                            uti: uti,
                            creationDate: a.creationDate,
                            bytes: bytes,
                            pixelWidth: a.pixelWidth,
                            pixelHeight: a.pixelHeight,
                            isAutoPick: types.contains(.autoPick),
                            isUserPick: types.contains(.userPick),
                            isFavorite: a.isFavorite,
                            hasUserAdjustments: PhotoKitHelpers.hasUserAdjustments(a),
                            canDelete: a.canPerform(.delete),
                            nasBackupPath: nasURL?.path,
                            primaryBytes: bytes,
                            sharpnessScore: aiRec?.sharpness,
                            qualityScore: aiRec?.qualityScore,
                            facesCount: aiRec?.facesCount
                        ))
                        for alb in (assetAlbums[aid] ?? []) where !seenAlb.contains(alb.id) {
                            seenAlb.insert(alb.id)
                            mergedAlbums.append(alb)
                        }
                    }
                    if let burstItem = BurstEngine.buildNativeBurstItem(burstIdentifier: bid, frames: frames, albums: mergedAlbums) {
                        items.append(burstItem)
                    }
                }
            }

            // Build rapid-fire shots for non-native-burst stacked RAW+JPEG and unpaired non-RAWs
            for (asset, rawName) in rapidFireCandidates where !nativeBurstAssetIds.contains(asset.localIdentifier) {
                if let existing = stackedById[asset.localIdentifier] {
                    rapidShots.append(BurstShotInput(
                        primaryAssetId: asset.localIdentifier,
                        filename: rawName,
                        companionFilename: existing.companionFilename,
                        uti: existing.uti,
                        creationDate: existing.creationDate,
                        totalBytes: existing.totalBytes,
                        primaryBytes: existing.primaryBytes,
                        pixelWidth: existing.pixelWidth,
                        pixelHeight: existing.pixelHeight,
                        isFavorite: existing.isFavorite,
                        hasUserAdjustments: existing.hasUserAdjustments,
                        canDelete: existing.canDelete,
                        albums: existing.albums,
                        nasBackupPath: existing.nasBackupPath
                    ))
                }
            }
            for entry in nonRawIndex where !entry.isScreenshot && !pairedJpegIds.contains(entry.id) && !nativeBurstAssetIds.contains(entry.id) {
                rapidShots.append(BurstShotInput(
                    primaryAssetId: entry.id,
                    filename: entry.filename,
                    uti: entry.uti ?? "public.jpeg",
                    creationDate: entry.creationDate,
                    totalBytes: 0, // populated lazily only if part of a detected cluster
                    pixelWidth: entry.pixelWidth,
                    pixelHeight: entry.pixelHeight,
                    isFavorite: entry.isFavorite,
                    hasUserAdjustments: entry.hasUserAdjustments,
                    canDelete: assetById[entry.id]?.canPerform(.delete) ?? true,
                    albums: entry.albums
                ))
            }

            let rawRapidClusters = BurstEngine.detectRapidFireSequences(
                shots: rapidShots,
                maxGapSec: thresholds.burstMaxGapSec,
                minFrames: thresholds.burstMinFrames
            )
            for var cluster in rawRapidClusters {
                autoreleasepool {
                    var updatedFrames: [BurstFrame] = []
                    for f in cluster.burstFrames {
                        var bytes = f.bytes
                        var fname = f.filename
                        var uti = f.uti
                        if bytes == 0, let asset = assetById[f.id] {
                            let resources = PHAssetResource.assetResources(for: asset)
                            if let best = resources.first(where: { $0.type == .photo }) ?? resources.first {
                                bytes = PhotoKitHelpers.resourceByteSize(best)
                                fname = PhotoKitHelpers.resourceFilename(best)
                                uti = PhotoKitHelpers.resourceUTI(best)
                            }
                        }
                        let lookupBytes: Int64 = (f.primaryBytes ?? 0) > 0 ? f.primaryBytes! : bytes
                        let resolvedPrimaryBytes: Int64? = (f.primaryBytes ?? 0) > 0 ? f.primaryBytes : (bytes > 0 ? bytes : nil)
                        let nasURL = f.nasBackupPath.map { URL(fileURLWithPath: $0) }
                            ?? (nasAvailable ? nasIndex.findBackup(filename: fname, creationDate: f.creationDate, expectedBytes: lookupBytes) : nil)
                        let aiRec = lookupUnraidRecord(nasURL: nasURL, filename: fname, creationDate: f.creationDate, expectedBytes: lookupBytes)
                        updatedFrames.append(BurstFrame(
                            id: f.id,
                            companionAssetId: f.companionAssetId,
                            filename: fname,
                            companionFilename: f.companionFilename,
                            uti: uti,
                            creationDate: f.creationDate,
                            bytes: bytes,
                            pixelWidth: f.pixelWidth,
                            pixelHeight: f.pixelHeight,
                            isAutoPick: f.isAutoPick,
                            isUserPick: f.isUserPick,
                            isSuggestedKeep: f.isSuggestedKeep,
                            isFavorite: f.isFavorite,
                            hasUserAdjustments: f.hasUserAdjustments,
                            canDelete: f.canDelete,
                            nasBackupPath: nasURL?.path,
                            primaryBytes: resolvedPrimaryBytes,
                            sharpnessScore: aiRec?.sharpness,
                            qualityScore: aiRec?.qualityScore,
                            facesCount: aiRec?.facesCount
                        ))
                    }
                    let rankedFrames = BurstEngine.recomputeRapidFireKeepers(frames: updatedFrames)
                    let cover = rankedFrames.first(where: \.isSuggestedKeep) ?? rankedFrames[0]
                    let totalBytes = rankedFrames.reduce(Int64(0)) { $0 + $1.bytes }
                    let nasCount = rankedFrames.filter { $0.nasBackupPath != nil }.count
                    cluster.burstFrames = rankedFrames
                    let refreshed = MediaItem(
                        id: cluster.id,
                        category: .bursts,
                        primaryAssetId: cover.id,
                        filename: cluster.filename,
                        fileExtension: cluster.fileExtension,
                        uti: cluster.uti,
                        creationDate: cluster.creationDate,
                        pixelWidth: cover.pixelWidth,
                        pixelHeight: cover.pixelHeight,
                        totalBytes: totalBytes,
                        primaryBytes: totalBytes,
                        burstKind: cluster.burstKind,
                        burstFrames: rankedFrames,
                        burstSpanSec: cluster.burstSpanSec,
                        isFavorite: cluster.isFavorite,
                        hasUserAdjustments: cluster.hasUserAdjustments,
                        canDelete: cluster.canDelete,
                        albums: cluster.albums,
                        nasBackupPath: rankedFrames.first(where: { $0.nasBackupPath != nil })?.nasBackupPath,
                        nasBackupVerified: nasCount == rankedFrames.count && nasCount > 0
                    )
                    items.append(refreshed)
                }
            }

            // Step 5: Measure Large Downscalable Photos (cache >= 10 MB or >= 24 MP && >= 8 MB)
            progress(ScanProgress(phase: "Measuring large photos", fraction: 0.70, detail: "Checking \(largePhotoCandidates.count) large photo candidates…"))
            let siblingIndex = PairingEngine.SiblingIndex(entries: nonRawIndex)
            let lpStep = max(1, largePhotoCandidates.count / 25)
            for (idx, asset) in largePhotoCandidates.enumerated() {
                autoreleasepool {
                    let aid = asset.localIdentifier
                    let resources = PHAssetResource.assetResources(for: asset)
                    guard let primary = resources.first(where: { $0.type == .photo }) ?? resources.first else { return }
                    let bytes = PhotoKitHelpers.resourceByteSize(primary)
                    let fname = PhotoKitHelpers.resourceFilename(primary)
                    let uti = PhotoKitHelpers.resourceUTI(primary)
                    if PairingEngine.isRawUTI(uti, filename: fname) { return }

                    let renderedBytes = resources
                        .filter { $0.type == .fullSizePhoto }
                        .reduce(Int64(0)) { $0 + PhotoKitHelpers.resourceByteSize($1) }

                    guard PairingEngine.isLargeDownscalablePhoto(
                        bytes: bytes,
                        pixelWidth: asset.pixelWidth,
                        pixelHeight: asset.pixelHeight,
                        isRaw: false,
                        minMB: ThresholdConfig.cacheMinLargePhotoMB,
                        minMP: thresholds.minLargePhotoMP,
                        minMBWithMP: thresholds.minLargePhotoWithMPMB
                    ) else { return }

                    let extInfo = PhotoKitHelpers.extendedInfo(asset)
                    let nasURL = nasAvailable ? nasIndex.findBackup(filename: fname, creationDate: asset.creationDate, expectedBytes: bytes) : nil
                    let aiRec = lookupUnraidRecord(nasURL: nasURL, filename: fname, creationDate: asset.creationDate, expectedBytes: bytes)

                    // Locate same-stem / derived-export sibling versions within ±120s (±5s for derived)
                    let sibMatches = siblingIndex.matches(forId: aid, filename: fname, creationDate: asset.creationDate)
                    var siblings: [SiblingAssetRef] = []
                    for (entry, reason) in sibMatches {
                        var sibBytes: Int64 = 0
                        var sibName = entry.filename
                        var sibUTI = entry.uti ?? "public.jpeg"
                        if let sibAsset = assetById[entry.id] {
                            let sRes = PHAssetResource.assetResources(for: sibAsset)
                            if let sBest = sRes.first(where: { $0.type == .photo }) ?? sRes.first {
                                sibBytes = PhotoKitHelpers.resourceByteSize(sBest)
                                sibName = PhotoKitHelpers.resourceFilename(sBest)
                                sibUTI = PhotoKitHelpers.resourceUTI(sBest)
                            }
                        }
                        let sibNas = nasAvailable ? nasIndex.findBackup(filename: sibName, creationDate: entry.creationDate, expectedBytes: sibBytes) : nil
                        siblings.append(SiblingAssetRef(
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
                    siblings.sort { a, b in
                        let aComp = PairingEngine.isCompressedPhotoUTI(a.uti, filename: a.filename)
                        let bComp = PairingEngine.isCompressedPhotoUTI(b.uti, filename: b.filename)
                        if aComp != bComp { return aComp }
                        return a.bytes < b.bytes
                    }

                    items.append(MediaItem(
                        id: aid,
                        category: .largePhotos,
                        primaryAssetId: aid,
                        filename: fname,
                        uti: uti,
                        creationDate: asset.creationDate,
                        pixelWidth: asset.pixelWidth,
                        pixelHeight: asset.pixelHeight,
                        totalBytes: bytes + renderedBytes,
                        primaryBytes: bytes,
                        renderedBytes: renderedBytes,
                        isFavorite: asset.isFavorite,
                        isHidden: asset.isHidden,
                        hasUserAdjustments: PhotoKitHelpers.hasUserAdjustments(asset),
                        isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
                        isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                        isSpatial: asset.mediaSubtypes.contains(.spatialMedia),
                        isHDR: asset.mediaSubtypes.contains(.photoHDR),
                        isSharedOrSynced: PhotoKitHelpers.isSharedOrSynced(asset),
                        canDelete: asset.canPerform(.delete),
                        albums: assetAlbums[aid] ?? [],
                        caption: extInfo.caption,
                        keywords: extInfo.keywords,
                        hasLocation: asset.location != nil,
                        nasBackupPath: nasURL?.path,
                        nasBackupVerified: nasURL != nil,
                        nasSha256: aiRec?.sha256,
                        unraidQualityScore: aiRec?.qualityScore,
                        unraidNearDupGroupId: aiRec?.nearDupGroupId,
                        siblingVersions: siblings.isEmpty ? nil : siblings
                    ))
                }
                if idx % lpStep == 0 {
                    let frac = 0.70 + 0.14 * (Double(idx) / Double(max(1, largePhotoCandidates.count)))
                    progress(ScanProgress(phase: "Measuring large photos", fraction: frac, detail: "Measured \(idx) / \(largePhotoCandidates.count) photos…"))
                }
            }

            // Step 6: Measure Huge Videos (cache >= 50 MB)
            progress(ScanProgress(phase: "Measuring videos", fraction: 0.85, detail: "Scanning video library…"))
            let vidOpts = PhotoKitHelpers.baseFetchOptions(includeHidden: thresholds.includeHiddenAssets)
            let allVideos = PHAsset.fetchAssets(with: .video, options: vidOpts)
            let totalVideos = allVideos.count
            let vStep = max(1, totalVideos / 25)
            var videoItems: [MediaItem] = []

            for i in 0..<totalVideos {
                autoreleasepool {
                    let asset = allVideos.object(at: i)
                    let aid = asset.localIdentifier
                    let resources = PHAssetResource.assetResources(for: asset)
                    var origBytes: Int64 = 0
                    var renderedBytes: Int64 = 0
                    var primaryRes: PHAssetResource?
                    for res in resources {
                        let sz = PhotoKitHelpers.resourceByteSize(res)
                        if res.type == .video {
                            origBytes += sz
                            if primaryRes == nil || sz > PhotoKitHelpers.resourceByteSize(primaryRes!) {
                                primaryRes = res
                            }
                        } else if res.type == .fullSizeVideo {
                            renderedBytes += sz
                        }
                    }
                    let totalBytes = origBytes + renderedBytes
                    guard totalBytes >= Int64(ThresholdConfig.cacheMinVideoMB) * 1_000_000 else { return }

                    let fname = primaryRes.map { PhotoKitHelpers.resourceFilename($0) } ?? "VIDEO.MOV"
                    let uti = primaryRes.map { PhotoKitHelpers.resourceUTI($0) } ?? "com.apple.quicktime-movie"
                    let dur = max(0, asset.duration)
                    let bitrate = dur > 0.1 ? (Double(origBytes) * 8.0) / dur / 1_000_000.0 : 0
                    let subtypes = asset.mediaSubtypes
                    let nasURL = nasAvailable ? nasIndex.findBackup(filename: fname, creationDate: asset.creationDate, expectedBytes: origBytes) : nil
                    let aiRec = lookupUnraidRecord(nasURL: nasURL, filename: fname, creationDate: asset.creationDate, expectedBytes: origBytes)

                    videoItems.append(MediaItem(
                        id: aid,
                        category: .hugeVideos,
                        primaryAssetId: aid,
                        filename: fname,
                        uti: uti,
                        creationDate: asset.creationDate,
                        pixelWidth: asset.pixelWidth,
                        pixelHeight: asset.pixelHeight,
                        totalBytes: totalBytes,
                        primaryBytes: origBytes,
                        renderedBytes: renderedBytes,
                        durationSec: dur,
                        bitrateMbps: bitrate,
                        isFavorite: asset.isFavorite,
                        isHidden: asset.isHidden,
                        hasUserAdjustments: PhotoKitHelpers.hasUserAdjustments(asset),
                        isSlomo: subtypes.contains(.videoHighFrameRate),
                        isTimelapse: subtypes.contains(.videoTimelapse),
                        isCinematic: subtypes.contains(.videoCinematic),
                        isScreenRecording: screenRecIds.contains(aid),
                        isHighBitrate: bitrate >= 80.0,
                        isSpatial: subtypes.contains(.spatialMedia),
                        isHDR: false,
                        isSharedOrSynced: PhotoKitHelpers.isSharedOrSynced(asset),
                        canDelete: asset.canPerform(.delete),
                        duplicateGroupId: aiRec?.exactDupGroupId,
                        albums: assetAlbums[aid] ?? [],
                        hasLocation: asset.location != nil,
                        nasBackupPath: nasURL?.path,
                        nasBackupVerified: nasURL != nil,
                        nasSha256: aiRec?.sha256
                    ))
                }
                if i % vStep == 0 {
                    let frac = 0.85 + 0.13 * (Double(i) / Double(max(1, totalVideos)))
                    progress(ScanProgress(phase: "Measuring videos", fraction: frac, detail: "Checked \(i) / \(totalVideos) videos…"))
                }
            }

            let groupedVideos = PairingEngine.groupDuplicateVideos(videoItems)
            items.append(contentsOf: groupedVideos)

            progress(ScanProgress(phase: "Complete", fraction: 1.0, detail: "Found \(items.count) review items across \(totalImages + totalVideos) assets."))
            let stats = AuditSnapshot.computeStats(
                items: items,
                totalImages: totalImages,
                totalVideos: totalVideos,
                nasAvailable: nasAvailable
            )
            return AuditSnapshot(scannedAt: Date(), thresholds: thresholds, items: items, stats: stats)
        }.value
    }
}
