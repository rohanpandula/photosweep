import PhotoSweepCore
import SwiftUI

struct InspectorView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        ScrollView {
            if vm.viewMode == .grid && vm.selectedItems.count > 1 {
                multiSelectionInspector(items: vm.selectedItems)
            } else if let item = vm.selectedItem {
                let dec = vm.effectiveDecision(for: item)
                VStack(alignment: .leading, spacing: 14) {
                    // Header
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.category.title.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(Darkroom.textTertiary)
                        Text(item.filename)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Darkroom.textPrimary)
                            .textSelection(.enabled)
                        if let comp = item.companionFilename {
                            Text("Partner: \(comp)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Darkroom.textSecondary)
                                .textSelection(.enabled)
                        }
                    }

                    // Decision-Aware Storage Breakdown Box
                    let reclaim = reclaimBytes(for: item, decision: dec)
                    let kept = max(Int64(0), item.totalBytes - reclaim)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            let afterLabel = (item.category == .standaloneRaw && dec == .downscale) ? "CONV" : dec.shortLabel
                            Text(dec == .undecided ? "EST. BREAKDOWN" : "AFTER \(afterLabel)")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(Darkroom.textTertiary)
                            Spacer()
                            Text(ByteFmt.string(item.totalBytes))
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundStyle(Darkroom.textPrimary)
                        }

