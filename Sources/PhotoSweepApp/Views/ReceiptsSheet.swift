import PhotoSweepCore
import SwiftUI

struct ReceiptsSheet: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var expandedReceiptIds: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Action Receipts")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Darkroom.textPrimary)
                    Text("Saved locally to \(vm.receiptStore.receiptsDirectory.path)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Darkroom.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button {
                    vm.showReceiptsSheet = false
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Darkroom.textTertiary)
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(Darkroom.border)

            if vm.receipts.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(Darkroom.textTertiary)
                    Text("No receipts yet")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Darkroom.textSecondary)
                    Text("Run a Dry Run, Apply First Action, or live cleanup to record an audit trail.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Darkroom.textTertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(vm.receipts) { receipt in
                            let expanded = expandedReceiptIds.contains(receipt.id)
                            let priority = receipt.outcomes.filter { $0.status == .failed || $0.status == .skipped }
                            let applied = receipt.outcomes.filter { $0.status == .applied || $0.status == .simulated }
                            let visibleOutcomes = expanded ? receipt.outcomes : (priority + Array(applied.prefix(10)))

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    PillBadge(
                                        text: receipt.dryRun ? "DRY RUN" : (receipt.canary ? "FIRST ACTION" : "LIVE"),
                                        color: receipt.dryRun ? Darkroom.stage : Darkroom.keep,
                                        filled: true
                                    )
                                    Text(receipt.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Darkroom.textPrimary)
                                    Spacer()
                                    Text("\(receipt.appliedCount) ok · \(receipt.skippedCount) skipped · \(receipt.failedCount) failed")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(Darkroom.textSecondary)
                                    Text(ByteFmt.string(receipt.totalBytesReclaimed))
                                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                        .foregroundStyle(Darkroom.stripRaw)
                                }

                                ForEach(visibleOutcomes) { out in
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(out.status == .failed ? Darkroom.delete : (out.status == .skipped ? Darkroom.warning : Darkroom.keep))
                                            .frame(width: 6, height: 6)
                                            .padding(.top, 4)
                                        Text(out.action.shortLabel)
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(Darkroom.color(for: out.action))
                                            .frame(width: 58, alignment: .leading)
                                        Text(Darkroom.middleTruncate(out.filename, maxChars: 28))
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(Darkroom.textPrimary)
                                            .frame(width: 185, alignment: .leading)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(out.detail)
                                                .font(.system(size: 10))
                                                .foregroundStyle(Darkroom.textSecondary)
                                                .lineLimit(2)
                                            if let res = out.exportedResources, res.count > 1 {
                                                Text("\(res.count) SHA-256 verified files recorded")
                                                    .font(.system(size: 9.5, weight: .medium))
                                                    .foregroundStyle(Darkroom.nas)
                                            }
                                        }
                                        Spacer()
                                    }
                                }

                                if applied.count > 10 {
                                    Button(expanded ? "Show fewer applied outcomes" : "Show all \(receipt.outcomes.count) outcomes") {
                                        if expanded {
                                            expandedReceiptIds.remove(receipt.id)
                                        } else {
                                            expandedReceiptIds.insert(receipt.id)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Darkroom.stripRaw)
                                }
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 720, height: 520)
        .background(Darkroom.canvas)
    }
}
