import SwiftUI

struct ShortcutsSheet: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keyboard Shortcuts")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Darkroom.textPrimary)
                    Text("Zero wrist travel: left hand culls on home row, right hand navigates.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Darkroom.textSecondary)
                }
                Spacer()
                Button {
                    vm.showShortcutsHelp = false
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Darkroom.textTertiary)
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(Darkroom.border)

            // Visual Left-Hand / Right-Hand Keycap Map
            HStack(alignment: .top, spacing: 14) {
                groupCard(title: "LEFT HAND · CULL", accent: Darkroom.stripRaw) {
                    shortcutRow(["F"], "Keep (index homing key)", alias: "P")
                    shortcutRow(["D"], "Strip / Downscale / Convert / Best", alias: "Smart")
                    shortcutRow(["H"], "Transcode Video → HEVC", alias: "Videos")
                    shortcutRow(["R"], "Move & Delete (SHA-256)")
                    shortcutRow(["X"], "Delete (entire burst in Bursts)", alias: "⌫")
                    shortcutRow(["S"], "Stage to review album")
                    shortcutRow(["E"], "Clear decision", alias: "U")
                    shortcutRow(["Z"], "Undo last action", alias: "⌘Z")
                    shortcutRow(["T"], "Toggle keeper (Burst Loupe)")
                    shortcutRow(["V"], "Toggle Fit / 100% pixel zoom")
                }

                VStack(spacing: 14) {
                    groupCard(title: "RIGHT HAND · NAVIGATE", accent: Darkroom.stage) {
                        shortcutRow(["←", "→"], "Prev / Next item or burst frame", alias: "K / J")
                        shortcutRow(["[", "]"], "Prev / Next burst group", alias: "⌥←/→")
                        shortcutRow(["N"], "Jump to next undecided", alias: "⇧→")
                        shortcutRow(["Space"], "Open Loupe / Play / Zoom")
                        shortcutRow(["G"], "Toggle Grid ↔ Loupe", alias: "↩")
                    }

                    groupCard(title: "GLOBAL", accent: Darkroom.downscale) {
                        shortcutRow(["1–5"], "Switch criteria bucket", alias: "⌘1–5")
                        shortcutRow(["/"], "Focus search box", alias: "⌘F")
                        shortcutRow(["I"], "Toggle Inspector", alias: "⌘I")
                        shortcutRow(["⌘↩"], "Open Review & Apply sheet")
                        shortcutRow(["⌘A"], "Select all visible items", alias: "⌘/⇧Click")
                        shortcutRow(["Esc"], "Blur search / Close / Grid")
                        shortcutRow(["?"], "Toggle this cheat sheet")
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {
                PillBadge(text: "Safety", color: Darkroom.nas, icon: "shield.fill")
                Text("D is disabled on Videos so you never silently delete. Clear Queue preserves Keeps.")
                    .font(.system(size: 11))
                    .foregroundStyle(Darkroom.textSecondary)
                Spacer()
                Text("Press Esc to close")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Darkroom.textTertiary)
            }
        }
        .padding(20)
        .frame(width: 720, height: 520)
        .background(Darkroom.canvas)
    }

    private func groupCard<Content: View>(title: String, accent: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(accent)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))
    }

    private func shortcutRow(_ keys: [String], _ label: String, alias: String? = nil) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(keys, id: \.self) { k in
                    KeyCap(text: k)
                }
            }
            .frame(minWidth: 52, alignment: .leading)

            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Darkroom.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let alias {
                Text(alias)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Darkroom.textTertiary)
            }
        }
    }
}
