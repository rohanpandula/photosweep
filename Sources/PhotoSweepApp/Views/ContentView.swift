import AppKit
import PhotoSweepCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var vm: AppViewModel
    @State private var keyMonitor: Any?
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationSplitView {
            SidebarView(vm: vm)
                .navigationSplitViewColumnWidth(min: 226, ideal: 244, max: 275)
        } detail: {
            VStack(spacing: 0) {
                serverWarmBanner

                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if vm.viewMode == .grid {
                            GridBrowseView(vm: vm)
                        } else {
                            LoupeCullView(vm: vm)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if vm.showInspector {
                        Divider().overlay(Darkroom.border)
                        InspectorView(vm: vm)
                    }
                }

                if vm.queueSummary.totalQueuedActions > 0 {
                    Divider().overlay(Darkroom.borderStrong)
                    queueBar
                } else if vm.viewMode == .grid {
                    Divider().overlay(Darkroom.border)
                    gridKeyHintBar
                }
            }
            .background(Darkroom.canvas)
            .overlay(alignment: .bottom) {
                if let toast = vm.toastMessage {
                    let hasQueue = vm.queueSummary.totalQueuedActions > 0
                    let bottomPad: CGFloat = vm.viewMode == .loupe
                        ? (hasQueue ? 204 : 158)
                        : (hasQueue ? 58 : 14)
                    Text(toast)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Darkroom.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Darkroom.elevated))
                        .overlay(Capsule().strokeBorder(Darkroom.stripRaw.opacity(0.45), lineWidth: 1))
                        .padding(.bottom, bottomPad)
                        .shadow(radius: 8)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .principal) {
                Picker("View", selection: $vm.viewMode) {
                    ForEach(ViewMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Darkroom.textTertiary)
                    TextField("Search filename, album…", text: $vm.criteria.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($searchFocused)
                        .frame(minWidth: 120, idealWidth: 190, maxWidth: 240)
                    if !searchFocused {
                        KeyCap(text: "/", subtle: true)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Darkroom.elevated))

                Picker("Sort", selection: $vm.criteria.sortOption) {
                    ForEach(SortOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .controlSize(.small)
                .frame(width: 142)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    vm.undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(!vm.canUndo)
                .help("Undo last cull decision (⌘Z)")

                Button {
                    vm.showShortcutsHelp = true
                } label: {
                    Image(systemName: "keyboard")
                }
                .help("Keyboard Shortcuts (?)")

                Button {
                    vm.showInspector.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .help("Toggle Inspector (I)")
            }
        }
        .sheet(isPresented: $vm.showApplySheet) {
            ApplyQueueSheet(vm: vm)
                .interactiveDismissDisabled(vm.isApplying)
        }
        .sheet(isPresented: $vm.showReceiptsSheet) {
            ReceiptsSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showShortcutsHelp) {
            ShortcutsSheet(vm: vm)
        }
        .onChange(of: vm.focusSearchTick) { _, _ in
            searchFocused = true
        }
        .preferredColorScheme(.dark)
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
    }

    private var queueBar: some View {
        let q = vm.queueSummary
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "tray.full.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Darkroom.stripRaw)
                Text("\(q.totalQueuedActions) queued")
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(Darkroom.textPrimary)
                Text("· est. \(ByteFmt.string(q.estimatedBytesReclaimed)) reclaimed")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Darkroom.stripRaw)
            }

            if q.skippedEditedCount > 0 {
                PillBadge(text: "\(q.skippedEditedCount) Edited (Guarded)", color: Darkroom.warning)
            }
            if q.nasBackedUpQueuedCount > 0 {
                PillBadge(text: "\(q.nasBackedUpQueuedCount) on NAS", color: Darkroom.nas, icon: "externaldrive.fill")
            }

            Spacer()

            Button("Clear Queue") {
                vm.clearQueue()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Clear pending actions while preserving Keep decisions")

            Button {
                vm.showApplySheet = true
            } label: {
                Label("Review & Apply…", systemImage: "bolt.shield.fill")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(Darkroom.stripRaw)
            .foregroundStyle(.black)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Darkroom.elevated)
    }

    private var gridKeyHintBar: some View {
        HStack(spacing: 12) {
            hintItem("F", "Keep")
            if let primaryLabel = ShortcutRouter.primaryKeyLabel(for: vm.criteria.category) {
                hintItem("D", primaryLabel)
            } else if vm.criteria.category == .hugeVideos {
                hintItem("H", "HEVC")
            }
            hintItem("R", "Move+Del")
            hintItem("X", vm.criteria.category == .bursts ? "Del Burst" : "Delete")
            hintItem("S", "Stage")
            hintItem("Z", "Undo")
            hintItem("⌘A", "Select All")
            hintItem("Space", "Loupe")
            hintItem("1–5", "Buckets")
            Spacer()
            Button {
                vm.showShortcutsHelp = true
            } label: {
                HStack(spacing: 4) {
                    KeyCap(text: "?", subtle: true)
                    Text("All Shortcuts")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Darkroom.textSecondary)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Darkroom.sidebar.opacity(0.85))
    }

    private func hintItem(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            KeyCap(text: key, subtle: true)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Darkroom.textTertiary)
        }
    }

    // MARK: - Keyboard Culling Shortcuts (ShortcutRouter)

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isModal = vm.showApplySheet || vm.showReceiptsSheet || vm.showShortcutsHelp
            let isEditing = searchFocused || (NSApp.keyWindow?.firstResponder is NSTextView)
            var mods: ShortcutModifiers = []
            if event.modifierFlags.contains(.command) { mods.insert(.command) }
            if event.modifierFlags.contains(.option) { mods.insert(.option) }
            if event.modifierFlags.contains(.control) { mods.insert(.control) }
            if event.modifierFlags.contains(.shift) { mods.insert(.shift) }

            let ctx = ShortcutContext(
                isLoupe: vm.viewMode == .loupe,
                category: vm.criteria.category,
                isModalOpen: isModal,
                isEditingText: isEditing,
                hasMultiSelection: vm.viewMode == .grid && vm.selectedItems.count > 1
            )
            guard let action = ShortcutRouter.resolve(
                keyCode: event.keyCode,
                characters: event.charactersIgnoringModifiers,
                modifiers: mods,
                context: ctx
            ) else {
                return event
            }

            // Suppress auto-repeat on mutating/destructive shortcuts so holding a key never cascades across items
            if event.isARepeat {
                switch action {
                case .setDecision, .toggleBurstKeeper, .undo, .openApplySheet, .toggleViewMode:
                    return nil
                default:
                    break
                }
            }

            dispatch(action)
            return nil
        }
    }

    private func dispatch(_ action: ShortcutAction) {
        switch action {
        case .escape:
            if searchFocused || (NSApp.keyWindow?.firstResponder is NSTextView) {
                searchFocused = false
                NSApp.keyWindow?.makeFirstResponder(nil)
            } else if vm.isApplying {
                // Never dismiss an active execution sheet mid-flight
                return
            } else if vm.showShortcutsHelp {
                vm.showShortcutsHelp = false
            } else if vm.showReceiptsSheet {
                vm.showReceiptsSheet = false
            } else if vm.showApplySheet {
                vm.showApplySheet = false
            } else if vm.viewMode == .grid && vm.selectedItems.count > 1 {
                vm.clearMultiSelection()
            }
        case .selectAll:
            vm.selectAllVisible()
        case .toggleViewMode:
            vm.viewMode = (vm.viewMode == .grid) ? .loupe : .grid
        case .toggleVideoPlayback:
            vm.videoPlayToggleTick += 1
        case .toggleZoom:
            vm.zoom100.toggle()
        case .navigate(let delta):
            handleArrow(delta)
        case .navigateBurstGroup(let delta):
            vm.selectRelative(offset: delta)
        case .jumpNextUndecided:
            vm.jumpToNextUndecided()
        case .setDecision(let dec):
            applyHotkey(dec)
        case .toggleBurstKeeper:
            if let item = vm.selectedItem, item.category == .bursts,
               let fid = vm.selectedBurstFrameId ?? item.burstFrames.first?.id {
                vm.toggleBurstKeeper(burstId: item.id, frameId: fid)
            }
        case .undo:
            vm.undo()
        case .selectCategory(let cat):
            vm.selectCategory(cat)
        case .focusSearch:
            searchFocused = true
            vm.focusSearchTick += 1
        case .toggleInspector:
            vm.showInspector.toggle()
        case .openApplySheet:
            if vm.queueSummary.totalQueuedActions > 0 {
                vm.showApplySheet = true
            }
        case .toggleShortcutsHelp:
            vm.showShortcutsHelp.toggle()
        }
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    private func handleArrow(_ offset: Int) {
        if vm.viewMode == .loupe, let item = vm.selectedItem, item.category == .bursts {
            let frames = item.burstFrames
            guard !frames.isEmpty else { return }
            let idx = frames.firstIndex(where: { $0.id == vm.selectedBurstFrameId }) ?? 0
            let next = max(0, min(frames.count - 1, idx + offset))
            vm.selectedBurstFrameId = frames[next].id
        } else {
            vm.selectRelative(offset: offset)
        }
    }

    private func applyHotkey(_ dec: CullDecision) {
        if vm.viewMode == .grid && vm.selectedItems.count > 1 {
            vm.setDecisionForItems(dec, itemIds: vm.selectedItems.map(\.id))
            return
        }
        guard let item = vm.selectedItem else { return }
        vm.setDecision(dec, for: item.id, advanceIfAppropriate: dec != .undecided)
    }

    @ViewBuilder
    private var serverWarmBanner: some View {
        if let warm = vm.mediaServerWarmStatus, warm.isRunning {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive.connected.to.line.below.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Darkroom.nas)
                    Text("Unraid Server warming previews & provenance · \(warm.processed) / \(warm.total) (\(Int(warm.ratePerSec.rounded()))/s) · \(ByteFmt.compact(warm.cacheBytes)) on Unraid SSD")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Darkroom.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    ProgressView(value: warm.fraction)
                        .tint(Darkroom.nas)
                        .frame(width: 140)
                    Button("Stop") {
                        vm.cancelServerWarm()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Darkroom.nas.opacity(0.08))
                Divider().overlay(Darkroom.nas.opacity(0.28))
            }
        } else if vm.showStartupWarmBanner {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Darkroom.nas)
                    Text("Unraid Preview Server ready — warm thumbnails & provenance on server (0 GB on Mac SSD)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Darkroom.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Toggle("Auto-warm on launch", isOn: $vm.thresholds.autoWarmOnLaunch)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(Darkroom.textSecondary)
                        .fixedSize()
                    Button(vm.isStartingServerWarm ? "Starting…" : "Warm Now") {
                        vm.startServerWarm()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Darkroom.nas)
                    .foregroundStyle(.black)
                    .controlSize(.small)
                    .disabled(vm.isStartingServerWarm)
                    Button("Not Now") {
                        vm.dismissStartupWarmBanner()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Darkroom.nas.opacity(0.08))
                Divider().overlay(Darkroom.nas.opacity(0.28))
            }
        }
    }
}
