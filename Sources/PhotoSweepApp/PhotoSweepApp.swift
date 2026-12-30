import AppKit
import SwiftUI

@main
struct PhotoSweepMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--snapshot-dir"), idx + 1 < args.count {
            let outURL = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
            MainActor.assumeIsolated {
                SnapshotHarness.run(outputDirectory: outURL)
            }
            return
        }
        PhotoSweepGUIApp.main()
    }
}

struct PhotoSweepGUIApp: App {
    @StateObject private var vm: AppViewModel
    private let streamDeckServer: StreamDeckServer

    init() {
        let isDemo = CommandLine.arguments.contains("--demo")
        let tempDir: URL? = isDemo
            ? FileManager.default.temporaryDirectory.appendingPathComponent("photosweep_demo_\(UUID().uuidString)", isDirectory: true)
            : nil
        let model = AppViewModel(demoMode: isDemo, storeDirectory: tempDir)
        _vm = StateObject(wrappedValue: model)
        let server = StreamDeckServer(vm: model)
        self.streamDeckServer = server
        server.start()
        Task { @MainActor in
            model.checkMediaServerOnLaunch()
        }
    }

    var body: some Scene {
        WindowGroup("PhotoSweep") {
            ContentView(vm: vm)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1400, height: 880)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandMenu("Cull") {
                Button("Undo Last Decision") { vm.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!vm.canUndo)
                Divider()
                Button("Keep / Pick") {
                    if let id = vm.selectedItem?.id { vm.setDecision(.keep, for: id) }
                }
                Button("Review & Apply Queue…") {
                    vm.showApplySheet = true
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(vm.queueSummary.totalQueuedActions == 0)
            }
            CommandMenu("Navigate") {
                Button("RAW + JPEG") { vm.selectCategory(.rawPlusJpeg) }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Huge Videos") { vm.selectCategory(.hugeVideos) }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Large Photos") { vm.selectCategory(.largePhotos) }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Bursts") { vm.selectCategory(.bursts) }
                    .keyboardShortcut("4", modifiers: .command)
                Button("RAW Only") { vm.selectCategory(.standaloneRaw) }
                    .keyboardShortcut("5", modifiers: .command)
                Divider()
                Button("Find / Search") { vm.focusSearchTick += 1 }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Toggle Inspector") { vm.showInspector.toggle() }
                    .keyboardShortcut("i", modifiers: .command)
                Button("Keyboard Shortcuts…") { vm.showShortcutsHelp = true }
                    .keyboardShortcut("/", modifiers: [.command, .shift])
            }
        }
    }
}
