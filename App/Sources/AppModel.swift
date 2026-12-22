import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    /// The module on screen. Changing it also switches to that module's mode.
    var selection: AppModule? = .smartScan {
        didSet {
            guard let m = selection else { return }
            if m.mode != mode { mode = m.mode }
            UserDefaults.standard.set(m.rawValue, forKey: Self.lastModuleKey(m.mode))
            lastInHub[m.hub] = m
        }
    }
    /// The screen last open under each sidebar entry this session.
    private var lastInHub: [AppModule.Hub: AppModule] = [:]
    /// General or Dev. Remembered between launches, as is the last module of each mode.
    private(set) var mode: AppMode = .general {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    var showOnboarding: Bool
    /// Modules the user started this session. Until then a module that costs something to run
    /// shows its landing screen and does no work. (`--autostart`, Debug harness flags and the old scan flags count as started.)
    var started: Set<AppModule> = {
        let args = ProcessInfo.processInfo.arguments
        let auto = ["--autostart", "--autoscan", "--run-dev-scan", "--free-memory", "--similar", "--duplicates-folder",
                    "--map-mode", "--performance-tab", "--compare-first"]
        return args.contains(where: { a in auto.contains { a.hasPrefix($0) } }) ? Set(AppModule.allCases) : []
    }()
    var fullDiskAccess: FullDiskAccess.Status = .unknown
    /// The storage overview from the sidebar's free-space badge.
    var showStorage = AppSettings.args.contains("--storage-overview")
    /// True while the launch splash covers the window; the app fades in when it ends.
    var splashing = LaunchSplash.enabled
    /// The sidebar logo's frame in window coordinates, where the splash flower lands.
    var logoFrame: CGRect = .zero
    static let sidebar: CGFloat = 212
    /// The sidebar's width (0 when hidden); backdrop effects draw quieter under it.
    var sidebarWidth: CGFloat = AppModel.sidebar
    /// Panels and cards on screen, in window coordinates, for the Dev backdrop to stay quiet under.
    var backdropMasks: [CGRect] = []

    private static let onboardingKey = "onboardingFinished.v1"
    private static let modeKey = "state.mode"
    private static func lastModuleKey(_ mode: AppMode) -> String { "state.lastModule.\(mode.rawValue)" }

    init() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--onboarding") {
            showOnboarding = true
        } else if args.contains("--skip-onboarding") {
            showOnboarding = false
        } else {
            showOnboarding = !UserDefaults.standard.bool(forKey: Self.onboardingKey)
        }
        let saved = AppMode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .general
        let startMode = args.first(where: { $0.hasPrefix("--mode=") }).flatMap { AppMode(rawValue: String($0.dropFirst(7))) } ?? saved
        // General opens on Home, which has the answer most people came for.
        selection = startMode == .general ? .smartScan : Self.lastModule(in: startMode)
        // Screenshot and test helper: --module=<rawValue> opens that module. (A separate
        // argument would be taken by AppKit as a file to open, and no window would appear.)
        if let arg = args.first(where: { $0.hasPrefix("--module=") }),
           let m = AppModule(rawValue: String(arg.dropFirst("--module=".count))) {
            selection = m
        }
        refreshAccess()
    }

    /// Opens a sidebar entry on the screen last used there.
    func open(_ hub: AppModule.Hub) { selection = lastInHub[hub] ?? hub.modules.first }

    static func lastModule(in mode: AppMode) -> AppModule {
        let raw = UserDefaults.standard.string(forKey: lastModuleKey(mode)) ?? ""
        if let m = AppModule(rawValue: raw), m.mode == mode { return m }
        return mode.firstModule
    }

    /// Switches mode, landing on the module last used there.
    func switchMode(to new: AppMode) {
        guard new != mode else { return }
        selection = Self.lastModule(in: new)
    }

    func toggleMode() { switchMode(to: mode == .general ? .dev : .general) }

    func refreshAccess() {
        fullDiskAccess = FullDiskAccess.check()
    }

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
        showOnboarding = false
    }
}
