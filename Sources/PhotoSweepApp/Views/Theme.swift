import PhotoSweepCore
import SwiftUI

enum Darkroom {
    static let canvas = Color(red: 0.067, green: 0.075, blue: 0.094)       // #111318
    static let sidebar = Color(red: 0.086, green: 0.098, blue: 0.122)      // #16191F
    static let card = Color(red: 0.098, green: 0.114, blue: 0.141)         // #191D24
    static let elevated = Color(red: 0.137, green: 0.157, blue: 0.200)     // #232833
    static let border = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.16)

    static let textPrimary = Color(red: 0.93, green: 0.95, blue: 0.98)
    static let textSecondary = Color(red: 0.68, green: 0.72, blue: 0.79)
    static let textTertiary = Color(red: 0.56, green: 0.61, blue: 0.69)

    static let keep = Color(red: 0.16, green: 0.78, blue: 0.56)            // Emerald
    static let stripRaw = Color(red: 0.18, green: 0.83, blue: 0.75)        // Teal
    static let downscale = Color(red: 0.45, green: 0.52, blue: 0.98)       // Indigo
    static let stage = Color(red: 0.96, green: 0.66, blue: 0.22)           // Amber
    static let rawOnly = Color(red: 0.98, green: 0.52, blue: 0.24)         // Studio Orange
    static let warning = Color(red: 0.96, green: 0.62, blue: 0.08)         // Amber
    static let delete = Color(red: 0.94, green: 0.29, blue: 0.30)          // Crimson
    static let moveAndDelete = Color(red: 0.96, green: 0.42, blue: 0.22)   // Warm Orange-Red
    static let nas = Color(red: 0.35, green: 0.86, blue: 0.68)             // Mint

    static func color(for decision: CullDecision) -> Color {
        switch decision {
        case .keep: return keep
        case .stripRaw: return stripRaw
        case .downscale, .transcodeVideo: return downscale
        case .keepBestDeleteRest: return stage
        case .delete: return delete
        case .archiveAndDelete: return moveAndDelete
        case .archiveOnly, .stageAlbum: return stage
        case .undecided: return textSecondary
        }
    }

    static func middleTruncate(_ text: String, maxChars: Int = 34) -> String {
        guard text.count > maxChars, maxChars > 10 else { return text }
        let head = (maxChars - 1) / 2 + 2
        let tail = maxChars - 1 - head
        return "\(text.prefix(head))…\(text.suffix(tail))"
    }
}

struct PillBadge: View {
    let text: String
    let color: Color
    var icon: String? = nil
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(filled ? Color.black.opacity(0.92) : color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(filled ? color : color.opacity(0.15))
        )
        .overlay(
            Capsule()
                .strokeBorder(color.opacity(filled ? 0 : 0.35), lineWidth: 0.75)
        )
    }
}

struct AsyncAssetThumbnail: View {
    let assetId: String
    let seed: String
    let nasFallbackPath: String?
    let targetSize: CGSize
    let demoMode: Bool
    var contentMode: ContentMode = .fill
    var frameOffset: Int = 0
    var allowCloudOptIn: Bool = false

    @State private var image: NSImage?
    @State private var isInCloud: Bool = false
    @State private var forceCloud: Bool = false
    @State private var isLoading: Bool = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if demoMode {
                // Synchronous instant render in demo/snapshot mode so NSHostingView PNGs are always populated
                if let cg = MockLibraryGenerator.generateSyntheticThumbnail(seed: seed, size: targetSize, frameOffset: frameOffset) {
                    Image(nsImage: NSImage(cgImage: cg, size: targetSize))
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else {
                    placeholder
                }
            } else if isInCloud && !forceCloud {
                VStack(spacing: 6) {
                    Image(systemName: "icloud")
                        .font(.system(size: 18))
                        .foregroundStyle(Darkroom.textSecondary)
                    Text("iCloud Only")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Darkroom.textTertiary)
                    if allowCloudOptIn {
                        Button("Load") {
                            forceCloud = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Darkroom.elevated)
            } else {
                placeholder
            }
        }
        .clipped()
        .onChange(of: assetId) { _, _ in
            image = nil
            isInCloud = false
            forceCloud = false
        }
        .task(id: "\(assetId)_\(forceCloud)_\(Int(targetSize.width))") {
            if demoMode { return }
            isLoading = true
            let res = await ThumbnailService.shared.loadThumbnail(
                assetId: assetId,
                seed: seed,
                nasFallbackPath: nasFallbackPath,
                targetSize: targetSize,
                demoMode: false,
                allowNetwork: forceCloud,
                frameOffset: frameOffset
            )
            if !Task.isCancelled {
                self.image = res.image
                self.isInCloud = res.isInCloud
                self.isLoading = false
            }
        }
    }

    private var placeholder: some View {
        Rectangle()
            .fill(Darkroom.elevated)
            .overlay {
                if isLoading {
                    ProgressView().scaleEffect(0.55)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 16))
                        .foregroundStyle(Darkroom.textTertiary)
                }
            }
    }
}

struct SizeBreakdownBar: View {
    let totalBytes: Int64
    let keepBytes: Int64
    let reclaimColor: Color
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let safeTotal = max(Int64(1), totalBytes)
            let keepRatio = min(1.0, max(0.0, Double(keepBytes) / Double(safeTotal)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(reclaimColor.opacity(0.85))
                    .frame(width: geo.size.width)
                Capsule()
                    .fill(Darkroom.textSecondary.opacity(0.65))
                    .frame(width: max(3, geo.size.width * keepRatio))
            }
        }
        .frame(height: height)
    }
}
