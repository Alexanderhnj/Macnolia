import DesignSystem
import SwiftUI

/// The window: one continuous backdrop under everything (toolbar included), the sidebar on the
/// left and the module on the right, with no bands or dividers between them.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Ambience.self) private var ambience
    @Environment(ActionStore.self) private var actions
    @Environment(DiskMapStore.self) private var map
    @Environment(OldLargeStore.self) private var oldLarge
    @Environment(DuplicatesStore.self) private var duplicates
    @Environment(AppsStore.self) private var apps
    @Environment(DevStore.self) private var dev
    @Environment(ScanStore.self) private var scan
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var sidebarShown = true
    @State private var stageObserver: FlowStageObserver?
    @State private var splashShown: Bool = {
        let on = LaunchSplash.enabled
        LaunchSplash.shown = true
        return on
    }()

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            if sidebarShown {
                SidebarView(selection: $model.selection)
                    .frame(width: 248)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            detail
                .flowStageHost()
                .technical(model.mode == .dev)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Declared after the module so its toolbar item lands last: the window's top-right corner.
            Color.clear
                .frame(width: 0)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        ModeSwitch()
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        }
        .opacity(model.splashing ? 0 : 1)
        .scaleEffect(model.splashing ? 0.985 : 1)
        .animation(.easeOut(duration: 0.6), value: model.splashing)
        .onAppear {
            if stageObserver == nil {
                stageObserver = FlowStageObserver { [ambience] stage in
                    switch stage {
                    case .confirm: break
                    case .working: ambience.action(running: true)
                    case .done: ambience.action(running: false)
                    }
                }
            }
        }
        .onPreferenceChange(BackdropMaskKey.self) { rects in
            MainActor.assumeIsolated { if model.mode == .dev, model.backdropMasks != rects { model.backdropMasks = rects } }
        }
        .background { AmbientBackground() }
        .overlay {
            if splashShown {
                LaunchSplash { splashShown = false }
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) { if !splashShown { RemovedAppBanner() } }
        .modifier(StorageOverviewHost())
        .actionSheetHost(actions)
        // Dev mode is dark in both system appearances: the whole tree, AppKit controls and glass
        // included, not only the backdrop.
        .modifier(ForcedDark(on: model.mode == .dev))
        .background { WindowAppearanceSetter(dark: model.mode == .dev) }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ToolbarIcon {
                    Button {
                        withAnimation(Motion.settle) { sidebarShown.toggle() }
                        model.sidebarWidth = sidebarShown ? 248 : 0
                    } label: {
                        Label("Sidebar", systemImage: "sidebar.left")
                    }
                    .help(sidebarShown ? "Hide the sidebar" : "Show the sidebar")
                    .keyboardShortcut("s", modifiers: [.command, .control])
                }
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
        }
        .environment(\.chromeAccent, model.mode.accent)
        .environment(\.flowStageObserver, stageObserver)
        .onChange(of: model.mode, initial: true) { _, mode in
            SystemAppearance.apply(mode)
            Task { @MainActor in
                // The window may not exist yet on the first call.
                try? await Task.sleep(for: .milliseconds(80))
                SystemAppearance.apply(mode)
            }
        }
        .onAppear {
            PanelPreview.openAction = openWindow
            if AppSettings.args.contains("--panel-preview") { PanelPreview.open() }
            if AppSettings.args.contains("--open-settings") { openSettings() }
            #if DEBUG
            if AppSettings.args.contains("--gallery") { openWindow(id: "gallery") }
            if AppSettings.args.contains("--settings-preview") { openWindow(id: "settings-preview") }
            // --action-preview opens the shared action sheet on a sample plan; with --demo-clean
            // and --action-run it plays the demo through to the result screen.
            if AppSettings.args.contains("--action-preview") {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    actions.present(ActionPlan.sample(live: AppSettings.args.contains("--action-live")))
                    if AppSettings.args.contains("--action-run") { actions.start(demo: true) }
                }
            }
            // Screenshot harness: --window-size=980x660 resizes the main window once.
            if let arg = AppSettings.args.first(where: { $0.hasPrefix("--window-size=") }) {
                let parts = arg.dropFirst("--window-size=".count).split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 {
                    // Tried for a few seconds: the window may not be on screen yet, and SwiftUI may
                    // still apply its own size once.
                    Task { @MainActor in
                        for _ in 0..<10 {
                            try? await Task.sleep(for: .milliseconds(400))
                            if let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) && $0.frame.width >= 900 }),
                               window.contentLayoutRect.size != NSSize(width: parts[0], height: parts[1]) {
                                window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                            }
                        }
                    }
                }
            }
            #endif
        }
        .sheet(isPresented: $model.showOnboarding) {
            OnboardingView()
                .environment(model)
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.selection ?? .smartScan {
        case .smartScan: ModuleGate(module: .smartScan, hasResults: scan.phase != .idle) { ScanScreen(module: .smartScan) }.id(AppModule.smartScan)
        case .systemJunk: ModuleGate(module: .systemJunk, hasResults: scan.phase != .idle) { ScanScreen(module: .systemJunk) }.id(AppModule.systemJunk)
        case .developerAI: ModuleGate(module: .developerAI, hasResults: scan.phase != .idle) { ScanScreen(module: .developerAI) }.id(AppModule.developerAI)
        case .spaceMap: ModuleGate(module: .spaceMap, hasResults: map.phase != .idle) { SpaceMapScreen() }
        case .oldLargeFiles: ModuleGate(module: .oldLargeFiles, hasResults: oldLarge.phase != .idle) { OldLargeScreen() }
        case .duplicates: ModuleGate(module: .duplicates, hasResults: duplicates.phase != .idle) { DuplicatesScreen() }
        case .updater: ModuleGate(module: .updater, hasResults: apps.checkedAt != nil) { UpdaterScreen() }
        case .uninstaller: ModuleGate(module: .uninstaller, hasResults: apps.phase != .idle) { UninstallerScreen() }
        case .performance: ModuleGate(module: .performance, hasResults: false) { PerformanceScreen() }
        case .memory: ModuleGate(module: .memory, hasResults: false) { MemoryScreen() }
        case .smartDevClean, .projects, .worktrees, .simulators, .devProcesses, .models, .whatGrew:
            let m = model.selection ?? .smartDevClean
            ModuleGate(module: m, hasResults: devHasResults(m)) {
                DevModuleScreen(module: m)
            }
            .id(m)
        }
    }

    /// Dev modules open on their results when this session already checked them.
    private func devHasResults(_ m: AppModule) -> Bool {
        switch m {
        case .smartDevClean: DevStore.Part.allCases.allSatisfy { dev.phase($0) == .done }
        case .whatGrew: false
        default: DevStore.Part.allCases.first { $0.module == m }.map { dev.phase($0) != .idle } ?? false
        }
    }
}

/// Sets the dark colour scheme for the SwiftUI tree when on, and leaves the system's otherwise.
private struct ForcedDark: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        if on { content.environment(\.colorScheme, .dark) } else { content }
    }
}

/// Gives the hosting window the dark appearance in Dev mode, found through the view itself, so
/// it works however the window was created and however early.
private struct WindowAppearanceSetter: NSViewRepresentable {
    var dark: Bool

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.dark = dark
        view.apply()
    }

    final class Probe: NSView {
        var dark = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        func apply() {
            guard let window else { return }
            let wanted = dark ? NSAppearance(named: .darkAqua) : nil
            if window.appearance?.name != wanted?.name { window.appearance = wanted }
            SystemAppearance.shared.refresh()
        }
    }
}