                        SizeBreakdownBar(
                            totalBytes: max(1, item.totalBytes),
                            keepBytes: kept,
                            reclaimColor: dec == .undecided ? Darkroom.stripRaw : Darkroom.color(for: dec),
                            height: 7
                        )

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Reclaimable")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Darkroom.textTertiary)
                                Text(ByteFmt.string(reclaim))
                                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(reclaim > 0 ? Darkroom.stripRaw : Darkroom.textSecondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("Kept / Est.")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Darkroom.textTertiary)
                                Text(ByteFmt.string(kept))
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Darkroom.textSecondary)
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))

                    // Honest Unraid icloudpd NAS Match Box
                    VStack(alignment: .leading, spacing: 6) {
                        let isSep = item.category == .rawPlusJpeg && item.rawPairKind == .separate
                        let fullyMatched = item.allResourcesNasVerified
                        HStack(spacing: 6) {
                            Image(systemName: fullyMatched ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(fullyMatched ? Darkroom.nas : Darkroom.warning)
                            Text(nasHeading(item: item, isSep: isSep, fullyMatched: fullyMatched))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(fullyMatched ? Darkroom.nas : Darkroom.warning)
                        }
                        if isSep {
                            Text(item.companionNasBackedUp
                                 ? "Both RAW & JPEG matched on Unraid NAS (date + size)."
                                 : (item.nasBackupVerified ? "RAW matched (date + size). JPEG not matched on NAS." : "Neither file matched on Unraid NAS."))
                                .font(.system(size: 10))
                                .foregroundStyle(Darkroom.textSecondary)
                        } else {
                            Text(item.nasBackupVerified
                                 ? "Matched on Unraid NAS (date + size, not content hash)."
                                 : "Not matched on NAS — verify icloudpd sync before deleting.")
                                .font(.system(size: 10))
                                .foregroundStyle(Darkroom.textSecondary)
                        }
                        if item.nasBackupVerified, let sha = item.nasSha256 {
                            Text("NAS SHA-256: \(sha.prefix(16))…")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Darkroom.nas)
                        }
                        if let path = item.nasBackupPath {
                            Text(path)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Darkroom.textTertiary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Button("Reveal in Finder") {
                                vm.revealInFinder(path: path)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder((item.allResourcesNasVerified ? Darkroom.nas : Darkroom.warning).opacity(0.28), lineWidth: 0.75))

                    // File Provenance Card (bit depth, compression, software, uncompressed byte math)
                    if let prov = vm.provenance(for: item),
                       !prov.summaryBadges.isEmpty || prov.colorProfile != nil {
                        let isUncompressed = prov.compression == "Uncompressed"
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(isUncompressed ? Darkroom.warning : Darkroom.textSecondary)
                                Text("File Provenance")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(isUncompressed ? Darkroom.warning : Darkroom.textPrimary)
                                Spacer()
                                if let src = prov.source {
                                    Text(src)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(Darkroom.textTertiary)
                                }
                            }
                            if !prov.summaryBadges.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 4) {
                                        if let channels = prov.channelSummary {
                                            PillBadge(text: channels, color: Darkroom.downscale)
                                        }
                                        if let comp = prov.compression {
                                            PillBadge(text: comp, color: comp == "Uncompressed" ? Darkroom.warning : Darkroom.textSecondary)
                                        }
                                    }
                                    if let sw = prov.shortSoftware {
                                        PillBadge(text: sw, color: Darkroom.textSecondary)
                                    }
                                }
                            }
                            if let explain = prov.sizeExplanation(width: item.pixelWidth, height: item.pixelHeight, bytes: item.primaryBytes) {
                                Text(explain)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Darkroom.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(isUncompressed ? Darkroom.warning.opacity(0.06) : Darkroom.card))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder((isUncompressed ? Darkroom.warning : Darkroom.border).opacity(isUncompressed ? 0.32 : 1.0), lineWidth: 0.75))
                    }

                    // Other Versions in Library Card (same-stem / derived-export siblings)
                    let siblings = vm.siblings(for: item)
                    if !siblings.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "square.on.square")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Darkroom.stripRaw)
                                Text(siblings.count == 1 ? "Other Version in Library" : "Other Versions in Library (\(siblings.count))")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Darkroom.stripRaw)
                            }
                            ForEach(Array(siblings.prefix(3))) { sib in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(sib.filename)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Darkroom.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(sib.filename)
                                    HStack(spacing: 5) {
                                        Text("\(sib.fileExtension) · \(String(format: "%.1f", sib.megapixels)) MP · \(ByteFmt.compact(sib.bytes))")
                                            .font(.system(size: 10).monospacedDigit())
                                            .foregroundStyle(Darkroom.textSecondary)
                                        if sib.isFavorite {
                                            Image(systemName: "heart.fill")
                                                .font(.system(size: 8.5))
                                                .foregroundStyle(.pink)
                                        }
                                        if sib.hasUserAdjustments {
                                            Text("Edited")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(Darkroom.warning)
                                        }
                                    }
                                    Text(PairingEngine.siblingComparisonNote(primary: item, sibling: sib))
                                        .font(.system(size: 10))
                                        .foregroundStyle(Darkroom.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if vm.activeCompareSibling?.id == sib.id {
                                        PillBadge(text: "Comparing in Loupe", color: Darkroom.keep)
                                    } else {
                                        Button("Compare Side by Side") {
                                            vm.openSiblingCompare(sib)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                                if sib.id != siblings.prefix(3).last?.id {
                                    Divider().overlay(Darkroom.border)
                                }
                            }
                            if siblings.count > 3 {
                                Text("+ \(siblings.count - 3) more")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Darkroom.textTertiary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.stripRaw.opacity(0.07)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.stripRaw.opacity(0.32), lineWidth: 0.75))
                    }

                    // Guardrails
                    if !item.guardrailWarnings.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Safety Guardrails", systemImage: "shield.lefthalf.filled")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Darkroom.warning)
                            FlowBadges(labels: item.guardrailWarnings, color: Darkroom.warning)
                            Text("Protected by default unless overridden in Review.")
                                .font(.system(size: 10))
                                .foregroundStyle(Darkroom.textSecondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.warning.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.warning.opacity(0.35), lineWidth: 0.75))
                    }

                    // Conditional Metadata Sync Preview (ONLY when JPEG survives and sync option is ON)
                    if item.rawPairKind == .separate &&
                        !item.metadataToSync.isEmpty &&
                        vm.executionOptions.syncMetadataOnSeparatePair &&
                        (dec == .undecided || dec == .stripRaw) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Will Sync to Surviving JPEG", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Darkroom.stripRaw)
                            FlowBadges(labels: item.metadataToSync.map(formatSyncLabel), color: Darkroom.stripRaw)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.stripRaw.opacity(0.08)))
                    }

                    // Specs
                    VStack(alignment: .leading, spacing: 6) {
                        Text("DETAILS")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(Darkroom.textTertiary)
                        specRow("Format", item.fileExtension)
                        if let profile = vm.provenance(for: item)?.colorProfile {
                            specRow("Color Profile", profile)
                        }
                        if item.pixelWidth > 0 {
                            specRow("Dimensions", "\(item.pixelWidth) × \(item.pixelHeight) (\(String(format: "%.1f", item.megapixels)) MP)")
                        }
                        if item.durationSec > 0 {
                            specRow("Duration", ByteFmt.duration(item.durationSec))
                            specRow("Bitrate", String(format: "%.1f Mbps", item.bitrateMbps))
                        }
                        if let q = item.unraidQualityScore {
                            specRow("A4000 Score", String(format: "%.1f / 100", q))
                        }
                        if item.category == .bursts {
                            specRow("Frames", "\(item.burstFrames.count) (\(String(format: "%.1fs", item.burstSpanSec)) span)")
                        }
                        if let d = item.creationDate {
                            specRow("Captured", d.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let dt = item.timeDeltaSec {
                            specRow("Pair Delta", String(format: "%.1fs", dt))
                        }
                        if !item.albums.isEmpty {
                            specRow("Albums", item.albums.map(\.title).joined(separator: ", "))
                        }
                        if let caption = item.caption, !caption.isEmpty {
                            specRow("Caption", caption)
                        }
                    }

                    // Explicit Decision Buttons
                    VStack(alignment: .leading, spacing: 6) {
                        Text("DECISION")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(Darkroom.textTertiary)
                        if item.category == .rawPlusJpeg {
                            decisionBtn("Keep Pair", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Strip RAW (Keep JPEG)", .stripRaw, item, Darkroom.stripRaw, key: "D")
                            decisionBtn("Move & Delete Pair", .archiveAndDelete, item, Darkroom.moveAndDelete, key: "R")
                            decisionBtn("Delete Both", .delete, item, Darkroom.delete, key: "X")
                        } else if item.category == .hugeVideos {
                            decisionBtn("Keep Video", .keep, item, Darkroom.keep, key: "F")
                            if !item.isProtectedVideoSubtypeForTranscode {
                                let est = vm.executionOptions.videoTranscodePreset.estimatedOutputBytes(for: item)
                                decisionBtn("Transcode → \(vm.executionOptions.videoTranscodePreset.summaryLabel) (~\(ByteFmt.compact(est)))", .transcodeVideo, item, Darkroom.downscale, key: "H")
                            }
                            decisionBtn("Move & Delete Video", .archiveAndDelete, item, Darkroom.moveAndDelete, key: "R")
                            decisionBtn("Delete Video", .delete, item, Darkroom.delete, key: "X")
                            decisionBtn("Export Copy (SHA-256)", .archiveOnly, item, Darkroom.stage)
                        } else if item.category == .largePhotos {
                            decisionBtn("Keep Original", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Downscale → \(vm.downscalePreset.format.label)", .downscale, item, Darkroom.downscale, key: "D")
                            decisionBtn("Move & Delete", .archiveAndDelete, item, Darkroom.moveAndDelete, key: "R")
                            decisionBtn("Delete Original", .delete, item, Darkroom.delete, key: "X")
                        } else if item.category == .standaloneRaw {
                            decisionBtn("Keep RAW", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Convert RAW → \(vm.downscalePreset.format.label)", .downscale, item, Darkroom.rawOnly, key: "D")
                            decisionBtn("Move & Delete RAW", .archiveAndDelete, item, Darkroom.moveAndDelete, key: "R")
                            decisionBtn("Delete RAW", .delete, item, Darkroom.delete, key: "X")
                        } else if item.category == .bursts {
                            decisionBtn("Keep Best · Del Rest", .keepBestDeleteRest, item, Darkroom.stage, key: "D")
                            decisionBtn("Keep All Frames", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Move & Delete Burst", .archiveAndDelete, item, Darkroom.moveAndDelete, key: "R")
                            decisionBtn("Delete Entire Burst (\(item.burstFrames.count))", .delete, item, Darkroom.delete, key: "X")
                        }
                        decisionBtn("Stage to Album", .stageAlbum, item, Darkroom.stage, key: "S")
                    }
                }
                .padding(14)
            } else {
                Text("No item selected")
                    .font(.system(size: 12))
                    .foregroundStyle(Darkroom.textTertiary)
                    .padding(24)
            }
        }
        .frame(minWidth: 244, idealWidth: 274, maxWidth: 325)
        .background(Darkroom.sidebar)
    }

    private func multiSelectionInspector(items: [MediaItem]) -> some View {
        let total = items.reduce(Int64(0)) { $0 + $1.totalBytes }
        let defaultReclaim = items.reduce(Int64(0)) { $0 + reclaimBytes(for: $1, decision: vm.effectiveDecision(for: $1)) }
        let kept = max(Int64(0), total - defaultReclaim)
        let nasCount = items.filter(\.allResourcesNasVerified).count
        let guardedCount = items.filter { $0.hasUserAdjustments || $0.isFavorite || $0.isLivePhoto || $0.isSharedOrSynced }.count
        let ids = items.map(\.id)
        let cat = vm.criteria.category
        let hasTranscodable = items.contains { $0.category == .hugeVideos && !$0.isProtectedVideoSubtypeForTranscode }
        let extCounts = Dictionary(grouping: items, by: \.fileExtension)
            .mapValues(\.count)
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map { "\($0.key) (\($0.value))" }
            .joined(separator: ", ")

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("BATCH SELECTION")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Darkroom.stripRaw)
                Text("\(items.count) items selected")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Darkroom.textPrimary)
                Text(extCounts)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Darkroom.textSecondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("TOTAL / EST. RECLAIM")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(Darkroom.textTertiary)
                    Spacer()
                    Text(ByteFmt.string(total))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(Darkroom.textPrimary)
                }
                SizeBreakdownBar(totalBytes: max(1, total), keepBytes: kept, reclaimColor: Darkroom.stripRaw, height: 7)
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Est. reclaimable")
                            .font(.system(size: 10))
                            .foregroundStyle(Darkroom.textTertiary)
                        Text(ByteFmt.string(defaultReclaim))
                            .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(Darkroom.stripRaw)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Kept / Est.")
                            .font(.system(size: 10))
                            .foregroundStyle(Darkroom.textTertiary)
                        Text(ByteFmt.string(kept))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Darkroom.textSecondary)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))

            VStack(alignment: .leading, spacing: 6) {
                Text("SUMMARY")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(Darkroom.textTertiary)
                specRow("NAS Match", "\(nasCount) / \(items.count)")
                if guardedCount > 0 {
                    specRow("Guarded", "\(guardedCount) (fav/edit/live)")
                }
                specRow("Formats", extCounts)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("BATCH DECISION")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(Darkroom.textTertiary)
                batchDecisionBtn("Keep All (\(items.count))", color: Darkroom.keep, key: "F") {
                    vm.setDecisionForItems(.keep, itemIds: ids)
                }
                if cat == .rawPlusJpeg {
                    batchDecisionBtn("Strip RAWs (\(items.count))", color: Darkroom.stripRaw, key: "D") {
                        vm.setDecisionForItems(.stripRaw, itemIds: ids)
                    }
                } else if cat == .largePhotos {
                    batchDecisionBtn("Downscale → \(vm.downscalePreset.format.label)", color: Darkroom.downscale, key: "D") {
                        vm.setDecisionForItems(.downscale, itemIds: ids)
                    }
                } else if cat == .standaloneRaw {
                    batchDecisionBtn("Convert RAW → \(vm.downscalePreset.format.label)", color: Darkroom.rawOnly, key: "D") {
                        vm.setDecisionForItems(.downscale, itemIds: ids)
                    }
                } else if cat == .bursts {
                    batchDecisionBtn("Keep Best · Del Rest", color: Darkroom.stage, key: "D") {
                        vm.setDecisionForItems(.keepBestDeleteRest, itemIds: ids)
                    }
                } else if cat == .hugeVideos && hasTranscodable {
                    batchDecisionBtn("Transcode → HEVC", color: Darkroom.downscale, key: "H") {
                        vm.setDecisionForItems(.transcodeVideo, itemIds: ids)
                    }
                }
                batchDecisionBtn("Move & Delete All", color: Darkroom.moveAndDelete, key: "R") {
                    vm.setDecisionForItems(.archiveAndDelete, itemIds: ids)
                }
                batchDecisionBtn("Delete All (\(items.count))", color: Darkroom.delete, key: "X") {
                    vm.setDecisionForItems(.delete, itemIds: ids)
                }
                batchDecisionBtn("Stage All to Album", color: Darkroom.stage, key: "S") {
                    vm.setDecisionForItems(.stageAlbum, itemIds: ids)
                }
                batchDecisionBtn("Clear Decisions", color: Darkroom.textSecondary, key: "E") {
                    vm.setDecisionForItems(.undecided, itemIds: ids)
                }
            }

            Button("Clear Selection (Esc)") {
                vm.clearMultiSelection()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
        .padding(14)
    }

    private func batchDecisionBtn(_ title: String, color: Color, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(color)
                Spacer()
                KeyCap(text: key, subtle: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(color.opacity(0.11)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(color.opacity(0.28), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private func nasHeading(item: MediaItem, isSep: Bool, fullyMatched: Bool) -> String {
        if fullyMatched && item.nasSha256 != nil { return "NAS Match · A4000 Indexed" }
        if fullyMatched { return "NAS Match (date + size)" }
        if isSep && item.nasBackupVerified { return "RAW on NAS · JPEG local" }
        return "Not matched on NAS"
    }

    private func reclaimBytes(for item: MediaItem, decision: CullDecision) -> Int64 {
        if decision == .undecided {
            return item.defaultReclaimableBytes(preset: vm.downscalePreset)
        }
        return item.reclaimableBytes(
            for: decision,
            preset: vm.downscalePreset,
            videoPreset: vm.executionOptions.videoTranscodePreset,
            keeperIds: vm.burstKeeperIds[item.id]
        )
    }

    private func formatSyncLabel(_ raw: String) -> String {
        if raw == "favorite" { return "Favorite" }
        if raw == "location" { return "Location" }
        if raw == "caption" { return "Caption" }
        if raw == "album" { return "1 Album" }
        if raw.hasPrefix("albums:") {
            let n = raw.dropFirst("albums:".count)
            return "\(n) Albums"
        }
        if raw.hasPrefix("keywords:") {
            let n = raw.dropFirst("keywords:".count)
            return "\(n) Keyword\(n == "1" ? "" : "s")"
        }
        return raw.capitalized
    }

    private func specRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k)
                .font(.system(size: 10.5))
                .foregroundStyle(Darkroom.textTertiary)
                .frame(width: 74, alignment: .leading)
            Text(v)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Darkroom.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private func decisionBtn(_ title: String, _ dec: CullDecision, _ item: MediaItem, _ color: Color, key: String? = nil) -> some View {
        let active = vm.effectiveDecision(for: item) == dec
        return Button {
            vm.setDecision(active ? .undecided : dec, for: item.id, advanceIfAppropriate: false)
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if active {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                } else if let key {
                    KeyCap(text: key, subtle: true)
                }
            }
            .foregroundStyle(active ? Color.black.opacity(0.92) : color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(active ? color : color.opacity(0.11)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(color.opacity(active ? 0 : 0.35), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}

struct FlowBadges: View {
    let labels: [String]
    let color: Color

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(labels, id: \.self) { lbl in
                    PillBadge(text: lbl, color: color)
                }
            }
        }
    }
}
