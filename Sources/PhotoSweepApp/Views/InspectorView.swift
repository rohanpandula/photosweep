import PhotoSweepCore
import SwiftUI

struct InspectorView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        ScrollView {
            if let item = vm.selectedItem {
                VStack(alignment: .leading, spacing: 14) {
                    // Header
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.category.title.uppercased())
                            .font(.system(size: 9.5, weight: .bold))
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

                    // Size Breakdown Box
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("STORAGE BREAKDOWN")
                                .font(.system(size: 9.5, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(Darkroom.textTertiary)
                            Spacer()
                            Text(ByteFmt.string(item.totalBytes))
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundStyle(Darkroom.textPrimary)
                        }

                        SizeBreakdownBar(
                            totalBytes: max(1, item.totalBytes),
                            keepBytes: estimatedKeepBytes(item),
                            reclaimColor: Darkroom.stripRaw,
                            height: 7
                        )

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Reclaimable")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Darkroom.textTertiary)
                                Text(ByteFmt.string(item.defaultReclaimableBytes(preset: vm.downscalePreset)))
                                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(Darkroom.stripRaw)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("Kept / Est.")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Darkroom.textTertiary)
                                Text(ByteFmt.string(estimatedKeepBytes(item)))
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Darkroom.textSecondary)
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))

                    // Unraid icloudpd NAS Verification Box
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: item.nasBackupVerified ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(item.nasBackupVerified ? Darkroom.nas : Darkroom.warning)
                            Text(item.nasBackupVerified ? "Backed up on Unraid NAS" : "Not verified on NAS")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(item.nasBackupVerified ? Darkroom.nas : Darkroom.warning)
                        }
                        if let path = item.nasBackupPath {
                            Text(path)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(Darkroom.textTertiary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Button("Reveal in Finder") {
                                vm.revealInFinder(path: path)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        } else {
                            Text("Check icloudpd sync before deleting originals permanently.")
                                .font(.system(size: 10))
                                .foregroundStyle(Darkroom.textTertiary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder((item.nasBackupVerified ? Darkroom.nas : Darkroom.warning).opacity(0.28), lineWidth: 0.75))

                    // Guardrails
                    if !item.guardrailWarnings.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Safety Guardrails", systemImage: "shield.lefthalf.filled")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Darkroom.warning)
                            FlowBadges(labels: item.guardrailWarnings, color: Darkroom.warning)
                            Text("Skipped by default unless overridden in Apply Review.")
                                .font(.system(size: 10))
                                .foregroundStyle(Darkroom.textTertiary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.warning.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.warning.opacity(0.35), lineWidth: 0.75))
                    }

                    // Metadata Sync Preview (Separate RAW+JPEG)
                    if item.rawPairKind == .separate && !item.metadataToSync.isEmpty {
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
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(Darkroom.textTertiary)
                        specRow("Format", item.fileExtension)
                        if item.pixelWidth > 0 {
                            specRow("Dimensions", "\(item.pixelWidth) × \(item.pixelHeight) (\(String(format: "%.1f", item.megapixels)) MP)")
                        }
                        if item.durationSec > 0 {
                            specRow("Duration", ByteFmt.duration(item.durationSec))
                            specRow("Bitrate", String(format: "%.1f Mbps", item.bitrateMbps))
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
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(Darkroom.textTertiary)
                        if item.category == .rawPlusJpeg {
                            decisionBtn("Keep Pair", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Strip RAW (Keep JPEG)", .stripRaw, item, Darkroom.stripRaw, key: "D")
                            decisionBtn("Delete Both", .delete, item, Darkroom.delete, key: "X")
                        } else if item.category == .hugeVideos {
                            decisionBtn("Keep Video", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Archive Only (SHA-256)", .archiveOnly, item, Darkroom.stage)
                            decisionBtn("Archive + Delete", .archiveAndDelete, item, Darkroom.delete, key: "R")
                            decisionBtn("Delete Video", .delete, item, Darkroom.delete, key: "X")
                        } else if item.category == .largePhotos {
                            decisionBtn("Keep Original", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Downscale → \(vm.downscalePreset.format.label)", .downscale, item, Darkroom.downscale, key: "D")
                            decisionBtn("Delete Original", .delete, item, Darkroom.delete, key: "X")
                        } else if item.category == .standaloneRaw {
                            decisionBtn("Keep RAW", .keep, item, Darkroom.keep, key: "F")
                            decisionBtn("Convert RAW → \(vm.downscalePreset.format.label)", .downscale, item, Darkroom.rawOnly, key: "D")
                            decisionBtn("Delete RAW", .delete, item, Darkroom.delete, key: "X")
                        } else if item.category == .bursts {
                            decisionBtn("Keep Picked & Delete Rest", .delete, item, Darkroom.stage, key: "W")
                            decisionBtn("Keep All Frames", .keep, item, Darkroom.keep, key: "F")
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
        .frame(minWidth: 240, idealWidth: 268, maxWidth: 320)
        .background(Darkroom.sidebar)
    }

    private func estimatedKeepBytes(_ item: MediaItem) -> Int64 {
        switch item.category {
        case .rawPlusJpeg: return item.companionBytes
        case .hugeVideos: return 0
        case .largePhotos, .standaloneRaw: return vm.downscalePreset.estimatedOutputBytes(for: item)
        case .bursts: return item.burstFrames.filter(\.isSuggestedKeep).reduce(Int64(0)) { $0 + $1.bytes }
        }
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
                Spacer()
                if active {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                } else if let key {
                    KeyCap(text: key, subtle: true)
                }
            }
            .foregroundStyle(active ? Color.black.opacity(0.9) : color)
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
