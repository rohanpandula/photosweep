import AppKit
import PhotoSweepCore
import SwiftUI

struct ApplyQueueSheet: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let q = vm.queueSummary

        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review & Apply Queue")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Darkroom.textPrimary)
                    Text("Every deletion moves originals to Apple Photos Recently Deleted (30-day safety net).")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Darkroom.textSecondary)
                }
                Spacer()
                Button {
                    vm.showApplySheet = false
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Darkroom.textTertiary)
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(Darkroom.border)

            if vm.isApplying {
                applyingProgressView
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // Totals Row
                        HStack(spacing: 10) {
                            summaryMetric("Queued Actions", "\(q.totalQueuedActions)", Darkroom.textPrimary)
                            summaryMetric("Est. Reclaimed", ByteFmt.compact(q.estimatedBytesReclaimed), Darkroom.stripRaw)
                            summaryMetric("NAS Verified", "\(q.nasBackedUpQueuedCount)", Darkroom.nas)
                            summaryMetric("Not on NAS", "\(q.notBackedUpQueuedCount)", q.notBackedUpQueuedCount > 0 ? Darkroom.warning : Darkroom.textTertiary)
                        }

                        // Action Breakdown Grid
                        HStack(spacing: 8) {
                            if q.stripRawCount > 0 { PillBadge(text: "Strip RAW: \(q.stripRawCount)", color: Darkroom.stripRaw) }
                            if q.downscaleCount > 0 { PillBadge(text: "Downscale: \(q.downscaleCount)", color: Darkroom.downscale) }
                            if q.burstFrameDeleteCount > 0 { PillBadge(text: "Burst Frames: \(q.burstFrameDeleteCount)", color: Darkroom.stage) }
                            if q.deleteCount > 0 { PillBadge(text: "Delete: \(q.deleteCount)", color: Darkroom.delete) }
                            if q.archiveOnlyCount + q.archiveAndDeleteCount > 0 {
                                PillBadge(text: "Archive: \(q.archiveOnlyCount + q.archiveAndDeleteCount)", color: Darkroom.stage)
                            }
                            if q.stageAlbumCount > 0 { PillBadge(text: "Stage: \(q.stageAlbumCount)", color: Darkroom.stage) }
                        }

                        // Guardrails & Options
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Sync Favorite, GPS, Caption, Keywords & Albums to JPEG before dropping separate RAW", isOn: $vm.executionOptions.syncMetadataOnSeparatePair)
                            Toggle("Include user-edited items (\(q.skippedEditedCount) queued)", isOn: $vm.executionOptions.allowEdited)
                            Toggle("Allow downscaling Live Photos (drops motion video)", isOn: $vm.executionOptions.allowLivePhotos)

                            HStack(spacing: 10) {
                                Text("Stage Album:")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Darkroom.textSecondary)
                                    .frame(width: 110, alignment: .leading)
                                TextField("PhotoSweep Review", text: $vm.executionOptions.stageAlbumName)
                                    .textFieldStyle(.roundedBorder)
                            }

                            folderPickerRow(
                                label: "RAW/Orig Backup:",
                                url: vm.executionOptions.backupDirectory,
                                placeholder: "Optional — keep extra local copy before replace",
                                onPick: { vm.executionOptions.backupDirectory = $0 },
                                onClear: { vm.executionOptions.backupDirectory = nil }
                            )

                            folderPickerRow(
                                label: "Video Archive Dir:",
                                url: vm.executionOptions.archiveDirectory,
                                placeholder: "Required for Archive actions (SHA-256 verified)",
                                onPick: { vm.executionOptions.archiveDirectory = $0 },
                                onClear: { vm.executionOptions.archiveDirectory = nil }
                            )
                        }
                        .font(.system(size: 11.5))
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))

                        // Shared Library / Replace Disclosure
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(Darkroom.warning)
                                .font(.system(size: 12))
                            Text("For Stacked RAW+JPEG stripping and Large Photo downscaling, PhotoSweep creates and verifies the replacement asset (preserving dates, GPS, metadata, and album memberships), then batches deletes in chunks of 25 so macOS shows one confirmation sheet per chunk. Replacement assets receive new UUIDs.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Darkroom.textSecondary)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.warning.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.warning.opacity(0.28), lineWidth: 0.75))

                        // Post-run Receipt Preview
                        if let receipt = vm.lastReceipt {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    PillBadge(text: receipt.dryRun ? "DRY RUN" : (receipt.canary ? "CANARY" : "LIVE"), color: receipt.dryRun ? Darkroom.stage : Darkroom.keep, filled: true)
                                    Text("\(receipt.appliedCount) ok · \(receipt.skippedCount) skipped · \(receipt.failedCount) failed")
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(Darkroom.textPrimary)
                                    Spacer()
                                    Text(ByteFmt.string(receipt.totalBytesReclaimed))
                                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                        .foregroundStyle(Darkroom.stripRaw)
                                }
                                ForEach(receipt.outcomes.prefix(2)) { out in
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(out.status == .failed ? Darkroom.delete : (out.status == .skipped ? Darkroom.warning : Darkroom.keep))
                                            .frame(width: 6, height: 6)
                                        Text(Darkroom.middleTruncate(out.filename, maxChars: 28))
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(Darkroom.textPrimary)
                                        Text(out.detail)
                                            .font(.system(size: 10))
                                            .foregroundStyle(Darkroom.textTertiary)
                                            .lineLimit(1)
                                    }
                                }
                                if receipt.outcomes.count > 2 {
                                    Button("View all \(receipt.outcomes.count) outcomes in Receipts →") {
                                        vm.showApplySheet = false
                                        vm.showReceiptsSheet = true
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Darkroom.stripRaw)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                        }
                    }
                }

                Divider().overlay(Darkroom.border)

                // Footer Action Buttons
                HStack(spacing: 10) {
                    Button("Clear Queue") {
                        vm.clearQueue()
                    }
                    .buttonStyle(.bordered)
                    .disabled(q.totalQueuedActions == 0)

                    Spacer()

                    Button {
                        Task { await vm.runExecution(dryRun: true, canary: false) }
                    } label: {
                        Label("Dry Run", systemImage: "play.square")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Darkroom.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.elevated))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Darkroom.borderStrong, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(q.totalQueuedActions == 0)

                    Button {
                        Task { await vm.runExecution(dryRun: false, canary: true) }
                    } label: {
                        Label("Canary (1 Item)", systemImage: "1.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.black.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.stage))
                    }
                    .buttonStyle(.plain)
                    .disabled(q.totalQueuedActions == 0)

                    Button {
                        Task { await vm.runExecution(dryRun: false, canary: false) }
                    } label: {
                        Label("Apply All (\(q.totalQueuedActions))", systemImage: "bolt.shield.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.delete))
                    }
                    .buttonStyle(.plain)
                    .disabled(q.totalQueuedActions == 0)
                }
            }
        }
        .padding(20)
        .frame(width: 720, height: 600)
        .background(Darkroom.canvas)
    }

    private var applyingProgressView: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView(value: vm.applyFraction)
                .tint(Darkroom.stripRaw)
                .frame(maxWidth: 460)
            Text("\(Int((vm.applyFraction * 100).rounded()))%")
                .font(.system(size: 26, weight: .bold).monospacedDigit())
                .foregroundStyle(Darkroom.stripRaw)
            Text(vm.applyDetail)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Darkroom.textPrimary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Text("Keep PhotoSweep open. Originals are only moved to Recently Deleted after replacement or SHA-256 verification succeeds.")
                .font(.system(size: 11))
                .foregroundStyle(Darkroom.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summaryMetric(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Darkroom.textTertiary)
            Text(value)
                .font(.system(size: 18, weight: .bold).monospacedDigit())
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))
    }

    private func folderPickerRow(
        label: String,
        url: URL?,
        placeholder: String,
        onPick: @escaping (URL) -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Darkroom.textSecondary)
                .frame(width: 110, alignment: .leading)
            Text(url?.path ?? placeholder)
                .font(.system(size: 10.5, design: url == nil ? .default : .monospaced))
                .foregroundStyle(url == nil ? Darkroom.textTertiary : Darkroom.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(Darkroom.elevated))
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                if panel.runModal() == .OK, let picked = panel.url {
                    onPick(picked)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if url != nil {
                Button("Clear", action: onClear)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Darkroom.textTertiary)
            }
        }
    }
}
