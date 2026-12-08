import Foundation

// Free Up Memory: a plan of things that hold memory and can be stopped, each with the amount
// it holds. Nothing is chosen for the user except shutting down idle simulators; orphaned dev
// processes and apps are never ticked for them (stopping a process is the person's call), and every action is a polite stop (simctl shutdown, SIGTERM,
// an app's own Quit) after the user confirmed the plan.

/// An app the user may choose to quit, with the memory of the app and its helpers.
public struct HeavyApp: Sendable, Hashable {
    public var pid: Int32
    public var name: String
    public var bundleID: String?
    public var memory: Int64

    public init(pid: Int32, name: String, bundleID: String?, memory: Int64) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.memory = memory
    }
}

public struct MemoryReliefItem: Sendable, Identifiable, Hashable {
    public enum Action: Sendable, Hashable {
        case shutDownSimulator(udid: String)
        case quitProcess(ProcessRow)
        case quitApp(pid: Int32, bundleID: String?)
        case purgeFileCache
    }

    public enum Section: Int, Sendable, Comparable, CaseIterable {
        case simulators, devProcesses, apps, system

        public var title: String {
            switch self {
            case .simulators: "Simulators"
            case .devProcesses: "Dev processes"
            case .apps: "Apps"
            case .system: "System"
            }
        }

        public static func < (a: Section, b: Section) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: String
    public var section: Section
    public var action: Action
    public var title: String
    public var detail: String
    /// Memory it holds now (for the file cache, how much is cached).
    public var bytes: Int64
    /// Ticked when the plan opens: only idle simulators. Orphaned dev processes are the person's call.
    public var preselected: Bool
    /// Named in the confirmation, for example unsaved work.
    public var warning: String?
}

public enum MemoryReliefPlanner {
    public struct Inputs: Sendable {
        public var simulators: [SimulatorDevice] = []
        /// CPU share of one core used by each booted simulator, by UDID, over a short sample.
        public var simulatorCPU: [String: Double] = [:]
        public var devProcesses: [DevProcess] = []
        public var apps: [HeavyApp] = []
        /// Inactive file-backed memory macOS keeps as cache.
        public var fileCache: Int64 = 0
        public var purgeAvailable = false
        /// Macnolia itself, never offered.
        public var ownPID: Int32 = getpid()

        public init() {}
    }

    /// A simulator using less than this share of one core is idle.
    public static let idleCPU = 0.03
    /// Apps holding less than this are not worth quitting for memory.
    public static let appFloor: Int64 = 200_000_000
    public static let appLimit = 8
    /// Never offered: quitting them breaks the session or they relaunch at once.
    public static let protectedApps: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow",
                                                    "com.apple.systemuiserver", "com.apple.controlcenter"]

    public static func plan(_ input: Inputs) -> [MemoryReliefItem] {
        var items: [MemoryReliefItem] = []
        for sim in input.simulators where sim.isBooted {
            let cpu = input.simulatorCPU[sim.udid]
            let idle = cpu.map { $0 < idleCPU } ?? false
            let detail = switch cpu {
            case let c? where c < idleCPU: "\(sim.runtime) · idle"
            case let c?: "\(sim.runtime) · busy, \(Int((c * 100).rounded()))% CPU"
            case nil: sim.runtime
            }
            items.append(MemoryReliefItem(id: "sim:\(sim.udid)", section: .simulators, action: .shutDownSimulator(udid: sim.udid),
                                          title: "Shut down \(sim.name)", detail: detail, bytes: sim.memory, preselected: idle,
                                          warning: idle ? nil : "\(sim.name) is in use; an app running in it stops."))
        }
        for p in input.devProcesses where p.kind == .orphan && p.row.pid != input.ownPID {
            let where_ = p.project.map { " in \($0)" } ?? ""
            items.append(MemoryReliefItem(id: "proc:\(p.row.pid)", section: .devProcesses, action: .quitProcess(p.row),
                                          title: "Quit \(p.tool) (\(p.row.pid))", detail: "Orphaned\(where_): its terminal or app is gone. Your call",
                                          bytes: p.memory, preselected: false,
                                          warning: "\(p.tool) (\(p.row.pid)) is asked to quit; anything it has not saved is lost."))
        }
        let apps = input.apps
            .filter { $0.pid != input.ownPID && $0.memory >= appFloor && !protectedApps.contains($0.bundleID ?? "") }
            .sorted { $0.memory > $1.memory }
            .prefix(appLimit)
        for app in apps {
            items.append(MemoryReliefItem(id: "app:\(app.pid)", section: .apps, action: .quitApp(pid: app.pid, bundleID: app.bundleID),
                                          title: "Quit \(app.name)", detail: "Asks to save open documents first",
                                          bytes: app.memory, preselected: false,
                                          warning: "\(app.name) may have unsaved work. It asks before closing anything."))
        }
        if input.purgeAvailable, input.fileCache > 0 {
            items.append(MemoryReliefItem(id: "purge", section: .system, action: .purgeFileCache,
                                          title: "Purge inactive file cache",
                                          detail: "Needs an administrator password. macOS refills this cache as you work.",
                                          bytes: input.fileCache, preselected: false,
                                          warning: "macOS asks for an administrator password to purge the cache."))
        }
        return items
    }
}

/// What the user ticked. Starts with the preselected items.
public struct MemoryReliefSelection: Sendable, Equatable {
    public private(set) var ids: Set<String>

