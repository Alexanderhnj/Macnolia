import CleanerCore
import RuleCatalog
import ScanEngine
import SwiftUI

@main
struct MacnoliaApp: App {
    @State private var model = AppModel()
    @State private var store = ScanStore()
    @State private var diskMap = DiskMapStore()
    @State private var oldLarge = OldLargeStore()
    @State private var duplicates = DuplicatesStore()
    @State private var apps = AppsStore()
    @State private var performance = PerformanceStore()
    @State private var menuBar = MenuBarModel()
    @State private var ambience = Ambience()
    @State private var dev = DevStore()
    @State private var freeMemory = FreeMemoryStore()
    @State private var clean = CleanStore()
    @State private var actions = ActionStore()
    @State private var appWatch = AppWatch()
    @State private var tools = ToolActions()
    @State private var care = CareStore()
    @State private var scheduled = ScheduledCleaner()
    @State private var monitor = BackgroundMonitor()
    /// Free Up Memory as it runs inside the menu bar panel, apart from the window's sheet.
    @State private var panelMemory = FreeMemoryStore()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(Prefs.showMenuBarItem) private var showMenuBar = true

    init() {
        DryRunReport.runIfRequested()
        Prefs.register()
    }

    var body: some Scene {
        Window(AppBrand.displayName, id: "main") {
            RootView()
                .environment(model)
                .environment(store)
                .environment(diskMap)
                .environment(oldLarge)
                .environment(duplicates)
                .environment(apps)
                .environment(performance)
                .environment(menuBar)
                .environment(ambience)
                .environment(dev)
                .environment(freeMemory)
                .environment(clean)
                .environment(actions)
                .environment(appWatch)
                .environment(tools)
                .environment(care)
                .environment(\._accessibilityReduceMotion, AppSettings.reduceMotion)
                .environment(\._accessibilityReduceTransparency,
                             AppSettings.forceReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
                .frame(minWidth: 980, minHeight: 660)
                .onAppear {
                    AppSettings.applyAppearance()
                    menuBar.start()
                    appWatch.start()
                    scheduled.start(main: store, clean: clean)
                    #if DEBUG
                    // With --demo-clean: scans, then reports what would go without removing it.
                    if AppSettings.args.contains("--scheduled-clean-now"), CleanStore.demoRun {
                        scheduled.checkNow(main: store, clean: clean, force: true)
                    }
                    #endif
                }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Full Disk Access…") { model.showOnboarding = true }
            }
            #if DEBUG
            CommandMenu("Debug") {
                OpenGalleryButton()
            }
            #endif
            CommandGroup(after: .sidebar) {
                Button(model.mode == .dev ? "Switch to General" : "Switch to Dev") { model.toggleMode() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }
            CommandGroup(after: .saveItem) {
                Button("Export Report…") { store.exportReport() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(store.phase != .done)
            }
        }

        // The menu bar writes back to this binding on every update. Writing only real changes keeps
        // that from turning into an endless update loop (it held the main thread at 100% before).
        MenuBarExtra(isInserted: Binding(get: { showMenuBar }, set: { if $0 != showMenuBar { showMenuBar = $0 } })) {
            MenuBarPanel()
                .environment(menuBar)
                .environment(model)
                .environment(store)
                .environment(dev)
                .environment(panelMemory)
                .environment(clean)
                .environment(care)
                .environment(apps)
                .environment(tools)
                .onAppear {
                    menuBar.start()
                    scheduled.start(main: store, clean: clean)
                }
        } label: {
            // The label exists for as long as the menu bar item does, window or not: the
            // background work starts from here.
            MenuBarLabel().environment(menuBar)
                .task {
                    menuBar.start()
                    scheduled.start(main: store, clean: clean)
                    monitor.start(menuBar: menuBar, main: store, clean: clean, scheduled: scheduled)
                }
        }
        .menuBarExtraStyle(.window)

        Window("Menu Bar Panel", id: "panel-preview") {
            MenuBarPanel()
                .environment(menuBar)
                .environment(model)
                .environment(store)
                .environment(dev)
                .environment(panelMemory)
                .environment(clean)
                .environment(care)
                .environment(apps)
                .environment(tools)
                .onAppear { AppSettings.applyAppearance() }
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        #if DEBUG
        // Debug builds only: every DesignSystem component in every state, on one page.
        Window("Design Gallery", id: "gallery") {
            DesignGallery()
                .environment(model)
                .environment(ambience)
                .onAppear { AppSettings.applyAppearance() }
        }
        .defaultSize(width: 1100, height: 900)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        // Debug builds only: Settings in an ordinary window, for screenshots (`--settings-preview`).
        Window("Settings Preview", id: "settings-preview") {
            SettingsView()
                .environment(store)
                .environment(clean)
                .onAppear { AppSettings.applyAppearance() }
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        #endif

        Settings {
            SettingsView()
                .environment(store)
                .environment(clean)
        }
    }
}

/// Screenshot helper: `--panel-preview` shows the menu bar panel in a window, since the real
/// panel only opens from a click on the menu bar item.
@MainActor
enum PanelPreview {
    static var openAction: OpenWindowAction?
    static func open() { openAction?(id: "panel-preview") }
}

/// `--dry-run-report <file>`: scans twice (cold, then warm), writes the Markdown report
/// with both timings and quits. Used to produce docs/DRYRUN.md with the app's own access.
enum DryRunReport {
    static func runIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--dry-run-report"), i + 1 < args.count else { return }
        let out = URL(fileURLWithPath: args[i + 1])
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let coordinator = ScanCoordinator(catalog: try RuleCatalog.bundled(), context: .live())
                let cold = await coordinator.scan()
                let warm = await coordinator.scan()
                var md = MarkdownReport.make(cold, home: coordinator.context.home, title: "Dry run of this Mac")
                md += "\n## Timing\n\nCold scan \(String(format: "%.1f", cold.duration)) s; warm scan (sizes cached) "
                md += "\(String(format: "%.1f", warm.duration)) s.\n"
                try md.write(to: out, atomically: true, encoding: .utf8)
            } catch {
                FileHandle.standardError.write(Data("dry run failed: \(error)\n".utf8))
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }
}
