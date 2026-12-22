import Foundation

// Home as one plan: the scan finds files, and also what else is worth doing now (the Trash,
// maintenance tasks, memory, app updates). Each part has its own tick, and each thing inside a
// part has its own tick. What is ticked for you follows one rule: only files that rebuild
// themselves. The rest is listed with what it does and what it costs, and waits for you.

/// The parts of a clean from Home, in the order they run.
public enum CarePart: String, Sendable, CaseIterable, Identifiable, Codable {
    case cleanup, trash, memory, maintenance, updates

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cleanup: "Cleanup"
        case .trash: "Trash"
        case .memory: "Memory"
        case .maintenance: "Maintenance"
        case .updates: "App Updates"
        }
    }

    public var symbol: String {
        switch self {
        case .cleanup: "sparkles"
        case .trash: "trash"
        case .memory: "memorychip"
        case .maintenance: "wrench.and.screwdriver"
        case .updates: "arrow.down.circle"
        }
    }

    /// One line on what the part covers, for Settings and hover help.
    public var blurb: String {
        switch self {
        case .cleanup: "Caches, logs and leftovers that rebuild on their own"
        case .trash: "What is already in the Trash, emptied for good"
        case .memory: "Idle simulators and inactive memory, when memory is short"
        case .maintenance: "Small fixes macOS does not run by itself"
        case .updates: "Newer versions of your apps, checked and installed"
        }
    }
}

public enum CareDefaults {
    /// Ticked when the plan opens. Everything else waits for a reason: run them when the
    /// problem they fix shows up (each task says when).
    public static let maintenanceTicked: Set<String> = ["quicklook"]

    /// Memory items ticked when the plan opens: what the planner preselects (idle simulators),
    /// plus the inactive file cache when macOS itself says memory is short. Apps never.
    public static func memoryTicked(_ items: [MemoryReliefItem], pressure: MemoryPressure) -> Set<String> {
        var ids = Set(items.filter(\.preselected).map(\.id))
        if pressure == .warning || pressure == .critical, let purge = items.first(where: { $0.action == .purgeFileCache }) {
            ids.insert(purge.id)
        }
        return ids
    }

    /// Whether an app's update is ticked when the plan opens: only one Macnolia installs itself
    /// (a checked download or Homebrew), for an app that is not open, so nothing quits.
    public static func updateTicked(installsInPlace: Bool, isRunning: Bool) -> Bool {
        installsInPlace && !isRunning
    }

    /// Which parts are on when the results open: only the cleanup, so one press does one thing.
    /// Memory, maintenance and updates wait to be added, and the Trash is never ticked for you:
    /// emptying it cannot be undone.
    public static func partTicked(_ part: CarePart, hasTickedInside: Bool) -> Bool {
        part == .cleanup && hasTickedInside
    }
}

extension MaintenanceTask {
    /// The purge tool, as fixed text. Releases inactive memory macOS keeps as file cache.
    public static let purgeScript = "/usr/sbin/purge"

    /// One administrator prompt for everything in a run that needs root: the chosen tasks'
    /// fixed scripts, then the purge. Nil when nothing needs it. Only fixed text from this file.
    public static func adminBatch(_ tasks: [MaintenanceTask], purge: Bool) -> String? {
        var parts = all.filter { t in tasks.contains { $0.id == t.id } }.compactMap(\.adminScript)
        if purge { parts.append(purgeScript) }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// The tasks that run as the user, in the table's order.
    public static func userTasks(_ tasks: [MaintenanceTask]) -> [MaintenanceTask] {
        all.filter { t in t.command != nil && tasks.contains { $0.id == t.id } }
    }
}

/// What a clean from Home did, part by part, for the result screen.
public struct CareOutcome: Sendable, Equatable {
    public enum Result: Sendable, Equatable {
        case done(String)
        case partly(String)
        case skipped(String)
        case failed(String)
    }

    public var results: [CarePart: Result] = [:]
    /// Disk space the cleanup and the Trash gave back.
    public var spaceFreed: Int64 = 0
    /// Memory in use plus file cache handed back, measured before and after.
    public var memoryFreed: Int64 = 0
    public var tasksDone = 0
    public var appsUpdated = 0

    public init() {}
}
