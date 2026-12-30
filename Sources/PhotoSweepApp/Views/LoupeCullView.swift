import AVKit
import PhotoSweepCore
import SwiftUI

struct LoupeCullView: View {
    @ObservedObject var vm: AppViewModel

    @State private var player: AVPlayer?
    @State private var isPlayingVideo: Bool = false
    @State private var videoInCloud: Bool = false
    @State private var forceVideoStream: Bool = false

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

                    Text(Darkroom.middleTruncate(item.filename, maxChars: 54))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Darkroom.textPrimary)
                        .lineLimit(1)
                        .help(item.filename)

                    if item.nasBackupVerified {
                        PillBadge(text: "NAS Backed Up", color: Darkroom.nas, icon: "externaldrive.fill")
                    }
                    if let conf = item.matchConfidence {
                        PillBadge(text: item.matchReasonLabel ?? conf.label, color: conf == .high ? Darkroom.keep : Darkroom.warning)
                    }

                    Spacer()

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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.85))

                Divider().overlay(Darkroom.border)

                // Filmstrip (for Bursts shows all frames in the burst; otherwise shows filtered items)
                if item.category == .bursts {
                    burstFramesStrip(item)
                } else {
                    itemsFilmstrip
                }

                Divider().overlay(Darkroom.border)

                // Bottom Keyboard Culling Action Bar
                cullControlBar(item)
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
        HStack(spacing: 10) {
            // Left: RAW candidate to drop
            VStack(spacing: 6) {
                HStack {
                    PillBadge(text: "RAW · \(ByteFmt.compact(item.primaryBytes))", color: Darkroom.warning, filled: true)
                    Text(Darkroom.middleTruncate(item.filename, maxChars: 28))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Darkroom.textSecondary)
                    Spacer()
                }
                AsyncAssetThumbnail(
                    assetId: item.primaryAssetId,
                    seed: item.primaryAssetId,
                    nasFallbackPath: item.nasBackupPath,
                    targetSize: CGSize(width: 900, height: 640),
                    demoMode: vm.demoMode,
                    contentMode: vm.zoom100 ? .fill : .fit,
                    allowCloudOptIn: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.warning.opacity(0.4), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // Right: Surviving JPEG/HEIC
            VStack(spacing: 6) {
                HStack {
                    PillBadge(text: "KEEP · \(ByteFmt.compact(item.companionBytes))", color: Darkroom.keep, filled: true)
                    Text(Darkroom.middleTruncate(item.companionFilename ?? "JPEG", maxChars: 28))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Darkroom.textSecondary)
                    Spacer()
                }
                AsyncAssetThumbnail(
                    assetId: item.companionAssetId ?? item.primaryAssetId,
                    seed: item.primaryAssetId,
                    nasFallbackPath: item.nasBackupPath,
                    targetSize: CGSize(width: 900, height: 640),
                    demoMode: vm.demoMode,
                    contentMode: vm.zoom100 ? .fill : .fit,
                    allowCloudOptIn: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.keep.opacity(0.4), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(14)
    }

    private func singleAssetStage(_ item: MediaItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            AsyncAssetThumbnail(
                assetId: item.primaryAssetId,
                seed: item.id,
                nasFallbackPath: item.nasBackupPath,
                targetSize: CGSize(width: 1200, height: 800),
                demoMode: vm.demoMode,
                contentMode: vm.zoom100 ? .fill : .fit,
                allowCloudOptIn: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(14)

            // Floating before -> after metric pill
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
                        .foregroundStyle(Darkroom.downscale)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.75)))
            .overlay(Capsule().strokeBorder(Darkroom.borderStrong, lineWidth: 0.75))
            .padding(24)
        }
    }

    private func videoStage(_ item: MediaItem) -> some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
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
                                .background(Capsule().fill(Color.black.opacity(0.7)))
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
        .task(id: "\(item.primaryAssetId)_\(forceVideoStream)") {
            player?.pause()
            player = nil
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
                isPlayingVideo = false
            } else {
                player.play()
                isPlayingVideo = true
            }
        }
        .onDisappear {
            player?.pause()
            isPlayingVideo = false
        }
    }

    private func burstStage(_ item: MediaItem) -> some View {
        let frames = item.burstFrames
        let activeIdx = frames.firstIndex(where: { $0.id == vm.selectedBurstFrameId }) ?? 0
        let activeFrame = frames.isEmpty ? nil : frames[activeIdx]
        let frameDec = activeFrame.flatMap { vm.burstFrameDecisions[item.id]?[$0.id] } ?? .undecided

        return ZStack(alignment: .topLeading) {
            if let f = activeFrame {
                AsyncAssetThumbnail(
                    assetId: f.id,
                    seed: f.id,
                    nasFallbackPath: f.nasBackupPath,
                    targetSize: CGSize(width: 1100, height: 720),
                    demoMode: vm.demoMode,
                    contentMode: vm.zoom100 ? .fill : .fit,
                    frameOffset: activeIdx - (frames.count / 2),
                    allowCloudOptIn: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)

                HStack(spacing: 6) {
                    PillBadge(text: "FRAME \(activeIdx + 1) / \(frames.count)", color: Darkroom.textPrimary, filled: false)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                    PillBadge(text: ByteFmt.compact(f.bytes), color: Darkroom.stage)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                    if f.isUserPick {
                        PillBadge(text: "USER PICK", color: Darkroom.keep, filled: true)
                    } else if f.isAutoPick {
                        PillBadge(text: "AUTO PICK", color: Darkroom.stripRaw, filled: true)
                    }
                    if f.isFavorite {
                        PillBadge(text: "FAV", color: .pink, filled: true)
                    }
                    if frameDec != .undecided {
                        PillBadge(text: frameDec.shortLabel, color: Darkroom.color(for: frameDec), filled: true)
                    }
                    Spacer()
                    Button {
                        vm.keepPickedAndQueueRestForBurst(itemId: item.id)
                    } label: {
                        Label("Keep Picked & Delete Rest", systemImage: "wand.and.stars")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Darkroom.stage)
                    .foregroundStyle(.black)
                }
                .padding(20)
            }
        }
    }

    private func burstFramesStrip(_ item: MediaItem) -> some View {
        let fMap = vm.burstFrameDecisions[item.id] ?? [:]
        return ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 8) {
                ForEach(Array(item.burstFrames.enumerated()), id: \.element.id) { idx, frame in
                    let isSelected = (vm.selectedBurstFrameId ?? item.burstFrames.first?.id) == frame.id
                    let dec = fMap[frame.id] ?? .undecided
                    let borderColor: Color = {
                        if dec != .undecided { return Darkroom.color(for: dec) }
                        if isSelected { return Darkroom.textPrimary }
                        if frame.isSuggestedKeep { return Darkroom.keep.opacity(0.55) }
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
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                            HStack(spacing: 2) {
                                if frame.isUserPick || frame.isAutoPick {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(.black)
                                        .padding(3)
                                        .background(Circle().fill(Darkroom.stripRaw))
                                }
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
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Darkroom.textSecondary)
                            if dec != .undecided {
                                Text(dec.shortLabel)
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Darkroom.color(for: dec))
                            } else if frame.isSuggestedKeep {
                                Text("PICK")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Darkroom.keep)
                            }
                        }
                    }
                    .onTapGesture {
                        vm.selectedBurstFrameId = frame.id
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(height: 104)
        .background(Darkroom.sidebar.opacity(0.65))
    }

    private var itemsFilmstrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(vm.filteredItems.prefix(60)) { item in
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
        .frame(height: 68)
        .background(Darkroom.sidebar.opacity(0.65))
    }

    private func cullControlBar(_ item: MediaItem) -> some View {
        HStack(spacing: 10) {
            Button { vm.selectRelative(offset: -1) } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button { vm.selectRelative(offset: 1) } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            actionPill("Keep", key: "F", color: Darkroom.keep) {
                if item.category == .bursts, let fid = vm.selectedBurstFrameId ?? item.burstFrames.first?.id {
                    vm.setBurstFrameDecision(.keep, burstId: item.id, frameId: fid)
                } else {
                    vm.setDecision(.keep, for: item.id)
                }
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
            } else if item.category == .bursts {
                actionPill("Pick Rest", key: "W", color: Darkroom.stage) {
                    vm.keepPickedAndQueueRestForBurst(itemId: item.id)
                }
            }

            actionPill("Delete", key: "X", color: Darkroom.delete) {
                if item.category == .bursts, let fid = vm.selectedBurstFrameId ?? item.burstFrames.first?.id {
                    vm.setBurstFrameDecision(.delete, burstId: item.id, frameId: fid)
                } else {
                    vm.setDecision(.delete, for: item.id)
                }
            }

            actionPill("Stage", key: "S", color: Darkroom.stage) {
                vm.setDecision(.stageAlbum, for: item.id)
            }

            actionPill("Clear", key: "E", color: Darkroom.textSecondary) {
                if item.category == .bursts, let fid = vm.selectedBurstFrameId ?? item.burstFrames.first?.id {
                    vm.setBurstFrameDecision(.undecided, burstId: item.id, frameId: fid)
                } else {
                    vm.setDecision(.undecided, for: item.id, advanceIfAppropriate: false)
                }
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
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.14)))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(color.opacity(0.13)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(color.opacity(0.35), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}
