import PhotoSweepCore
import SwiftUI

struct SidebarView: View {
    @ObservedObject var vm: AppViewModel
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            // Library & Scan Header
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Darkroom.stripRaw)
                    Text("PhotoSweep")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Darkroom.textPrimary)
                    Spacer()
                    Circle()
                        .fill(vm.isAuthorized ? Darkroom.keep : Darkroom.warning)
                        .frame(width: 7, height: 7)
                }

                if vm.isScanning {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(vm.scanPhase)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Darkroom.textPrimary)
                            Spacer()
                            Text("\(Int((vm.scanFraction * 100).rounded()))%")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(Darkroom.stripRaw)
                        }
                        ProgressView(value: vm.scanFraction)
                            .tint(Darkroom.stripRaw)
                        Text(vm.scanDetail)
                            .font(.system(size: 10))
                            .foregroundStyle(Darkroom.textTertiary)
                            .lineLimit(1)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.elevated))
                } else {
                    Button {
                        vm.requestAuthAndScan()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: vm.isAuthorized ? "arrow.clockwise" : "lock.open.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(vm.isAuthorized ? (vm.snapshot == nil ? "Scan Library" : "Rescan Library") : "Allow Photos Access")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Darkroom.stripRaw)
                    .foregroundStyle(.black)
                }

                if vm.authStatus == .denied || vm.authStatus == .restricted {
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("Open Photos Privacy Settings", systemImage: "gear")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let err = vm.scanError {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundStyle(Darkroom.delete)
                        .lineLimit(3)
                }
            }
            .padding(14)

            Divider().overlay(Darkroom.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 5 Cleanup Buckets
                    VStack(alignment: .leading, spacing: 4) {
                        sectionHeader("CLEANUP")
                        ForEach(CleanupCategory.allCases) { cat in
                            categoryRow(cat)
                        }
                    }

                    // Review Status Quick Filter
                    VStack(alignment: .leading, spacing: 6) {
                        sectionHeader("REVIEW STATUS")
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                            ForEach(CullFilter.allCases) { cf in
                                let active = vm.criteria.cullFilter == cf
                                Button {
                                    vm.criteria.cullFilter = cf
                                } label: {
                                    Text(cf.label)
                                        .font(.system(size: 11, weight: active ? .semibold : .regular))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                        .foregroundStyle(active ? Darkroom.textPrimary : Darkroom.textSecondary)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(active ? Darkroom.elevated : Color.clear))
                                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active ? Darkroom.borderStrong : Darkroom.border, lineWidth: 0.75))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Collapsible Downscale & Thresholds
                    DisclosureGroup(isExpanded: $showSettings) {
                        VStack(alignment: .leading, spacing: 10) {
                            // Downscale Preset
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Downscale Target")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Darkroom.textSecondary)
                                Picker("", selection: $vm.downscalePreset.maxLongEdge) {
                                    Text("Orig").tag(Int?.none)
                                    Text("4096px").tag(Int?.some(4096))
                                    Text("3072px").tag(Int?.some(3072))
                                    Text("2048px").tag(Int?.some(2048))
                                }
                                .labelsHidden()
                                .controlSize(.small)

                                HStack(spacing: 6) {
                                    Picker("", selection: $vm.downscalePreset.format) {
                                        ForEach(DownscaleFormat.allCases) { f in
                                            Text(f.label).tag(f)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.segmented)
                                    .controlSize(.small)

                                    Picker("", selection: $vm.downscalePreset.quality) {
                                        Text("78%").tag(0.78)
                                        Text("85%").tag(0.85)
                                        Text("92%").tag(0.92)
                                    }
                                    .labelsHidden()
                                    .frame(width: 62)
                                    .controlSize(.mini)
                                }
                            }

                            // Burst Tuning
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Burst Detection")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Darkroom.textSecondary)
                                HStack {
                                    Text("Max gap")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Darkroom.textTertiary)
                                    Spacer()
                                    Picker("", selection: $vm.thresholds.burstMaxGapSec) {
                                        Text("1s").tag(1.0)
                                        Text("2s").tag(2.0)
                                        Text("3s").tag(3.0)
                                        Text("5s").tag(5.0)
                                    }
                                    .labelsHidden()
                                    .frame(width: 72)
                                    .controlSize(.mini)
                                }
                                HStack {
                                    Text("Min frames")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Darkroom.textTertiary)
                                    Spacer()
                                    Picker("", selection: $vm.thresholds.burstMinFrames) {
                                        Text("3").tag(3)
                                        Text("4").tag(4)
                                        Text("6").tag(6)
                                        Text("10").tag(10)
                                    }
                                    .labelsHidden()
                                    .frame(width: 72)
                                    .controlSize(.mini)
                                }
                                Text("Applies on next scan")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Darkroom.textTertiary)
                            }

                            // Unraid icloudpd NAS Status
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Image(systemName: vm.nasAvailable ? "externaldrive.connected.to.line.below.fill" : "externaldrive.badge.xmark")
                                        .font(.system(size: 10))
                                        .foregroundStyle(vm.nasAvailable ? Darkroom.nas : Darkroom.textTertiary)
                                    Text(vm.nasAvailable ? "Unraid NAS Ready" : "NAS Offline")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(vm.nasAvailable ? Darkroom.nas : Darkroom.textSecondary)
                                }
                                Text(vm.thresholds.nasPhotosPath)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(Darkroom.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let stats = vm.snapshot?.stats {
                                    Text("\(stats.nasBackedUpCount) items verified on NAS")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(Darkroom.textTertiary)
                                }
                                if let ai = vm.unraidIndexSummary {
                                    Text(ai)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(Darkroom.nas)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.card))

                            // Unraid Preview & Provenance Server
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(vm.mediaServerReachable ? Darkroom.keep : Darkroom.textTertiary)
                                        .frame(width: 6, height: 6)
                                    Text(vm.mediaServerReachable ? "Preview Server Ready" : "Preview Server")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(vm.mediaServerReachable ? Darkroom.keep : Darkroom.textSecondary)
                                    Spacer()
                                    if vm.mediaServerReachable && vm.mediaServerCachedCount > 0 {
                                        Text(ByteFmt.compact(vm.mediaServerCacheBytes))
                                            .font(.system(size: 9.5).monospacedDigit())
                                            .foregroundStyle(Darkroom.textTertiary)
                                    }
                                }
                                HStack(spacing: 4) {
                                    TextField("http://unraid.local:8791", text: $vm.thresholds.mediaServerURL)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10, design: .monospaced))
                                        .controlSize(.mini)
                                        .onSubmit {
                                            vm.testMediaServerConnection()
                                        }
                                    Button("Test") {
                                        vm.testMediaServerConnection()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                Toggle("Auto-warm on launch", isOn: $vm.thresholds.autoWarmOnLaunch)
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 10))
                                    .foregroundStyle(Darkroom.textSecondary)
                                if vm.mediaServerReachable && vm.mediaServerCachedCount > 0 {
                                    Text("\(vm.mediaServerCachedCount) cached on Unraid SSD")
                                        .font(.system(size: 9.5).monospacedDigit())
                                        .foregroundStyle(Darkroom.textTertiary)
                                }
                                if let warm = vm.mediaServerWarmStatus, warm.isRunning {
                                    HStack(spacing: 6) {
                                        ProgressView(value: warm.fraction)
                                            .tint(Darkroom.nas)
                                        Button("Stop") {
                                            vm.cancelServerWarm()
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                } else {
                                    Button(vm.isStartingServerWarm ? "Starting…" : "Warm Previews") {
                                        vm.startServerWarm()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .disabled(!vm.mediaServerReachable || vm.isStartingServerWarm)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Darkroom.card))
                        }
                        .padding(.top, 8)
                    } label: {
                        Text("TARGET & NAS")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Darkroom.textTertiary)
                    }
                }
                .padding(12)
            }

            if let idx = vm.indexerStatus,
               idx.available && (idx.isActive || ((idx.isCompleted || idx.isPartial) && idx.totalFiles > 0) || idx.status == "stalled" || idx.status == "paused" || idx.status == "disconnected" || idx.status == "error") {
                Divider().overlay(Darkroom.border)
                indexerTrackerBar(idx)
            }

            Divider().overlay(Darkroom.border)

            // Footer: Receipts & Demo Tag
            HStack {
                Button {
                    vm.showReceiptsSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 11))
                        Text("Receipts")
                            .font(.system(size: 11.5, weight: .medium))
                        if !vm.receipts.isEmpty {
                            Text("\(vm.receipts.count)")
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Darkroom.elevated))
                        }
                    }
                    .foregroundStyle(Darkroom.textSecondary)
                }
                .buttonStyle(.plain)

                Button {
                    vm.showShortcutsHelp = true
                } label: {
                    HStack(spacing: 4) {
                        KeyCap(text: "?", subtle: true)
                        Text("Keys")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Darkroom.textSecondary)
                }
                .buttonStyle(.plain)

                Spacer()

                if vm.streamDeckConnected {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Darkroom.keep)
                            .frame(width: 6, height: 6)
                        Text("Deck")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Darkroom.nas)
                    }
                    .help("Elgato Stream Deck + connected")
                }

                if vm.demoMode {
                    PillBadge(text: "DEMO", color: Darkroom.stage)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Darkroom.sidebar)
    }

    private func indexerTrackerBar(_ idx: MediaServerIndexerStatus) -> some View {
        let dotColor: Color = {
            switch idx.status {
            case "completed": return Darkroom.keep
            case "error": return Darkroom.delete
            case "partial", "stalled", "paused", "disconnected": return Darkroom.warning
            default: return idx.isCUDA ? Darkroom.nas : Darkroom.warning
            }
        }()

        let title: String = {
            switch idx.status {
            case "scanning": return "\(idx.shortDeviceLabel) Scanning"
            case "running": return "\(idx.shortDeviceLabel) Index"
            case "exporting": return "\(idx.shortDeviceLabel) Exporting"
            case "completed": return "\(idx.shortDeviceLabel) Indexed"
            case "partial": return "\(idx.shortDeviceLabel) Partial"
            case "stalled": return "Indexer Stalled"
            case "paused": return "Indexer Paused"
            case "disconnected": return "Indexer Offline"
            case "error": return "Indexer Error"
            default: return "\(idx.shortDeviceLabel) Index"
            }
        }()

        let rightBadge: String = {
            if idx.status == "scanning" { return "…" }
            if idx.status == "completed" { return "100%" }
            if idx.totalFiles > 0 {
                return String(format: "%.1f%%", idx.fraction * 100.0)
            }
            return "—"
        }()

        let leftDetail: String = {
            switch idx.status {
            case "scanning":
                return "\(idx.totalFiles.formatted()) found"
            case "exporting", "completed":
                return "\(idx.totalFiles.formatted()) files"
            default:
                return "\(idx.completedFiles.formatted()) / \(idx.totalFiles.formatted())"
            }
        }()

        let rightDetail: String = {
            switch idx.status {
            case "scanning":
                return "Walking NAS…"
            case "exporting":
                return "Writing JSON…"
            case "running":
                let rateText = idx.ratePerSec > 0 ? String(format: "%.1f/s", idx.ratePerSec) : nil
                if let rate = rateText, let eta = idx.formattedETA {
                    return "\(rate) · \(eta)"
                }
                return etaOrFallback(idx.formattedETA, rateText)
            case "completed":
                if let exact = idx.exactDupGroups, let near = idx.nearDupGroups {
                    return "\(exact) dup · \(near) near"
                }
                return "Index ready"
            case "partial":
                return idx.failedCount > 0 ? "\(idx.failedCount) failed" : "Partial"
            case "stalled":
                return "No heartbeat"
            case "paused":
                return "Checkpointed"
            case "disconnected":
                return "Reconnecting…"
            case "error":
                return "Check logs"
            default:
                return ""
            }
        }()

        var helpLines: [String] = [title]
        if !idx.deviceMode.isEmpty { helpLines.append("Device: \(idx.deviceMode)") }
        if idx.totalFiles > 0 {
            helpLines.append("Progress: \(idx.completedFiles.formatted()) / \(idx.totalFiles.formatted()) files")
        }
        if idx.failedCount > 0 {
            helpLines.append("Failed reads: \(idx.failedCount.formatted())")
        }
        if idx.ratePerSec > 0 {
            helpLines.append(String(format: "Throughput: %.2f files/s", idx.ratePerSec))
        }
        if let eta = idx.formattedETA { helpLines.append("ETA: \(eta)") }
        if let exact = idx.exactDupGroups, let near = idx.nearDupGroups {
            helpLines.append("Duplicates: \(exact) exact, \(near) near")
        }
        if let genAt = idx.indexGeneratedAt { helpLines.append("Last export: \(genAt)") }
        if let err = idx.error, !err.isEmpty { helpLines.append("Error: \(err)") }

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Darkroom.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(rightBadge)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(dotColor)
                    .fixedSize()
            }

            if idx.status == "scanning" {
                ProgressView()
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
                    .tint(dotColor)
            } else {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Darkroom.elevated)
                        Capsule()
                            .fill(dotColor)
                            .frame(width: max(idx.fraction > 0 ? 4 : 0, geo.size.width * idx.fraction))
                    }
                }
                .frame(height: 4.5)
            }

            HStack(spacing: 4) {
                Text(leftDetail)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Text(rightDetail)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.system(size: 9.5).monospacedDigit())
            .foregroundStyle(Darkroom.textTertiary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Darkroom.card))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Darkroom.border, lineWidth: 0.75))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .help(helpLines.joined(separator: "\n"))
    }

    private func etaOrFallback(_ eta: String?, _ rate: String?) -> String {
        if let eta { return "ETA \(eta)" }
        if let rate { return rate }
        return "Starting…"
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Darkroom.textTertiary)
            .padding(.horizontal, 4)
    }

    private func categoryRow(_ cat: CleanupCategory) -> some View {
        let active = vm.criteria.category == cat
        let count = vm.count(for: cat)
        let bytes = vm.bytes(for: cat)
        let accent: Color = {
            switch cat {
            case .rawPlusJpeg: return Darkroom.stripRaw
            case .hugeVideos: return Darkroom.delete
            case .largePhotos: return Darkroom.downscale
            case .bursts: return Darkroom.stage
            case .standaloneRaw: return Darkroom.rawOnly
            }
        }()

        return Button {
            vm.selectCategory(cat)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: cat.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? accent : Darkroom.textTertiary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(cat.title)
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Darkroom.textPrimary : Darkroom.textSecondary)
                        .lineLimit(1)
                    Text(ByteFmt.compact(bytes))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(active ? accent : Darkroom.textTertiary)
                }
                Spacer()
                if let idx = CleanupCategory.allCases.firstIndex(of: cat) {
                    KeyCap(text: "\(idx + 1)", subtle: true)
                }
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(active ? Darkroom.textPrimary : Darkroom.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(active ? Color.white.opacity(0.09) : Color.clear))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(active ? Darkroom.elevated : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(active ? accent.opacity(0.35) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
