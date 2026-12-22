import DesignSystem
import Foundation
import ScanEngine
import ServiceManagement

/// The user's settings, kept in UserDefaults. Views bind to the same keys with @AppStorage.
enum Prefs {
    static let showMenuBarItem = "pref.showMenuBarItem"
    static let notifications = "pref.lowDiskNotifications"
    static let lowDiskThreshold = "pref.lowDiskThreshold"
    static let lowDiskLastSent = "state.lowDiskLastSent"
    static let projectIdleDays = "pref.projectIdleDays"
    static let largeFileThreshold = "pref.largeFileThreshold"
    static let duplicateMinimum = "pref.duplicateMinimum"
    static let backgroundEffects = "pref.backgroundEffects"
    static let generalEffect = "pref.generalEffect"
    static let devEffect = "pref.devEffect"
    static let lastScanBytes = "state.lastScanBytes"
    static let lastScanItems = "state.lastScanItems"
    static let lastScanDate = "state.lastScanDate"
    static let whenCleaning = "pref.whenCleaning"
    static let autoClean = "pref.autoClean"
    static let memoryAlertLast = "state.memoryAlertLast"
    static let junkAlertLast = "state.junkAlertLast"
    static let quietScanLast = "state.quietScanLast"
    static let autoCleanLast = "state.autoCleanLast"
    static let autoCleanNote = "state.autoCleanNote"
    /// Parts Home leaves out, comma-separated (`CarePart` raw values). Empty: it checks everything.
    static let smartScanSkips = "pref.smartScanSkips"
    /// Home looks by itself when it opens. Read-only, and never online.
    static let scanOnOpen = "pref.scanOnOpen"
    /// Show the list before every clean, also when it holds nothing but Safe files.
    static let confirmEveryClean = "pref.confirmEveryClean"

    static let idleDayChoices = [7, 14, 30, 60, 90]
    static let largeFileChoices: [Int64] = [10_000_000, 50_000_000, 100_000_000, 250_000_000, 500_000_000, 1_000_000_000]
    static let duplicateChoices: [Int64] = [100_000, 1 << 20, 10_000_000, 100_000_000]
    static let thresholdChoices: [Double] = [0.05, 0.10, 0.15, 0.20]

    static func register() {
        UserDefaults.standard.register(defaults: [
            showMenuBarItem: true,
            notifications: true,
            lowDiskThreshold: 0.10,
            projectIdleDays: 7,
            largeFileThreshold: 100_000_000,
            duplicateMinimum: 1 << 20,
            backgroundEffects: "Full",
            generalEffect: GeneralEffect.automatic.rawValue,
            devEffect: DevEffect.automatic.rawValue,
            whenCleaning: CleanMode.deleteRightAway.rawValue,
            autoClean: CleanSchedule.off.rawValue,
            scanOnOpen: true,
            confirmEveryClean: false,
        ])
        // Once: styles chosen before Automatic existed become Automatic, which picks per module.
        let d = UserDefaults.standard
        if !d.bool(forKey: "pref.effectAutoMigrated") {
            d.set(GeneralEffect.automatic.rawValue, forKey: generalEffect)
            d.set(DevEffect.automatic.rawValue, forKey: devEffect)
            d.set(true, forKey: "pref.effectAutoMigrated")
        }
    }

    static var projectIdle: Int { UserDefaults.standard.integer(forKey: projectIdleDays) }
    static var largeFileMinimum: Int64 { Int64(UserDefaults.standard.integer(forKey: largeFileThreshold)) }
    static var duplicateMinimumSize: Int64 { Int64(UserDefaults.standard.integer(forKey: duplicateMinimum)) }

    /// Testing helper: `--no-alerts` never asks for notification permission or posts one.
    static var alertsSuppressed: Bool { ProcessInfo.processInfo.arguments.contains("--no-alerts") }
}

/// What a clean does with what it removes. Deleting right away is the default: the space
/// comes back at once, without a Trash to empty afterwards.
enum CleanMode: String, CaseIterable, Identifiable {
    case deleteRightAway = "Delete right away", moveToTrash = "Move to Trash"
    var id: String { rawValue }

    static var current: CleanMode {
        UserDefaults.standard.string(forKey: Prefs.whenCleaning).flatMap(CleanMode.init(rawValue:)) ?? .deleteRightAway
    }

    /// The one switch for the user's own files (Old & Large Files, Duplicates, Space Map picks).
    /// Off: they keep going to the Trash whatever the setting says.
    static let ownFilesDeleteToo = false

    /// Modules that list the user's own files, not app or tool data.
    static let ownFilesModules: Set<AppModule> = [.spaceMap, .oldLargeFiles, .duplicates]

    /// Whether removals from this module are deleted for good now. Home and Caches
    /// go through CleanStore and use `current` directly.
    static func deletes(in module: AppModule) -> Bool {
        guard current == .deleteRightAway else { return false }
        return ownFilesDeleteToo || !ownFilesModules.contains(module)
    }

    var note: String {
        switch self {
        case .deleteRightAway: "Removed items are deleted for good, so the space comes back at once."
            + (Self.ownFilesDeleteToo ? "" : " Your own files still go to the Trash.")
        case .moveToTrash: "Removed items go to the Trash, where you can put them back. Caches that rebuild themselves are always deleted."
        }
    }
}

/// The background style in General mode.
enum GeneralEffect: String, CaseIterable, Identifiable {
    case automatic = "Automatic per module", petals = "Petals", galaxy = "Galaxy", pollen = "Pollen"
    var id: String { rawValue }
    var particles: ParticleStyle {
        switch self {
        case .automatic, .petals: .petals
        case .galaxy: .galaxy
        case .pollen: .pollen
        }
    }

    /// The style a module gets when the setting is Automatic: petals, and the galaxy where the
    /// screen is a map of the whole disk.
    func resolved(for module: AppModule?) -> GeneralEffect {
        guard self == .automatic else { return self }
        return module == .spaceMap ? .galaxy : .petals
    }

    var note: String {
        switch self {
        case .automatic: "Petals, and a galaxy behind the Space Map."
        case .petals: "Magnolia petals drifting on a light wind. They part around the pointer and stream in while a scan runs."
        case .galaxy: "A slow spiral galaxy. Scans draw a curved stream into the scan control; the finish swirls out."
        case .pollen: "Light drifting like pollen. Scans draw it in; the finish blooms out."
        }
    }
}

/// The background style in Dev mode.
enum DevEffect: String, CaseIterable, Identifiable {
    case automatic = "Automatic per module", flow = "Flow", rain = "Rain", grid = "Grid"
    var id: String { rawValue }

    func resolved(for module: AppModule?) -> DevEffect {
        guard self == .automatic else { return self }
        switch module {
        case .simulators, .devProcesses: return .rain
        case .worktrees, .whatGrew: return .grid
        default: return .flow
        }
    }

    var note: String {
        switch self {
        case .automatic: "Each Dev module has its own style, and the background crossfades as you move between them."
        case .flow: "Small characters shaping slow swirls and waves. Scans pull the flow toward the scan control; the finish sends a wave out."
        case .rain: "Blue and cyan columns of hex digits, faster while a scan runs."
        case .grid: "Only the grid, the glows and the scan line."
        }
    }
}

/// Launch at login through SMAppService. Off unless the user turns it on in Settings.
enum LaunchAtLogin {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