    public init(_ items: [MemoryReliefItem]) { ids = Set(items.filter(\.preselected).map(\.id)) }

    public mutating func toggle(_ id: String) {
        if !ids.insert(id).inserted { ids.remove(id) }
    }

    public mutating func keepOnly(_ items: [MemoryReliefItem]) { ids.formIntersection(items.map(\.id)) }

    public func bytes(_ items: [MemoryReliefItem]) -> Int64 {
        items.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    public func chosen(_ items: [MemoryReliefItem]) -> [MemoryReliefItem] { items.filter { ids.contains($0.id) } }
}

/// The stopping actions, separate so the plan can be tested with fakes and never against
/// real apps or simulators.
public protocol MemoryReliefActions: Sendable {
    func shutDownSimulator(udid: String) async throws
    /// Sends a polite quit; true when the process is gone afterwards.
    func quitProcess(_ row: ProcessRow) async -> Bool
    /// Asks the app to quit; true when it did. An app may refuse or wait on a save dialog.
    /// Nothing is sent when the pid now belongs to a different app.
    func quitApp(pid: Int32, bundleID: String?) async -> Bool
    func purgeFileCache() async throws
    func sampleMemory() async -> MemoryStats?
}

public struct MemoryReliefOutcome: Sendable {
    public enum Result: Sendable, Equatable {
        case done
        /// Still running: an app waiting on a save dialog, or a process that ignored the quit.
        case stillRunning
        case failed(String)
    }

    public var before: MemoryStats?
    public var after: MemoryStats?
    public var results: [(item: MemoryReliefItem, result: Result)]

    /// Memory in use that is no longer in use, measured, not estimated.
    public var freed: Int64 {
        guard let b = before, let a = after else { return 0 }
        return max(0, b.used - a.used)
    }

    /// Cached file memory released (only the purge does this).
    public var cacheReleased: Int64 {
        guard let b = before, let a = after else { return 0 }
        return max(0, b.cached - a.cached)
    }

    /// Everything handed back: memory in use plus released file cache. A purge-only run frees
    /// cache, not memory in use, so `freed` alone would read about zero.
    public var totalReleased: Int64 { freed + cacheReleased }

    public var done: Int { results.filter { $0.result == .done }.count }
}

public enum MemoryRelief {
    /// Runs the chosen items in a fixed order: simulators, dev processes, apps, then the
    /// purge, so the purge drops what the others released. Measures memory before and
    /// after (after `settle`, giving macOS time to reclaim).
    public static func run(_ items: [MemoryReliefItem], selection: MemoryReliefSelection, actions: some MemoryReliefActions,
                           settle: Duration = .seconds(2),
                           progress: @Sendable (MemoryReliefItem) -> Void = { _ in }) async -> MemoryReliefOutcome {
        let chosen = selection.chosen(items).sorted { $0.section < $1.section }
        var outcome = MemoryReliefOutcome(before: await actions.sampleMemory(), after: nil, results: [])
        guard !chosen.isEmpty else {
            outcome.after = outcome.before
            return outcome
        }
        for item in chosen {
            if Task.isCancelled { break }
            progress(item)
            let result: MemoryReliefOutcome.Result
            switch item.action {
            case .shutDownSimulator(let udid):
                do { try await actions.shutDownSimulator(udid: udid); result = .done } catch { result = .failed("\(error)") }
            case .quitProcess(let row):
                result = await actions.quitProcess(row) ? .done : .stillRunning
            case .quitApp(let pid, let bundleID):
                result = await actions.quitApp(pid: pid, bundleID: bundleID) ? .done : .stillRunning
            case .purgeFileCache:
                do { try await actions.purgeFileCache(); result = .done } catch { result = .failed("\(error)") }
            }
            outcome.results.append((item, result))
        }
        try? await Task.sleep(for: settle)
        outcome.after = await actions.sampleMemory()
        return outcome
    }

    /// CPU share of each booted simulator between two live process tables, by UDID.
    public static func simulatorCPU(first: ProcessTable, second: ProcessTable, interval: TimeInterval) -> [String: Double] {
        var args: [Int32: [String]] = [:]
        for row in second.rows.values where row.name == "launchd_sim" { args[row.pid] = ProcessTable.arguments(of: row.pid) }
        return simulatorCPU(first: first, second: second, interval: interval, launchdSimArgs: args)
    }

    /// CPU share of one core used by each simulator between two process tables, by UDID.
    public static func simulatorCPU(first: ProcessTable, second: ProcessTable, interval: TimeInterval,
                                    launchdSimArgs: [Int32: [String]]) -> [String: Double] {
        guard interval > 0 else { return [:] }
        var out: [String: Double] = [:]
        for (pid, args) in launchdSimArgs {
            guard let udid = SimulatorReport.udid(inArguments: args) else { continue }
            let a = Dictionary(first.family(of: pid).map { ($0.pid, $0.cpuSeconds) }, uniquingKeysWith: { x, _ in x })
            let used = second.family(of: pid).reduce(0.0) { sum, row in sum + max(0, row.cpuSeconds - (a[row.pid] ?? row.cpuSeconds)) }
            out[udid, default: 0] += used / interval
        }
        return out
    }
}

extension MemoryRelief {
    /// Memory of each app bundle and the helpers inside it, keyed by the bundle path.
    public static func memoryByApp(_ table: ProcessTable) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for row in table.rows.values {
            guard let app = ProcessGroup.outermostApp(row.path) else { continue }
            out[app, default: 0] += row.footprint
        }
        return out
    }
}
