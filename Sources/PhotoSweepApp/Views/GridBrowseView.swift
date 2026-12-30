import PhotoSweepCore
import SwiftUI

struct GridBrowseView: View {
    @ObservedObject var vm: AppViewModel

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 12)
    ]

    var body: some View {
        VStack(spacing: 0) {
            filterStrip
            Divider().overlay(Darkroom.border)
            breakdownStrip
            if vm.filteredItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(vm.filteredItems) { item in
                            MediaCardView(
                                item: item,
                                isSelected: vm.selectedItemId == item.id,
                                decision: vm.effectiveDecision(for: item),
                                frameDeleteCount: vm.burstFrameDecisions[item.id]?.values.filter { $0 == .delete }.count ?? 0,
                                preset: vm.downscalePreset,
                                demoMode: vm.demoMode,
                                onSelect: {
                                    vm.selectedItemId = item.id
                                    vm.selectedBurstFrameId = item.burstFrames.first?.id
                                },
                                onDoubleClick: {
                                    vm.selectedItemId = item.id
                                    vm.selectedBurstFrameId = item.burstFrames.first?.id
                                    vm.viewMode = .loupe
                                },
                                onAction: { dec in
                                    vm.setDecision(dec, for: item.id, advanceIfAppropriate: false)
                                }
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
        .background(Darkroom.canvas)
    }

    private var filterStrip: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        switch vm.criteria.category {
                        case .rawPlusJpeg:
                            ForEach(RawSubFilter.allCases) { f in
                                subChip(f.label, active: vm.criteria.rawSubFilter == f) {
                                    vm.criteria.rawSubFilter = f
                                }
                            }
                        case .hugeVideos:
                            ForEach(VideoSubFilter.allCases) { f in
                                subChip(f.label, active: vm.criteria.videoSubFilter == f) {
                                    vm.criteria.videoSubFilter = f
                                }
                            }
                        case .largePhotos:
                            ForEach(PhotoSubFilter.allCases) { f in
                                subChip(f.label, active: vm.criteria.photoSubFilter == f) {
                                    vm.criteria.photoSubFilter = f
                                }
                            }
                        case .bursts:
                            ForEach(BurstSubFilter.allCases) { f in
                                subChip(f.label, active: vm.criteria.burstSubFilter == f) {
                                    vm.criteria.burstSubFilter = f
                                }
                            }
                        case .standaloneRaw:
                            ForEach(StandaloneRawSubFilter.allCases) { f in
                                subChip(f.label, active: vm.criteria.standaloneRawSubFilter == f, accent: Darkroom.rawOnly) {
                                    vm.criteria.standaloneRawSubFilter = f
                                }
                            }
                        }
                    }
                }

                if vm.criteria.category == .hugeVideos {
                    Picker("", selection: $vm.criteria.minVideoMB) {
                        Text("50 MB+").tag(50)
                        Text("100 MB+").tag(100)
                        Text("250 MB+").tag(250)
                        Text("500 MB+").tag(500)
                        Text("1 GB+").tag(1000)
                        Text("All Sizes").tag(0)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 82)
                } else if vm.criteria.category == .largePhotos {
                    Picker("", selection: $vm.criteria.minLargePhotoMB) {
                        Text("10 MB+").tag(10)
                        Text("15 MB+").tag(15)
                        Text("25 MB+").tag(25)
                        Text("50 MB+").tag(50)
                        Text("All Sizes").tag(0)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 82)
                }

                Divider().frame(height: 14).overlay(Darkroom.border)

                HStack(spacing: 6) {
                    Toggle("No Edited", isOn: $vm.criteria.hideEdited)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Darkroom.textSecondary)
                        .fixedSize()

                    Toggle("No Favs", isOn: $vm.criteria.hideFavorites)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Darkroom.textSecondary)
                        .fixedSize()

                    Picker("", selection: $vm.criteria.nasFilter) {
                        ForEach(NASFilter.allCases) { nf in
                            Text(nf.label).tag(nf)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 98)

                    Menu {
                        Button("Queue Safe Visible (\(vm.filteredItems.filter(\.isSafeDefault).count))") {
                            vm.queueSafeVisible()
                        }
                        Button("Queue Top 50 Safe") {
                            vm.queueSafeVisible(limit: 50)
                        }
                        Button("Queue Top 250 Safe") {
                            vm.queueSafeVisible(limit: 250)
                        }
                    } label: {
                        Label("Quick Queue", systemImage: "checklist")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Darkroom.sidebar.opacity(0.65))
    }

    private var breakdownStrip: some View {
        let bd = vm.breakdowns
        return Group {
            if !bd.byExtension.isEmpty || !bd.byYear.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(bd.byExtension) { bucket in
                            let active = vm.criteria.extensionFilter == bucket.key
                            Button {
                                vm.criteria.extensionFilter = active ? nil : bucket.key
                            } label: {
                                HStack(spacing: 4) {
                                    Text(bucket.label)
                                        .font(.system(size: 10, weight: .bold))
                                    Text(ByteFmt.compact(bucket.bytes))
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(active ? Darkroom.textPrimary : Darkroom.textTertiary)
                                }
                                .foregroundStyle(active ? Darkroom.stripRaw : Darkroom.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(active ? Darkroom.stripRaw.opacity(0.18) : Darkroom.elevated))
                                .overlay(Capsule().strokeBorder(active ? Darkroom.stripRaw.opacity(0.55) : Darkroom.border, lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                        }

                        if !bd.byYear.isEmpty {
                            Divider().frame(height: 12).overlay(Darkroom.border)
                            ForEach(bd.byYear) { bucket in
                                let yInt = Int(bucket.key)
                                let active = vm.criteria.yearFilter == yInt
                                Button {
                                    vm.criteria.yearFilter = active ? nil : yInt
                                } label: {
                                    Text("\(bucket.label) · \(ByteFmt.compact(bucket.bytes))")
                                        .font(.system(size: 10, weight: active ? .semibold : .regular).monospacedDigit())
                                        .foregroundStyle(active ? Darkroom.textPrimary : Darkroom.textTertiary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(active ? Color.white.opacity(0.14) : Color.clear))
                                        .overlay(Capsule().strokeBorder(Darkroom.border, lineWidth: 0.75))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private func subChip(_ label: String, active: Bool, accent: Color = Darkroom.stripRaw, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.black.opacity(0.92) : Darkroom.textSecondary)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(active ? accent : Darkroom.elevated))
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: vm.snapshot == nil ? "photo.stack" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 32))
                .foregroundStyle(Darkroom.textTertiary)
            Text(vm.snapshot == nil ? "Ready to scan your Apple Photos library" : "No items match these filters")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Darkroom.textSecondary)
            Text(vm.snapshot == nil
                 ? "PhotoSweep uses official PhotoKit metadata only — zero accidental iCloud downloads."
                 : "Try widening size thresholds, clearing search, or switching Cull Status to All.")
                .font(.system(size: 12))
                .foregroundStyle(Darkroom.textTertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MediaCardView: View {
    let item: MediaItem
    let isSelected: Bool
    let decision: CullDecision
    let frameDeleteCount: Int
    let preset: DownscalePreset
    let demoMode: Bool
    let onSelect: () -> Void
    let onDoubleClick: () -> Void
    let onAction: (CullDecision) -> Void

    var body: some View {
        let accentColor: Color = {
            if decision == .undecided { return Darkroom.borderStrong }
            if decision == .downscale && item.category == .standaloneRaw { return Darkroom.rawOnly }
            return Darkroom.color(for: decision)
        }()

        VStack(alignment: .leading, spacing: 0) {
            // Thumbnail Container
            ZStack {
                AsyncAssetThumbnail(
                    assetId: item.primaryAssetId,
                    seed: item.id,
                    nasFallbackPath: item.nasBackupPath,
                    targetSize: CGSize(width: 440, height: 280),
                    demoMode: demoMode
                )
                .frame(height: 146)
                .frame(maxWidth: .infinity)

                // Top-left & top-right overlays
                VStack {
                    HStack(spacing: 4) {
                        formatBadge
                        if item.nasBackupVerified {
                            PillBadge(text: "NAS", color: Darkroom.nas, icon: "externaldrive.fill")
                                .background(Capsule().fill(Color.black.opacity(0.68)))
                        }
                        Spacer()
                        if decision != .undecided {
                            let label: String = {
                                if item.category == .bursts && frameDeleteCount > 0 { return "DEL \(frameDeleteCount)" }
                                if decision == .downscale && item.category == .standaloneRaw { return "CONV" }
                                return decision.shortLabel
                            }()
                            let badgeColor: Color = (decision == .downscale && item.category == .standaloneRaw) ? Darkroom.rawOnly : Darkroom.color(for: decision)
                            PillBadge(text: label, color: badgeColor, filled: true)
                        }
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        if item.isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.pink)
                                .padding(4)
                                .background(Circle().fill(Color.black.opacity(0.55)))
                        }
                        if item.hasUserAdjustments {
                            PillBadge(text: "EDITED", color: Darkroom.warning, filled: true)
                        }
                        if item.isRawPrimary {
                            PillBadge(text: "RAW PRI", color: Darkroom.warning, filled: true)
                        }
                        if item.isLivePhoto {
                            PillBadge(text: "LIVE", color: .white, filled: false)
                        }
                        if item.duplicateGroupId != nil {
                            PillBadge(text: "DUP", color: Darkroom.stage, filled: true)
                        }
                        Spacer()
                        if item.category == .hugeVideos {
                            Text(ByteFmt.duration(item.durationSec))
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.72)))
                        } else if item.category == .bursts {
                            Text("\(item.burstFrames.count) frames")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.72)))
                        }
                    }
                }
                .padding(7)
            }
            .clipped()

            // Card Info Footer
            VStack(alignment: .leading, spacing: 6) {
                Text(Darkroom.middleTruncate(item.filename, maxChars: 31))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Darkroom.textPrimary)
                    .lineLimit(1)
                    .help(item.filename)

                HStack {
                    primaryMetricText
                    Spacer()
                    savingsLabel
                }

                // Visual storage bar
                SizeBreakdownBar(
                    totalBytes: max(1, item.totalBytes),
                    keepBytes: keepBarBytes,
                    reclaimColor: reclaimBarColor
                )

                // Quick Cull Row
                HStack(spacing: 4) {
                    quickBtn("Keep", icon: "checkmark", color: Darkroom.keep, active: decision == .keep) {
                        onAction(decision == .keep ? .undecided : .keep)
                    }
                    if item.category == .rawPlusJpeg {
                        quickBtn("Strip", icon: "scissors", color: Darkroom.stripRaw, active: decision == .stripRaw) {
                            onAction(decision == .stripRaw ? .undecided : .stripRaw)
                        }
                    } else if item.category == .largePhotos {
                        quickBtn("Scale", icon: "arrow.down.right.and.arrow.up.left", color: Darkroom.downscale, active: decision == .downscale) {
                            onAction(decision == .downscale ? .undecided : .downscale)
                        }
                    } else if item.category == .standaloneRaw {
                        quickBtn("Convert", icon: "wand.and.stars", color: Darkroom.rawOnly, active: decision == .downscale) {
                            onAction(decision == .downscale ? .undecided : .downscale)
                        }
                    } else if item.category == .bursts {
                        quickBtn("Cull", icon: "square.stack", color: Darkroom.stage, active: frameDeleteCount > 0) {
                            onAction(.delete)
                        }
                    }
                    if item.category != .bursts {
                        quickBtn("Del", icon: "trash", color: Darkroom.delete, active: decision == .delete) {
                            onAction(decision == .delete ? .undecided : .delete)
                        }
                    }
                    quickBtn("Stage", icon: "folder.badge.plus", color: Darkroom.stage, active: decision == .stageAlbum) {
                        onAction(decision == .stageAlbum ? .undecided : .stageAlbum)
                    }
                }
                .padding(.top, 2)
            }
            .padding(9)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Darkroom.card))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? accentColor : Darkroom.border, lineWidth: isSelected ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onDoubleClick() }
        .onTapGesture(count: 1) { onSelect() }
    }

    private var formatBadge: some View {
        let label: String = {
            switch item.category {
            case .rawPlusJpeg:
                let kind = item.rawPairKind == .stacked ? "STACK" : "PAIR"
                return "\(item.fileExtension) · \(kind)"
            case .hugeVideos:
                return "\(item.resolutionLabel) · \(Int(item.bitrateMbps.rounded())) Mbps"
            case .largePhotos:
                return String(format: "%@ · %.0f MP", item.fileExtension, item.megapixels)
            case .bursts:
                return item.burstKind?.label.uppercased() ?? "BURST"
            case .standaloneRaw:
                return "\(item.fileExtension) ONLY"
            }
        }()
        let color: Color = {
            switch item.category {
            case .rawPlusJpeg: return item.rawPairKind == .stacked ? Darkroom.stripRaw : Color.cyan
            case .hugeVideos: return item.isHighBitrate ? Darkroom.delete : Darkroom.textPrimary
            case .largePhotos: return Darkroom.downscale
            case .bursts: return Darkroom.stage
            case .standaloneRaw: return Darkroom.rawOnly
            }
        }()
        return PillBadge(text: label, color: color, filled: false)
            .background(Capsule().fill(Color.black.opacity(0.76)))
    }

    private var primaryMetricText: some View {
        Text(ByteFmt.compact(item.totalBytes))
            .font(.system(size: 11.5, weight: .bold).monospacedDigit())
            .foregroundStyle(Darkroom.textPrimary)
    }

    private var savingsLabel: some View {
        let save = item.defaultReclaimableBytes(preset: preset)
        let color: Color = {
            switch item.category {
            case .hugeVideos: return Darkroom.delete
            case .largePhotos: return Darkroom.downscale
            case .standaloneRaw: return Darkroom.rawOnly
            case .bursts: return Darkroom.stage
            case .rawPlusJpeg: return Darkroom.stripRaw
            }
        }()
        return Text("save ~\(ByteFmt.compact(save))")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
    }

    private var keepBarBytes: Int64 {
        switch item.category {
        case .rawPlusJpeg: return item.companionBytes
        case .hugeVideos: return 0
        case .largePhotos, .standaloneRaw: return preset.estimatedOutputBytes(for: item)
        case .bursts:
            return item.burstFrames.filter(\.isSuggestedKeep).reduce(Int64(0)) { $0 + $1.bytes }
        }
    }

    private var reclaimBarColor: Color {
        switch item.category {
        case .rawPlusJpeg: return Darkroom.stripRaw
        case .hugeVideos: return Darkroom.delete
        case .largePhotos: return Darkroom.downscale
        case .standaloneRaw: return Darkroom.rawOnly
        case .bursts: return Darkroom.stage
        }
    }

    private func quickBtn(_ title: String, icon: String, color: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .foregroundStyle(active ? Color.black.opacity(0.9) : color.opacity(0.9))
                .background(RoundedRectangle(cornerRadius: 5).fill(active ? color : color.opacity(0.11)))
        }
        .buttonStyle(.plain)
        .help(title)
    }
}
