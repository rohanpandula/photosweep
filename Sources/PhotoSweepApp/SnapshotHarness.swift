import AppKit
import AVFoundation
import Foundation
import PhotoSweepCore
import SwiftUI

/// Renders all modified view states (including transient scanning/apply progress and narrow widths)
/// strictly from synthetic `MockLibraryGenerator` data into PNGs. NEVER accesses PhotoKit or real files.
@MainActor
enum SnapshotHarness {
    static func run(outputDirectory: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let tmpStore = fm.temporaryDirectory.appendingPathComponent("photosweep_snapstore_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpStore) }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        func makeVM() -> AppViewModel {
            let vm = AppViewModel(demoMode: true, storeDirectory: tmpStore)
            vm.decisions["mock-raw-1"] = .stripRaw
            vm.decisions["mock-raw-6"] = .stripRaw
            vm.decisions["pair:mock-raw-3"] = .stripRaw
            vm.decisions["mock-vid-1"] = .archiveAndDelete
            vm.decisions["mock-lp-1"] = .downscale
            return vm
        }

        // 1. RAW + JPEG Grid (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.rawPlusJpeg)
            vm.viewMode = .grid
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("01_raw_jpeg_grid_1440x900.png"))
        }

        // 2. Separate RAW + JPEG Side-by-Side Loupe (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.rawPlusJpeg)
            vm.selectedItemId = "pair:mock-raw-3"
            vm.viewMode = .loupe
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("02_raw_jpeg_loupe_sidebyside_1440x900.png"))
        }

        // 3. Huge Videos Grid (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.hugeVideos)
            vm.viewMode = .grid
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("03_huge_videos_grid_1440x900.png"))
        }

        // 4. Large Photos Downscale Grid (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.largePhotos)
            vm.viewMode = .grid
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("04_large_photos_downscale_1440x900.png"))
        }

        // 5. Bursts Culler Loupe + Filmstrip (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.bursts)
            if let nb = vm.filteredItems.first(where: { $0.burstKind == .nativeAppleBurst }) {
                vm.selectedItemId = nb.id
                vm.selectedBurstFrameId = nb.burstFrames[4].id
                vm.setDecision(.keepBestDeleteRest, for: nb.id, advanceIfAppropriate: false)
            }
            vm.viewMode = .loupe
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("05_bursts_culler_1440x900.png"))
        }

        // 6. Transient Scanning Progress State (1440x900)
        do {
            let vm = makeVM()
            vm.isScanning = true
            vm.scanPhase = "Hunting bursts"
            vm.scanFraction = 0.62
            vm.scanDetail = "Expanding 48 native bursts & clustering rapid-fire shots…"
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("06_scanning_transient_1440x900.png"))
        }

        // 7. Apply Queue Sheet (720x680)
        do {
            let vm = makeVM()
            vm.decisions["mock-raw-2"] = .stripRaw // edited item to show guardrail count
            vm.lastReceipt = MockLibraryGenerator.makeSampleReceipts().first
            render(ApplyQueueSheet(vm: vm).preferredColorScheme(.dark), size: CGSize(width: 720, height: 680), to: outputDirectory.appendingPathComponent("07_apply_sheet_720x680.png"))
        }

        // 8. Transient Active Apply Progress State (720x680)
        do {
            let vm = makeVM()
            vm.isApplying = true
            vm.applyFraction = 0.44
            vm.applyDetail = "Downscaling 2026-06-23_Portra400_120mm_Flatbed_Master_Scan_0002.TIF → HEIC (EXIF/GPS preserved)…"
            render(ApplyQueueSheet(vm: vm).preferredColorScheme(.dark), size: CGSize(width: 720, height: 680), to: outputDirectory.appendingPathComponent("08_apply_progress_720x680.png"))
        }

        // 9. Narrow Width Layout (1024x768)
        do {
            let vm = makeVM()
            vm.selectCategory(.rawPlusJpeg)
            vm.showInspector = false
            vm.viewMode = .grid
            render(ContentView(vm: vm), size: CGSize(width: 1024, height: 768), to: outputDirectory.appendingPathComponent("09_narrow_width_1024x768.png"))
        }

        // 10. Receipts Sheet (720x500)
        do {
            let vm = makeVM()
            render(ReceiptsSheet(vm: vm).preferredColorScheme(.dark), size: CGSize(width: 720, height: 500), to: outputDirectory.appendingPathComponent("10_receipts_sheet_720x500.png"))
        }

        // 11. Keyboard Shortcuts Cheat Sheet (720x520)
        do {
            let vm = makeVM()
            render(ShortcutsSheet(vm: vm).preferredColorScheme(.dark), size: CGSize(width: 720, height: 520), to: outputDirectory.appendingPathComponent("11_shortcuts_sheet_720x520.png"))
        }

        // 12. RAW Only Grid (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.standaloneRaw)
            vm.decisions["mock-sraw-1"] = .downscale
            vm.decisions["mock-sraw-2"] = .downscale
            vm.viewMode = .grid
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("12_raw_only_grid_1440x900.png"))
        }

        // 13. Native AVPlayerView Smoke Snapshot (1440x900)
        do {
            let playerView = NativeVideoPlayerView(player: AVPlayer())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            render(playerView, size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("13_video_loupe_player_1440x900.png"))
        }

        // 14. Multi-Selection + Smart Batches (1440x900)
        do {
            let vm = makeVM()
            vm.decisions.removeValue(forKey: "mock-lp-1")
            vm.selectCategory(.largePhotos)
            vm.viewMode = .grid
            vm.selectedItemIds = ["mock-lp-0", "mock-lp-1", "mock-lp-2"]
            vm.selectedItemId = "mock-lp-0"
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("14_multi_select_batch_1440x900.png"))
        }

        // 15. Sibling Version Side-by-Side Loupe Compare (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.largePhotos)
            if let tiff = vm.filteredItems.first(where: { $0.id == "mock-lp-0" }),
               let sib = tiff.relatedVersions.first {
                vm.selectedItemId = tiff.id
                vm.openSiblingCompare(sib)
            }
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("15_sibling_compare_loupe_1440x900.png"))
        }

        // 16. Startup Server Pre-Warm Banner (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.largePhotos)
            vm.mediaServerReachable = true
            vm.showStartupWarmBanner = true
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("16_server_warm_banner_1440x900.png"))
        }

        // 17. Active Server Warm Progress Strip (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.largePhotos)
            vm.mediaServerReachable = true
            vm.mediaServerWarmStatus = MediaServerWarmStatus(
                jobId: "demo-warm",
                status: "running",
                total: 44573,
                processed: 18420,
                cachedHits: 12100,
                generated: 6320,
                failed: 0,
                cacheBytes: 1_420_000_000,
                ratePerSec: 18.4
            )
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("17_server_warm_progress_1440x900.png"))
        }

        // 18. Bottom-Left Live RTX A4000 Indexer Progress Bar (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.largePhotos)
            vm.selectedItemId = "mock-lp-0"
            vm.mediaServerReachable = true
            vm.indexerStatus = MediaServerIndexerStatus(
                available: true,
                status: "running",
                totalFiles: 230711,
                cachedAtStart: 35328,
                todoTotal: 195383,
                processedInRun: 2092,
                completedFiles: 37420,
                ratePerSec: 7.8,
                etaSeconds: 24720,
                deviceMode: "cuda:NVIDIA RTX A4000",
                gpuName: "NVIDIA RTX A4000",
                updatedAt: Date().timeIntervalSince1970
            )
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("18_sidebar_indexer_running_1440x900.png"))
        }

        // 19. Bottom-Left Indexer Bar Narrow Width (1024x768)
        do {
            let vm = makeVM()
            vm.selectCategory(.largePhotos)
            vm.showInspector = false
            vm.mediaServerReachable = true
            vm.indexerStatus = MediaServerIndexerStatus(
                available: true,
                status: "running",
                totalFiles: 230711,
                cachedAtStart: 35328,
                todoTotal: 195383,
                processedInRun: 2092,
                completedFiles: 37420,
                ratePerSec: 7.8,
                etaSeconds: 24720,
                deviceMode: "cuda:NVIDIA RTX A4000",
                gpuName: "NVIDIA RTX A4000",
                updatedAt: Date().timeIntervalSince1970
            )
            render(ContentView(vm: vm), size: CGSize(width: 1024, height: 768), to: outputDirectory.appendingPathComponent("19_sidebar_indexer_narrow_1024x768.png"))
        }

        // 20. Bottom-Left Indexer Completed State (1440x900)
        do {
            let vm = makeVM()
            vm.selectCategory(.largePhotos)
            vm.selectedItemId = "mock-lp-0"
            vm.mediaServerReachable = true
            vm.indexerStatus = MediaServerIndexerStatus(
                available: true,
                status: "completed",
                totalFiles: 230711,
                cachedAtStart: 230711,
                todoTotal: 0,
                processedInRun: 0,
                completedFiles: 230711,
                ratePerSec: 0,
                etaSeconds: 0,
                deviceMode: "cuda:NVIDIA RTX A4000",
                gpuName: "NVIDIA RTX A4000",
                exactDupGroups: 148,
                nearDupGroups: 412,
                indexTotalFiles: 230711,
                indexGeneratedAt: "2026-12-30T23:55:00Z"
            )
            render(ContentView(vm: vm), size: CGSize(width: 1440, height: 900), to: outputDirectory.appendingPathComponent("20_sidebar_indexer_completed_1440x900.png"))
        }

        print("Rendered 20 snapshots to \(outputDirectory.path)")
    }

    private static func render<V: View>(_ view: V, size: CGSize, to url: URL) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -5000, y: -5000), size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)

        // Pump run loop briefly so SwiftUI NavigationSplitView & layouts settle
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        let bounds = host.bounds
        guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else {
            window.close()
            fputs("ERROR: Failed bitmapImageRep for \(url.lastPathComponent)\n", stderr)
            return
        }
        host.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
        window.close()
    }
}
