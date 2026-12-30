import AVKit
import PhotoSweepCore
import SwiftUI

struct LoupeCullView: View {
    @ObservedObject var vm: AppViewModel

    @State private var player: AVPlayer?
    @State private var videoInCloud: Bool = false
    @State private var forceVideoStream: Bool = false
    @State private var sharedPanOffset: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            if let item = vm.selectedItem {
                // Top Loupe Header
                HStack(spacing: 10) {
                    Button {
                        vm.viewMode = .grid
                    } label: {
                        Label("Grid", systemImage: "square.grid.2x2")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Text(item.filename)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Darkroom.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.filename)

                    let list = vm.filteredItems
                    if let idx = list.firstIndex(where: { $0.id == item.id }) {
                        Text("\(idx + 1) / \(list.count)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Darkroom.textTertiary)
                    }

                    if item.nasBackupVerified {
                        PillBadge(
                            text: item.allResourcesNasVerified ? "NAS Match" : "RAW on NAS",
                            color: item.allResourcesNasVerified ? Darkroom.nas : Darkroom.warning,
                            icon: "externaldrive.fill"
                        )
                    }
                    if let conf = item.matchConfidence {
                        PillBadge(text: item.matchReasonLabel ?? conf.label, color: conf == .high ? Darkroom.keep : Darkroom.warning)
                    }

                    Spacer()

                    if vm.activeCompareSibling != nil {
                        Button("Exit Compare") {
                            vm.clearSiblingCompare()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    } else if item.category != .rawPlusJpeg, let firstSib = vm.siblings(for: item).first {
                        Button("Compare w/ \(firstSib.fileExtension)") {
                            vm.openSiblingCompare(firstSib)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    if vm.zoom100 && sharedPanOffset != .zero {
                        Button("Reset Pan") {
                            sharedPanOffset = .zero
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    if item.category != .hugeVideos {
                        Picker("", selection: $vm.zoom100) {
                            Text("Fit").tag(false)
                            Text("100%").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 96)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Darkroom.sidebar.opacity(0.75))

                Divider().overlay(Darkroom.border)

                // Main Comparison / Playback / Burst Stage
                Group {
                    if let sibling = vm.activeCompareSibling {
                        siblingCompareStage(item, sibling: sibling)
                    } else {
                        switch item.category {
                        case .rawPlusJpeg where item.rawPairKind == .separate:
                            separatePairStage(item)
                        case .hugeVideos:
                            videoStage(item)
                        case .bursts:
                            burstStage(item)
                        default:
                            singleAssetStage(item)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.85))
                .onChange(of: vm.selectedItemId) { _, _ in
                    sharedPanOffset = .zero
                }
                .onChange(of: vm.zoom100) { _, zoomed in
                    if !zoomed { sharedPanOffset = .zero }
                }

                Divider().overlay(Darkroom.border)

                // Filmstrip (for Bursts shows all frames; otherwise lazy full list with auto-scroll)
                if item.category == .bursts {
                    burstFramesStrip(item)
                } else {
                    itemsFilmstrip
                }

                Divider().overlay(Darkroom.border)

                // Single Unified Cull Control Bar
                if item.category == .bursts {
                    burstControlBar(item)
                } else {
                    cullControlBar(item)
                }
            } else {
                Text("Select an item to inspect")
                    .foregroundStyle(Darkroom.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Darkroom.canvas)
    }

    // MARK: - Stages

    private func separatePairStage(_ item: MediaItem) -> some View {
        let dec = vm.effectiveDecision(for: item)
        let leftBadge: (String, Color) = {
            switch dec {
            case .keep: return ("KEEP · \(ByteFmt.compact(item.primaryBytes))", Darkroom.keep)
            case .delete: return ("WILL DEL · \(ByteFmt.compact(item.primaryBytes))", Darkroom.delete)
            case .archiveAndDelete: return ("MOVE+DEL · \(ByteFmt.compact(item.primaryBytes))", Darkroom.moveAndDelete)
            case .stripRaw: return ("RAW DROP · \(ByteFmt.compact(item.primaryBytes))", Darkroom.stripRaw)
            default: return ("RAW · \(ByteFmt.compact(item.primaryBytes))", Darkroom.warning)
            }
        }()
        let rightBadge: (String, Color) = {
            switch dec {
            case .delete: return ("WILL DEL · \(ByteFmt.compact(item.companionBytes))", Darkroom.delete)
            case .archiveAndDelete: return ("MOVE+DEL · \(ByteFmt.compact(item.companionBytes))", Darkroom.moveAndDelete)
            default: return ("KEEP · \(ByteFmt.compact(item.companionBytes))", Darkroom.keep)
            }
        }()

        return HStack(spacing: 10) {
            VStack(spacing: 6) {
                HStack {
                    PillBadge(text: leftBadge.0, color: leftBadge.1, filled: true)
                    Text(item.filename)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Darkroom.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                ZoomablePhotoPane(
                    assetId: item.primaryAssetId,
                    seed: item.primaryAssetId,
                    nasFallbackPath: item.nasBackupPath,
                    demoMode: vm.demoMode,
                    zoomed: vm.zoom100,
                    panOffset: $sharedPanOffset
                )
                .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(leftBadge.1.opacity(0.45), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            VStack(spacing: 6) {
                HStack {
                    PillBadge(text: rightBadge.0, color: rightBadge.1, filled: true)
                    Text(item.companionFilename ?? "JPEG")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Darkroom.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                ZoomablePhotoPane(
                    assetId: item.companionAssetId ?? item.primaryAssetId,
                    seed: item.primaryAssetId,
                    nasFallbackPath: item.companionNasBackupPath,
                    demoMode: vm.demoMode,
                    zoomed: vm.zoom100,
                    panOffset: $sharedPanOffset
                )
                .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(rightBadge.1.opacity(0.45), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(14)
    }

    private func siblingCompareStage(_ item: MediaItem, sibling: SiblingAssetRef) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "square.on.square")
                    .font(.system(size: 11))
                    .foregroundStyle(Darkroom.warning)
                Text(PairingEngine.siblingComparisonNote(primary: item, sibling: sibling))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Darkroom.textSecondary)
                Spacer()
                if sibling.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.pink)
                }
                if sibling.hasUserAdjustments {
                    PillBadge(text: "Sibling Edited", color: Darkroom.warning)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.warning.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Darkroom.warning.opacity(0.28), lineWidth: 0.75))

            HStack(spacing: 10) {
                VStack(spacing: 6) {
                    HStack {
                        PillBadge(
                            text: "\(item.fileExtension) · \(ByteFmt.compact(item.primaryBytes)) · \(String(format: "%.1f", item.megapixels)) MP",
                            color: Darkroom.downscale,
                            filled: true
                        )
                        Text(item.filename)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Darkroom.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                    }
                    ZoomablePhotoPane(
                        assetId: item.primaryAssetId,
                        seed: item.id,
                        // Never silently substitute an unedited NAS original for an edited Photos asset in compare.
                        nasFallbackPath: item.hasUserAdjustments ? nil : item.nasBackupPath,
                        demoMode: vm.demoMode,
                        zoomed: vm.zoom100,
                        panOffset: $sharedPanOffset
                    )
                    .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.downscale.opacity(0.45), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                VStack(spacing: 6) {
                    HStack {
                        PillBadge(
                            text: "SIBLING \(sibling.fileExtension) · \(ByteFmt.compact(sibling.bytes)) · \(String(format: "%.1f", sibling.megapixels)) MP",
                            color: Darkroom.keep,
                            filled: true
                        )
                        Text(sibling.filename)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Darkroom.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                    }
                    ZoomablePhotoPane(
                        assetId: sibling.id,
                        seed: sibling.id,
                        // Never silently substitute an unedited NAS original for an edited Photos asset in compare.
                        nasFallbackPath: sibling.hasUserAdjustments ? nil : sibling.nasBackupPath,
                        demoMode: vm.demoMode,
                        zoomed: vm.zoom100,
                        panOffset: $sharedPanOffset
                    )
                    .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.keep.opacity(0.45), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(14)
    }

    private func singleAssetStage(_ item: MediaItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            ZoomablePhotoPane(
                assetId: item.primaryAssetId,
                seed: item.id,
                nasFallbackPath: item.nasBackupPath,
                demoMode: vm.demoMode,
                zoomed: vm.zoom100,
                panOffset: $sharedPanOffset
            )
            .padding(14)

            HStack(spacing: 8) {
                Text(ByteFmt.compact(item.totalBytes))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(Darkroom.textPrimary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Darkroom.textTertiary)
                if item.category == .rawPlusJpeg {
                    Text("\(ByteFmt.compact(item.companionBytes)) JPEG")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(Darkroom.stripRaw)
                } else {
                    Text("~\(ByteFmt.compact(vm.downscalePreset.estimatedOutputBytes(for: item))) \(vm.downscalePreset.format.label)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(item.category == .standaloneRaw ? Darkroom.rawOnly : Darkroom.downscale)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.78)))
            .overlay(Capsule().strokeBorder(Darkroom.borderStrong, lineWidth: 0.75))
            .padding(24)
        }
    }

    private func videoStage(_ item: MediaItem) -> some View {
        ZStack {
            if let player {
                NativeVideoPlayerView(player: player)
                    .padding(12)
            } else {
                AsyncAssetThumbnail(
                    assetId: item.primaryAssetId,
                    seed: item.id,
                    nasFallbackPath: item.nasBackupPath,
                    targetSize: CGSize(width: 1000, height: 600),
                    demoMode: vm.demoMode,
                    contentMode: .fit
                )
                .padding(14)
                .overlay {
                    VStack(spacing: 8) {
                        Image(systemName: videoInCloud ? "icloud.and.arrow.down" : "play.circle.fill")
                            .font(.system(size: 46))
                            .foregroundStyle(.white.opacity(0.88))
                        if vm.demoMode {
                            Text("\(item.resolutionLabel) · \(ByteFmt.duration(item.durationSec)) · \(Int(item.bitrateMbps.rounded())) Mbps (Demo Preview)")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.black.opacity(0.72)))
                                .foregroundStyle(.white)
                        } else if videoInCloud && !forceVideoStream {
                            Button("Stream Preview from iCloud") {
                                forceVideoStream = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Darkroom.stage)
                        }
                    }
                }
            }
        }
        .onChange(of: item.primaryAssetId) { _, _ in
            player?.pause()
            player = nil
            vm.isPlayingVideo = false
            videoInCloud = false
            forceVideoStream = false
        }
        .task(id: "\(item.primaryAssetId)_\(forceVideoStream)") {
            player?.pause()
            player = nil
            vm.isPlayingVideo = false
            videoInCloud = false
            if vm.demoMode { return }
            let res = await ThumbnailService.shared.loadAVAsset(
                assetId: item.primaryAssetId,
                nasFallbackPath: item.nasBackupPath,
                demoMode: false,
                allowNetwork: forceVideoStream
            )
            if !Task.isCancelled {
                if let av = res.asset {
                    self.player = AVPlayer(playerItem: AVPlayerItem(asset: av))
                } else {
                    self.videoInCloud = res.isInCloud
                }
            }
        }
        .onChange(of: vm.videoPlayToggleTick) { _, _ in
            guard let player else { return }
            if player.rate > 0 {
                player.pause()
                vm.isPlayingVideo = false
            } else {
                player.play()
                vm.isPlayingVideo = true
            }
        }
        .onDisappear {
            player?.pause()
            vm.isPlayingVideo = false
        }
    }

    private func burstStage(_ item: MediaItem) -> some View {
        let frames = item.burstFrames
        let activeIdx = frames.firstIndex(where: { $0.id == vm.selectedBurstFrameId }) ?? 0
        let activeFrame = frames.isEmpty ? nil : frames[activeIdx]
        let keepers = vm.effectiveKeeperIds(for: item)
        let burstDec = vm.effectiveDecision(for: item)
        let isKeeper = activeFrame.map { keepers.contains($0.id) } ?? false
        let isConfirmed = vm.burstKeeperIds[item.id] != nil

        return ZStack(alignment: .topLeading) {
            if let f = activeFrame {
                ZoomablePhotoPane(
                    assetId: f.id,
                    seed: f.id,
                    nasFallbackPath: f.nasBackupPath,
                    demoMode: vm.demoMode,
                    frameOffset: activeIdx - (frames.count / 2),
                    zoomed: vm.zoom100,
                    panOffset: $sharedPanOffset
                )
                .padding(14)

                HStack(spacing: 6) {
                    PillBadge(text: "FRAME \(activeIdx + 1) / \(frames.count)", color: Darkroom.textPrimary, filled: false)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                    PillBadge(text: ByteFmt.compact(f.bytes), color: Darkroom.stage)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                    if f.isUserPick {
                        PillBadge(text: "USER PICK", color: Darkroom.keep, filled: true)
                    } else if f.isAutoPick {
                        PillBadge(text: "AUTO PICK", color: Darkroom.stripRaw, filled: true)
                    } else if item.burstKind == .cameraRapidFire && f.isSuggestedKeep && !isConfirmed {
                        PillBadge(text: "SUGGESTED", color: Darkroom.warning, filled: false)
                            .background(Capsule().fill(Color.black.opacity(0.75)))
                    }
                    if f.isFavorite {
                        PillBadge(text: "FAV", color: .pink, filled: true)
                    }
                    if let q = f.qualityScore {
                        PillBadge(text: "A4000 · \(Int(q.rounded()))", color: Darkroom.nas)
                            .background(Capsule().fill(Color.black.opacity(0.75)))
                    }
                    if burstDec == .keepBestDeleteRest {
                        PillBadge(text: isKeeper ? "KEEP" : "WILL DEL", color: isKeeper ? Darkroom.keep : Darkroom.delete, filled: true)
                    } else if burstDec != .undecided {
                        PillBadge(text: burstDec.shortLabel, color: Darkroom.color(for: burstDec), filled: true)
                    }
                    Spacer()
                    Button {
                        vm.toggleBurstKeeper(burstId: item.id, frameId: f.id)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isKeeper ? "star.fill" : "star")
                                .font(.system(size: 10.5))
                            Text(isKeeper ? (isConfirmed ? "Keeper" : "Suggested Keeper") : "Mark Keeper")
                                .font(.system(size: 11, weight: .semibold))
                            KeyCap(text: "T", subtle: true)
                        }
                        .foregroundStyle(isKeeper ? Color.black.opacity(0.92) : Darkroom.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(isKeeper ? Darkroom.keep : Color.black.opacity(0.72)))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isKeeper ? Color.clear : Darkroom.borderStrong, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
        }
    }

    private func burstFramesStrip(_ item: MediaItem) -> some View {
        let keepers = vm.effectiveKeeperIds(for: item)
        let burstDec = vm.effectiveDecision(for: item)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(item.burstFrames.enumerated()), id: \.element.id) { idx, frame in
                        let isSelected = (vm.selectedBurstFrameId ?? item.burstFrames.first?.id) == frame.id
                        let isKeeper = keepers.contains(frame.id)
                        let willDeleteFrame = (burstDec == .delete || burstDec == .archiveAndDelete) || (burstDec == .keepBestDeleteRest && !isKeeper)
                        let borderColor: Color = {
                            if willDeleteFrame { return burstDec == .archiveAndDelete ? Darkroom.moveAndDelete : Darkroom.delete }
                            if burstDec == .keep || (burstDec == .keepBestDeleteRest && isKeeper) { return Darkroom.keep }
                            if isSelected { return Darkroom.textPrimary }
                            if isKeeper { return Darkroom.keep.opacity(0.65) }
                            return Darkroom.border
                        }()

                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                AsyncAssetThumbnail(
                                    assetId: frame.id,
                                    seed: frame.id,
                                    nasFallbackPath: frame.nasBackupPath,
                                    targetSize: CGSize(width: 180, height: 120),
                                    demoMode: vm.demoMode,
                                    frameOffset: idx - (item.burstFrames.count / 2)
                                )
                                .frame(width: 108, height: 70)
                                .opacity(willDeleteFrame ? 0.50 : 1.0)
                                .clipShape(RoundedRectangle(cornerRadius: 6))

                                HStack(spacing: 2) {
                                    Button {
                                        vm.toggleBurstKeeper(burstId: item.id, frameId: frame.id)
                                    } label: {
                                        Image(systemName: isKeeper ? "star.fill" : "star")
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(isKeeper ? .black : .white)
                                            .padding(3)
                                            .background(Circle().fill(isKeeper ? Darkroom.keep : Color.black.opacity(0.6)))
                                    }
                                    .buttonStyle(.plain)
                                    if frame.isFavorite {
                                        Image(systemName: "heart.fill")
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(.white)
                                            .padding(3)
                                            .background(Circle().fill(.pink))
                                    }
                                }
                                .padding(4)
                            }
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(borderColor, lineWidth: isSelected ? 2.5 : 1.5))

                            HStack(spacing: 4) {
                                Text("#\(idx + 1)")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Darkroom.textSecondary)
                                if willDeleteFrame {
                                    Text(burstDec == .archiveAndDelete ? "MOVE" : "DEL")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(burstDec == .archiveAndDelete ? Darkroom.moveAndDelete : Darkroom.delete)
                                } else if isKeeper {
                                    Text("KEEP")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(Darkroom.keep)
                                }
                            }
                        }
                        .id(frame.id)
                        .onTapGesture {
                            vm.selectedBurstFrameId = frame.id
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .onChange(of: vm.selectedBurstFrameId) { _, fid in
                if let fid {
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(fid, anchor: .center)
                    }
                }
            }
        }
        .frame(height: 108)
        .background(Darkroom.sidebar.opacity(0.65))
    }

    private var itemsFilmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 7) {
                    ForEach(vm.filteredItems) { item in
                        let isSelected = vm.selectedItemId == item.id
                        let dec = vm.effectiveDecision(for: item)
                        ZStack(alignment: .bottomTrailing) {
                            AsyncAssetThumbnail(
                                assetId: item.primaryAssetId,
                                seed: item.id,
                                nasFallbackPath: item.nasBackupPath,
                                targetSize: CGSize(width: 140, height: 96),
                                demoMode: vm.demoMode
                            )
                            .frame(width: 84, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            if dec != .undecided {
                                Circle()
                                    .fill(Darkroom.color(for: dec))
                                    .frame(width: 9, height: 9)
                                    .padding(4)
                            }
                        }
                        .id(item.id)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(isSelected ? Darkroom.stripRaw : Darkroom.border, lineWidth: isSelected ? 2 : 1)
                        )
                        .onTapGesture {
                            vm.selectedItemId = item.id
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            .onChange(of: vm.selectedItemId) { _, id in
                if let id {
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .frame(height: 68)
        .background(Darkroom.sidebar.opacity(0.65))
    }

    // Consolidated single decision bar for Bursts
    private func burstControlBar(_ item: MediaItem) -> some View {
        let keepers = vm.effectiveKeeperIds(for: item)
        let toDeleteCount = max(0, item.burstFrames.count - keepers.count)
        let reclaimBytes = item.reclaimableBytes(for: .keepBestDeleteRest, preset: vm.downscalePreset, keeperIds: keepers)

        return HStack(spacing: 10) {
            Button { vm.selectRelative(offset: -1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.bordered).controlSize(.small)
            Button { vm.selectRelative(offset: 1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.bordered).controlSize(.small)

            Text("\(item.burstFrames.count) frames · \(keepers.count) keep · \(toDeleteCount) remove · ~\(ByteFmt.compact(reclaimBytes))")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Darkroom.textSecondary)

            Spacer()

            actionPill("Keep All", key: "F", color: Darkroom.keep) {
                vm.setDecision(.keep, for: item.id)
            }

            actionPill("Keep \(keepers.count), Del \(toDeleteCount)", key: "D", color: Darkroom.stage) {
                vm.setDecision(.keepBestDeleteRest, for: item.id)
            }

            Menu {
                Button {
                    vm.setDecision(.archiveAndDelete, for: item.id)
                } label: {
                    Label("Move & Delete Entire Burst (R)", systemImage: "arrow.up.right.square")
                }
                Button(role: .destructive) {
                    vm.setDecision(.delete, for: item.id)
                } label: {
                    Label("Delete Entire Burst · \(item.burstFrames.count) frames (X)", systemImage: "trash")
                }
                Button {
                    vm.setDecision(.stageAlbum, for: item.id)
                } label: {
                    Label("Stage to Review Album (S)", systemImage: "folder.badge.plus")
                }
                Divider()
                Button("Clear Decision (E)") {
                    vm.setDecision(.undecided, for: item.id, advanceIfAppropriate: false)
                }
            } label: {
                HStack(spacing: 4) {
                    Text("More…")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(Darkroom.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.elevated))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Darkroom.borderStrong, lineWidth: 0.75))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            actionPill("Undo", key: "Z", color: Darkroom.textSecondary) {
                vm.undo()
            }

            Spacer()

            Toggle("Auto-advance", isOn: $vm.autoAdvance)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .foregroundStyle(Darkroom.textSecondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Darkroom.sidebar)
    }

    private func cullControlBar(_ item: MediaItem) -> some View {
        HStack(spacing: 8) {
            Button { vm.selectRelative(offset: -1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.bordered).controlSize(.small)
            Button { vm.selectRelative(offset: 1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.bordered).controlSize(.small)

            Spacer()

            actionPill("Keep", key: "F", color: Darkroom.keep) {
                vm.setDecision(.keep, for: item.id)
            }

            if item.category == .rawPlusJpeg {
                actionPill("Strip RAW", key: "D", color: Darkroom.stripRaw) {
                    vm.setDecision(.stripRaw, for: item.id)
                }
            } else if item.category == .largePhotos {
                actionPill("Downscale", key: "D", color: Darkroom.downscale) {
                    vm.setDecision(.downscale, for: item.id)
                }
            } else if item.category == .standaloneRaw {
                actionPill("Convert RAW", key: "D", color: Darkroom.rawOnly) {
                    vm.setDecision(.downscale, for: item.id)
                }
            } else if item.category == .hugeVideos && !item.isProtectedVideoSubtypeForTranscode {
                actionPill("HEVC", key: "H", color: Darkroom.downscale) {
                    vm.setDecision(.transcodeVideo, for: item.id)
                }
            }

            actionPill("Move+Del", key: "R", color: Darkroom.moveAndDelete) {
                vm.setDecision(.archiveAndDelete, for: item.id)
            }

            actionPill("Delete", key: "X", color: Darkroom.delete) {
                vm.setDecision(.delete, for: item.id)
            }

            actionPill("Stage", key: "S", color: Darkroom.stage) {
                vm.setDecision(.stageAlbum, for: item.id)
            }

            actionPill("Clear", key: "E", color: Darkroom.textSecondary) {
                vm.setDecision(.undecided, for: item.id, advanceIfAppropriate: false)
            }

            actionPill("Undo", key: "Z", color: Darkroom.textSecondary) {
                vm.undo()
            }

            Spacer()

            Toggle("Auto-advance", isOn: $vm.autoAdvance)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .foregroundStyle(Darkroom.textSecondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Darkroom.sidebar)
    }

    private func actionPill(_ title: String, key: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(key)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.14)))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(color.opacity(0.13)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(color.opacity(0.35), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}

/// Genuine pixel-level zoom & synchronized click-and-drag panning pane.
struct ZoomablePhotoPane: View {
    let assetId: String
    let seed: String
    let nasFallbackPath: String?
    let demoMode: Bool
    var frameOffset: Int = 0
    let zoomed: Bool
    @Binding var panOffset: CGSize

    @State private var fullImage: NSImage?
    @State private var sourceLabel: String = "Thumbnail"
    @State private var dragStart: CGSize = .zero
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                if zoomed, let fullImage {
                    Image(nsImage: fullImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .scaleEffect(2.4)
                        .offset(x: panOffset.width, y: panOffset.height)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    if !isDragging {
                                        dragStart = panOffset
                                        isDragging = true
                                    }
                                    panOffset = CGSize(
                                        width: dragStart.width + value.translation.width,
                                        height: dragStart.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in
                                    isDragging = false
                                }
                        )
                } else {
                    AsyncAssetThumbnail(
                        assetId: assetId,
                        seed: seed,
                        nasFallbackPath: nasFallbackPath,
                        targetSize: CGSize(width: 1100, height: 760),
                        demoMode: demoMode,
                        contentMode: .fit,
                        frameOffset: frameOffset,
                        allowCloudOptIn: true
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                }

                if zoomed {
                    Text(sourceLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Darkroom.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .padding(8)
                }
            }
        }
        .onChange(of: assetId) { _, _ in
            fullImage = nil
            sourceLabel = "Thumbnail"
        }
        .task(id: "\(assetId)_\(zoomed)") {
            guard zoomed else { return }
            let res = await ThumbnailService.shared.loadFullResolutionImage(
                assetId: assetId,
                seed: seed,
                nasFallbackPath: nasFallbackPath,
                demoMode: demoMode,
                allowNetwork: false,
                frameOffset: frameOffset
            )
            if !Task.isCancelled {
                self.fullImage = res.image
                self.sourceLabel = res.sourceLabel
            }
        }
    }
}

/// Direct AppKit AVPlayerView wrapper so we link AVKit.framework directly and avoid
/// the `_AVKit_SwiftUI` generic subclass metadata crash (`getSuperclassMetadata`) on macOS 27.4.
struct NativeVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}
