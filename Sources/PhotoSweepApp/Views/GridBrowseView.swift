import AppKit
import PhotoSweepCore
import SwiftUI

struct GridBrowseView: View {
    @ObservedObject var vm: AppViewModel

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 12)
    ]

    var body: some View {
        let selectedIds = Set(vm.selectedItems.map(\.id))
        let multiActive = selectedIds.count > 1
        VStack(spacing: 0) {
            filterStrip
            Divider().overlay(Darkroom.border)
            breakdownStrip
            smartBatchStrip
            if multiActive {
                Divider().overlay(Darkroom.borderStrong)
                selectionBatchBar(items: vm.selectedItems)
            }
            if vm.filteredItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(vm.filteredItems) { item in
                            MediaCardView(
                                item: item,
                                isSelected: selectedIds.contains(item.id),
                                isMultiSelectActive: multiActive,
                                decision: vm.effectiveDecision(for: item),
                                burstDeleteFrameCount: item.category == .bursts
                                    ? item.burstFrames.count - vm.effectiveKeeperIds(for: item).count
                                    : 0,
                                preset: vm.downscalePreset,
                                demoMode: vm.demoMode,
                                onTap: { cmdHeld, shiftHeld in
                                    vm.handleCardClick(itemId: item.id, commandHeld: cmdHeld, shiftHeld: shiftHeld)
                                },
                                onToggleSelect: {
                                    vm.toggleItemSelection(item.id)
                                },
                                onDoubleClick: {
                                    vm.selectedItemId = item.id
                                    vm.selectedItemIds = [item.id]
                                    vm.selectionAnchorId = item.id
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

    private var smartBatchStrip: some View {
        let batches = vm.smartBatches
        return Group {
            if !batches.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Divider().overlay(Darkroom.border)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            Text("SUGGESTED\nBATCHES")
                                .font(.system(size: 8.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(Darkroom.textTertiary)
                                .multilineTextAlignment(.leading)
                                .padding(.trailing, 2)

                            ForEach(batches) { batch in
                                let accent = batchAccent(batch.suggestedDecision)
                                HStack(spacing: 10) {
                                    Image(systemName: batch.icon)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(accent)
                                        .frame(width: 24, height: 24)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.14)))

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(batch.title)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(Darkroom.textPrimary)
                                                .lineLimit(1)
                                            PillBadge(
                                                text: "~\(ByteFmt.compact(batch.estimatedReclaimBytes))",
                                                color: accent
                                            )
                                        }
                                        Text(batch.subtitle)
                                            .font(.system(size: 9.5).monospacedDigit())
                                            .foregroundStyle(Darkroom.textSecondary)
                                            .lineLimit(1)
                                    }

                                    HStack(spacing: 4) {
                                        Button("Select") {
                                            vm.selectSmartBatch(batch)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)

                                        Button(batch.actionLabel) {
                                            vm.setDecisionForItems(
                                                batch.suggestedDecision,
                                                itemIds: batch.itemIds,
                                                toastLabel: batch.title
                                            )
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(accent)
                                        .foregroundStyle(.black)
                                        .controlSize(.mini)
                                    }
                                    .fixedSize()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.32), lineWidth: 0.85))
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                    }
                    .background(Darkroom.sidebar.opacity(0.42))
                }
            }
        }
    }

    private func selectionBatchBar(items: [MediaItem]) -> some View {
        let total = items.reduce(Int64(0)) { $0 + $1.totalBytes }
        let ids = items.map(\.id)
        let cat = vm.criteria.category
        let hasTranscodable = items.contains { $0.category == .hugeVideos && !$0.isProtectedVideoSubtypeForTranscode }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Darkroom.stripRaw)
                    Text("\(items.count) selected")
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(Darkroom.textPrimary)
                    Text("· \(ByteFmt.compact(total))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Darkroom.textSecondary)
                }

                Button("All (⌘A)") { vm.selectAllVisible() }
                    .buttonStyle(.bordered).controlSize(.mini)
                Button("Clear (Esc)") { vm.clearMultiSelection() }
                    .buttonStyle(.bordered).controlSize(.mini)

                Divider().frame(height: 14).overlay(Darkroom.borderStrong)

                batchActionPill("Keep", key: "F", color: Darkroom.keep) {
                    vm.setDecisionForItems(.keep, itemIds: ids)
                }
                if cat == .rawPlusJpeg {
                    batchActionPill("Strip RAW", key: "D", color: Darkroom.stripRaw) {
                        vm.setDecisionForItems(.stripRaw, itemIds: ids)
                    }
                } else if cat == .largePhotos {
                    batchActionPill("Downscale", key: "D", color: Darkroom.downscale) {
                        vm.setDecisionForItems(.downscale, itemIds: ids)
                    }
                } else if cat == .standaloneRaw {
                    batchActionPill("Convert", key: "D", color: Darkroom.rawOnly) {
                        vm.setDecisionForItems(.downscale, itemIds: ids)
                    }
                } else if cat == .bursts {
                    batchActionPill("Keep Best", key: "D", color: Darkroom.stage) {
                        vm.setDecisionForItems(.keepBestDeleteRest, itemIds: ids)
                    }
                } else if cat == .hugeVideos && hasTranscodable {
                    batchActionPill("HEVC", key: "H", color: Darkroom.downscale) {
                        vm.setDecisionForItems(.transcodeVideo, itemIds: ids)
                    }
                }
                batchActionPill("Move+Del", key: "R", color: Darkroom.moveAndDelete) {
                    vm.setDecisionForItems(.archiveAndDelete, itemIds: ids)
                }
                batchActionPill("Delete", key: "X", color: Darkroom.delete) {
                    vm.setDecisionForItems(.delete, itemIds: ids)
                }
                batchActionPill("Stage", key: "S", color: Darkroom.stage) {
                    vm.setDecisionForItems(.stageAlbum, itemIds: ids)
                }
                batchActionPill("Clear", key: "E", color: Darkroom.textSecondary) {
                    vm.setDecisionForItems(.undecided, itemIds: ids)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .background(Darkroom.stripRaw.opacity(0.08))
    }

    private func batchAccent(_ decision: CullDecision) -> Color {
        if decision == .downscale && vm.criteria.category == .standaloneRaw {
            return Darkroom.rawOnly
        }
        return Darkroom.color(for: decision)
    }

    private func batchActionPill(_ title: String, key: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(key)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.14)))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.35), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .fixedSize()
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

                    let eligible = vm.eligibleQuickQueueItems()
                    Menu {
                        Button("Queue \(eligible.count) Undecided: \(vm.quickQueueActionLabel)") {
                            vm.queueSafeVisible()
                        }
                        .disabled(eligible.isEmpty)
                        Button("Queue Top 50 (\(min(50, eligible.count))): \(vm.quickQueueActionLabel)") {
                            vm.queueSafeVisible(limit: 50)
                        }
                        .disabled(eligible.isEmpty)
                        Button("Queue Top 250 (\(min(250, eligible.count))): \(vm.quickQueueActionLabel)") {
                            vm.queueSafeVisible(limit: 250)
                        }
                        .disabled(eligible.isEmpty)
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
                                        .foregroundStyle(active ? Darkroom.textPrimary : Darkroom.textSecondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(active ? Color.white.opacity(0.14) : Color.clear))
                                        .overlay(Capsule().strokeBorder(Darkroom.border, lineWidth: 0.75))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !bd.byAlbum.isEmpty {
                            Divider().frame(height: 12).overlay(Darkroom.border)
                            ForEach(bd.byAlbum) { bucket in
                                let active = vm.criteria.albumFilter == bucket.key
                                Button {
                                    vm.criteria.albumFilter = active ? nil : bucket.key
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "rectangle.stack")
                                            .font(.system(size: 8.5))
                                        Text(bucket.label)
                                            .font(.system(size: 10, weight: active ? .semibold : .regular))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(active ? Darkroom.stripRaw : Darkroom.textSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(active ? Darkroom.stripRaw.opacity(0.18) : Color.clear))
                                    .overlay(Capsule().strokeBorder(active ? Darkroom.stripRaw.opacity(0.55) : Darkroom.border, lineWidth: 0.75))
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
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: vm.snapshot == nil ? "photo.stack" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 34))
                .foregroundStyle(Darkroom.textTertiary)
            Text(vm.snapshot == nil ? "Ready to scan your Apple Photos library" : "No items match these filters")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Darkroom.textPrimary)
            Text(vm.snapshot == nil
                 ? "PhotoSweep inspects metadata locally with zero accidental iCloud downloads.\nAll decisions stay in a pending queue until you review and apply them."
                 : "Try widening size thresholds, clearing search, or switching Review Status to All.")
                .font(.system(size: 12))
                .foregroundStyle(Darkroom.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            if vm.snapshot == nil {
                Button {
                    vm.requestAuthAndScan()
                } label: {
                    Label(vm.isAuthorized ? "Scan Library" : "Allow Photos Access & Scan", systemImage: vm.isAuthorized ? "magnifyingglass" : "lock.open.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Darkroom.stripRaw)
                .foregroundStyle(.black)
                .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MediaCardView: View {
    let item: MediaItem
    let isSelected: Bool
    let isMultiSelectActive: Bool
    let decision: CullDecision
    let burstDeleteFrameCount: Int
    let preset: DownscalePreset
    let demoMode: Bool
    let onTap: (Bool, Bool) -> Void
    let onToggleSelect: () -> Void
    let onDoubleClick: () -> Void
    let onAction: (CullDecision) -> Void

    var body: some View {
        let accentColor: Color = {
            if isMultiSelectActive && isSelected { return Darkroom.stripRaw }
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
                        Button(action: onToggleSelect) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(isSelected ? Darkroom.stripRaw : Color.white.opacity(0.75))
                                .padding(2)
                                .background(Circle().fill(Color.black.opacity(0.58)))
                        }
                        .buttonStyle(.plain)
                        .help("Toggle selection (⌘+Click / ⇧+Click range)")

                        formatBadge
                        if item.nasBackupVerified {
                            PillBadge(text: "NAS", color: Darkroom.nas, icon: "externaldrive.fill")
                                .background(Capsule().fill(Color.black.opacity(0.68)))
                        }
                        Spacer()
                        if decision != .undecided {
                            let label: String = {
                                if item.category == .bursts && decision == .keepBestDeleteRest {
                                    return "BEST · -\(burstDeleteFrameCount)"
                                }
                                if item.category == .bursts && decision == .delete {
                                    return "DEL ALL"
                                }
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

                // Simplified Quick Cull Row: 2 primary buttons + compact overflow menu
                HStack(spacing: 6) {
                    quickLabeledBtn("Keep", icon: "checkmark", color: Darkroom.keep, active: decision == .keep) {
                        onAction(decision == .keep ? .undecided : .keep)
                    }
                    if item.category == .rawPlusJpeg {
                        quickLabeledBtn("Strip RAW", icon: "scissors", color: Darkroom.stripRaw, active: decision == .stripRaw) {
                            onAction(decision == .stripRaw ? .undecided : .stripRaw)
                        }
                    } else if item.category == .largePhotos {
                        quickLabeledBtn("Downscale", icon: "arrow.down.right.and.arrow.up.left", color: Darkroom.downscale, active: decision == .downscale) {
                            onAction(decision == .downscale ? .undecided : .downscale)
                        }
                    } else if item.category == .standaloneRaw {
                        quickLabeledBtn("Convert", icon: "wand.and.stars", color: Darkroom.rawOnly, active: decision == .downscale) {
                            onAction(decision == .downscale ? .undecided : .downscale)
                        }
                    } else if item.category == .bursts {
                        quickLabeledBtn("Keep Best", icon: "sparkles", color: Darkroom.stage, active: decision == .keepBestDeleteRest) {
                            onAction(decision == .keepBestDeleteRest ? .undecided : .keepBestDeleteRest)
                        }
                    } else {
                        quickLabeledBtn("Move+Del", icon: "arrow.up.right.square", color: Darkroom.moveAndDelete, active: decision == .archiveAndDelete) {
                            onAction(decision == .archiveAndDelete ? .undecided : .archiveAndDelete)
                        }
                    }

                    Menu {
                        if item.category == .hugeVideos && !item.isProtectedVideoSubtypeForTranscode {
                            Button {
                                onAction(decision == .transcodeVideo ? .undecided : .transcodeVideo)
                            } label: {
                                Label(decision == .transcodeVideo ? "Clear HEVC Transcode" : "Transcode → HEVC (H)", systemImage: "film.stack")
                            }
                        }
                        if item.category != .hugeVideos {
                            Button {
                                onAction(decision == .archiveAndDelete ? .undecided : .archiveAndDelete)
                            } label: {
                                Label(decision == .archiveAndDelete ? "Clear Move & Delete" : "Move & Delete (R)", systemImage: "arrow.up.right.square")
                            }
                        }
                        Button(role: .destructive) {
                            onAction(decision == .delete ? .undecided : .delete)
                        } label: {
                            Label(
                                item.category == .bursts
                                    ? (decision == .delete ? "Clear Delete Burst" : "Delete Entire Burst (X)")
                                    : (decision == .delete ? "Clear Delete" : "Delete from Photos (X)"),
                                systemImage: "trash"
                            )
                        }
                        Button {
                            onAction(decision == .stageAlbum ? .undecided : .stageAlbum)
                        } label: {
                            Label(decision == .stageAlbum ? "Clear Stage" : "Stage to Review Album (S)", systemImage: "folder.badge.plus")
                        }
                        if decision != .undecided {
                            Divider()
                            Button("Clear Decision (E)") {
                                onAction(.undecided)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Darkroom.textSecondary)
                            .frame(width: 28, height: 24)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Darkroom.elevated))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Darkroom.border, lineWidth: 0.75))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 28)
                    .help("More actions (R Move+Del, X Delete, S Stage, E Clear)")
                }
                .padding(.top, 2)
            }
            .padding(9)
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isMultiSelectActive && isSelected ? Darkroom.stripRaw.opacity(0.08) : Darkroom.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? accentColor : Darkroom.border, lineWidth: isSelected ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onDoubleClick() }
        .onTapGesture(count: 1) {
            let flags = NSEvent.modifierFlags
            onTap(flags.contains(.command), flags.contains(.shift))
        }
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

    private func quickLabeledBtn(_ title: String, icon: String, color: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .bold))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .foregroundStyle(active ? Color.black.opacity(0.92) : color)
            .background(RoundedRectangle(cornerRadius: 6).fill(active ? color : color.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(active ? 0 : 0.3), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .help(title)
    }
}
