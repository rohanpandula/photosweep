import AppKit
import PhotoSweepCore
import SwiftUI

struct ApplyQueueSheet: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let previewOpts: ActionExecutionOptions = {
            var o = vm.executionOptions
            o.dryRun = false
            o.canary = false
            o.downscalePreset = vm.downscalePreset
            return o
        }()
        let plan = FilterSortEngine.buildExecutionPlan(
            items: vm.allItems,
            decisions: vm.decisions,
            burstKeeperIds: vm.burstKeeperIds,
            options: previewOpts
        )
        let firstAction = plan.actions.first
        let nasMatchedCount = plan.actions.filter { $0.item.allResourcesNasVerified }.count
        let freeDiskBytes = PathValidator.availableDiskBytes(at: FileManager.default.temporaryDirectory)
        let needsMoveDir = plan.actions.contains {
            $0.decision == .archiveAndDelete ||
            $0.decision == .archiveOnly ||
            ($0.decision == .transcodeVideo && vm.executionOptions.videoTranscodePreset.requireArchiveBeforeReplace)
        }
        let missingMoveDir = needsMoveDir && vm.executionOptions.archiveDirectory == nil
        let hasVideoTranscode = plan.actions.contains { $0.decision == .transcodeVideo }

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review & Apply Queue")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Darkroom.textPrimary)
                    Text("Live plan computed from your current decisions, guardrails, and options.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Darkroom.textSecondary)
                }
                Spacer()
                Button {
                    guard !vm.isApplying else { return }
                    vm.showApplySheet = false
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Darkroom.textTertiary.opacity(vm.isApplying ? 0.35 : 1.0))
                }
                .buttonStyle(.plain)
                .disabled(vm.isApplying)
            }

            Divider().overlay(Darkroom.border)

            if vm.isApplying {
                applyingProgressView
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // Interrupted Run Resume Banner
                        if let journal = vm.pendingJournal, journal.hasIncompleteWork {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.clockwise.circle.fill")
                                    .foregroundStyle(Darkroom.stage)
                                    .font(.system(size: 16))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Interrupted run found (\(journal.committedCount) done · \(journal.pendingCount) remaining)")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Darkroom.textPrimary)
                                    Text("Resuming skips already-exported files and created replacements so nothing is duplicated.")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Darkroom.textSecondary)
                                }
                                Spacer()
                                Button("Resume") {
                                    Task { await vm.runExecution(dryRun: false, canary: journal.canary, resumeJournal: journal) }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Darkroom.stage)
                                .foregroundStyle(.black)
                                .controlSize(.small)
                                Button("Discard") {
                                    vm.discardPendingJournal()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.stage.opacity(0.12)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.stage.opacity(0.4), lineWidth: 0.75))
                        }

                        // Live Plan Totals Row
                        HStack(spacing: 10) {
                            summaryMetric("Executable", "\(plan.actions.count)", Darkroom.textPrimary)
                            summaryMetric("Est. Reclaimed", ByteFmt.compact(plan.estimatedBytesReclaimed), Darkroom.stripRaw)
                            summaryMetric("Skipped / Prot.", "\(plan.skippedOutcomes.count)", plan.skippedOutcomes.isEmpty ? Darkroom.textTertiary : Darkroom.warning)
                            summaryMetric("Local Free", freeDiskBytes.map(ByteFmt.compact) ?? "—", (freeDiskBytes ?? .max) < Int64(vm.executionOptions.minLocalFreeDiskGB) * 1_000_000_000 ? Darkroom.delete : Darkroom.nas)
                        }

                        // Skipped / Protected Summary
                        if !plan.skippedOutcomes.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Skipped or protected (\(plan.skippedOutcomes.count)):")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Darkroom.warning)
                                ForEach(plan.skippedOutcomes.prefix(2)) { sk in
                                    Text("• \(Darkroom.middleTruncate(sk.filename, maxChars: 28)) — \(sk.detail)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Darkroom.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.warning.opacity(0.08)))
                        }

                        if missingMoveDir {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.badge.questionmark")
                                    .foregroundStyle(Darkroom.warning)
                                Text("Select an archive folder below (e.g. /Volumes/Media/PhotoSweep-Archive) before running live.")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Darkroom.warning)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.warning.opacity(0.10)))
                        }

                        // Guardrails & Options
                        VStack(alignment: .leading, spacing: 7) {
                            Toggle("Sync Favorite, GPS, Caption, Keywords & Albums to JPEG before dropping separate RAW", isOn: $vm.executionOptions.syncMetadataOnSeparatePair)
                            Toggle("Include user-edited items", isOn: $vm.executionOptions.allowEdited)
                            Toggle("Allow downscaling Live Photos (drops motion video)", isOn: $vm.executionOptions.allowLivePhotos)
                            Toggle("Allow Shared / Synced Library assets (off by default — affects other people)", isOn: $vm.executionOptions.allowSharedAssets)

                            if hasVideoTranscode {
                                HStack(spacing: 10) {
                                    Text("Video HEVC:")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Darkroom.textSecondary)
                                        .frame(width: 110, alignment: .leading)
                                    Picker("", selection: $vm.executionOptions.videoTranscodePreset.resolutionCap) {
                                        ForEach(VideoTranscodePreset.ResolutionCap.allCases) { cap in
                                            Text(cap.label).tag(cap)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.segmented)
                                    .frame(width: 190)
                                    Toggle("Archive original first", isOn: $vm.executionOptions.videoTranscodePreset.requireArchiveBeforeReplace)
                                        .font(.system(size: 11))
                                }
                            }

                            HStack(spacing: 10) {
                                Text("Batch / Album:")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Darkroom.textSecondary)
                                    .frame(width: 110, alignment: .leading)
                                Picker("", selection: $vm.executionOptions.maxBatchSize) {
                                    Text("10 / prompt").tag(10)
                                    Text("25 / prompt").tag(25)
                                    Text("50 / prompt").tag(50)
                                    Text("100 / prompt").tag(100)
                                }
                                .labelsHidden()
                                .frame(width: 115)
                                .controlSize(.small)
                                TextField("PhotoSweep Review", text: $vm.executionOptions.stageAlbumName)
                                    .textFieldStyle(.roundedBorder)
                            }

                            folderPickerRow(
                                label: "RAW/Orig Backup:",
                                url: vm.executionOptions.backupDirectory,
                                placeholder: "Optional — keep extra copy before replace",
                                onPick: { vm.executionOptions.backupDirectory = $0 },
                                onClear: { vm.executionOptions.backupDirectory = nil }
                            )

                            folderPickerRow(
                                label: "Archive Dir:",
                                url: vm.executionOptions.archiveDirectory,
                                placeholder: "Use dedicated folder (e.g. PhotoSweep-Archive)",
                                onPick: { vm.executionOptions.archiveDirectory = $0 },
                                onClear: { vm.executionOptions.archiveDirectory = nil }
                            )
                        }
                        .font(.system(size: 11.5))
                        .padding(11)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))

                        // Honest iCloud / Replacement / Unraid Disclosure
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(Darkroom.warning)
                                .font(.system(size: 12))
                            Text("Recently Deleted 30-day recovery requires free iCloud storage quota. Replacements create new UUIDs (People, Memories & Shared Albums do not transfer). With Unraid icloudpd auto_delete=false, originals remain on NAS while new derivatives download alongside them. NAS matched on \(nasMatchedCount)/\(plan.actions.count) action(s).")
                                .font(.system(size: 10))
                                .foregroundStyle(Darkroom.textSecondary)
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.warning.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.warning.opacity(0.28), lineWidth: 0.75))

                        // Post-run Receipt Preview (cleared automatically on any decision/option edit)
                        if let receipt = vm.lastReceipt {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    PillBadge(text: receipt.dryRun ? "DRY RUN" : (receipt.canary ? "FIRST ACTION" : "LIVE"), color: receipt.dryRun ? Darkroom.stage : Darkroom.keep, filled: true)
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
                                            .foregroundStyle(Darkroom.textSecondary)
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
                            .padding(9)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                        }
                    }
                }

                Divider().overlay(Darkroom.border)

                if let first = firstAction {
                    Text("First action target: \(first.decision.label) on \(Darkroom.middleTruncate(first.item.filename, maxChars: 48))\(first.item.category == .bursts ? " (1 frame only)" : "")")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Darkroom.textTertiary)
                        .lineLimit(1)
                }

                // Footer Action Buttons
                HStack(spacing: 8) {
                    Menu {
                        Button("Clear Pending Actions (Keep stays)") {
                            vm.clearQueue()
                        }
                        Divider()
                        Button("Reset All Decisions (incl. Keeps)", role: .destructive) {
                            vm.resetAllDecisions()
                        }
                    } label: {
                        Text("Clear…")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .frame(width: 78)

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
                    .disabled(plan.actions.isEmpty)

                    Button {
                        Task { await vm.runExecution(dryRun: false, canary: true) }
                    } label: {
                        let disabled = plan.actions.isEmpty || missingMoveDir
                        Label("Apply First Action", systemImage: "1.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(disabled ? Darkroom.textTertiary : Color.black.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(disabled ? Darkroom.elevated : Darkroom.stage))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(disabled ? Darkroom.border : Color.clear, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(plan.actions.isEmpty || missingMoveDir)

                    Button {
                        Task { await vm.runExecution(dryRun: false, canary: false) }
                    } label: {
                        let disabled = plan.actions.isEmpty || missingMoveDir
                        Label("Apply All (\(plan.actions.count))", systemImage: "bolt.shield.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(disabled ? Darkroom.textTertiary : Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(disabled ? Darkroom.elevated : Darkroom.delete))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(disabled ? Darkroom.border : Color.clear, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(plan.actions.isEmpty || missingMoveDir)
                }
            }
        }
        .padding(20)
        .frame(width: 720, height: 680)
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
            Text("Progress is journaled per asset. Originals are only deleted after replacement or atomic SHA-256 verification succeeds.")
                .font(.system(size: 11))
                .foregroundStyle(Darkroom.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button {
                vm.requestPauseAfterBatch()
            } label: {
                Label(vm.pauseRequested ? "Pausing After Current Batch…" : "Pause After Current Batch", systemImage: "pause.circle")
            }
            .buttonStyle(.bordered)
            .disabled(vm.pauseRequested)
            .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summaryMetric(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.system(size: 10, weight: .bold))
                .tracking(0.5)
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
                    .foregroundStyle(Darkroom.textSecondary)
            }
        }
    }
}
