import AppKit
import CleanerCore
import DesignSystem
import Foundation
import Observation
import RemovalService
import ScanEngine

/// State for every Dev module. Scans are read-only. Every action runs from a plan the user
/// reviewed and confirmed: folders go to the Trash through RemovalService (checked again right
/// before each moves, with a receipt for Put Back), simulators go through simctl after a fresh
/// read, processes are asked to quit.
@MainActor @Observable
final class DevStore {
    enum Phase: Equatable { case idle, working, done }

    enum Part: String, CaseIterable, Identifiable {
        case caches, projects, worktrees, simulators, processes, models
        var id: String { rawValue }
        var module: AppModule {
            switch self {
            case .caches: .developerAI
            case .projects: .projects
            case .worktrees: .worktrees
            case .simulators: .simulators
            case .processes: .devProcesses
            case .models: .models
            }
        }
    }

    private(set) var phases: [Part: Phase] = [:]
    private(set) var finished: [Part: Date] = [:]
    private(set) var projects: [ProjectInfo] = []
    private(set) var worktrees: [WorktreeInfo] = []
    private(set) var simulators: SimulatorReport?
    private(set) var processes: [DevProcess] = []
    private(set) var models: [ModelEntry] = []
    private(set) var duplicates: [ModelDuplicate] = []
    /// What a stop action just did, for a short confirmation line.
    var notice: String?

    // Selections for the plans. Nothing is ever selected for the user.
    var hibernate: Set<String> = []
    var worktreePlan: WorktreePlanKind = .buildData
    var worktreeSelection: Set<String> = []
    var simulatorPlan: SimulatorPlanKind = .erase
    var deviceSelection: Set<String> = []
    var runtimeSelection: Set<String> = []
    var modelSelection: Set<String> = []
    /// Smart Dev Clean's ticked lines. Safe lines start ticked the first time they appear;
    /// Your call lines are only ever ticked by the user.
    var devCleanSelection: Set<String> = []
    private var devCleanSeen: Set<String> = []

    enum WorktreePlanKind: String, CaseIterable, Identifiable {
        case buildData, archive
        var id: String { rawValue }
        var title: String { self == .buildData ? "Clear Build Data" : "Remove Worktree" }
    }

    enum SimulatorPlanKind: String, CaseIterable, Identifiable {
        case erase, remove
        var id: String { rawValue }
        var title: String { self == .erase ? "Erase Data" : "Remove Device" }
    }

    private let context = ScanContext.live()
    private var tasks: [Part: Task<Void, Never>] = [:]

    /// Without Full Disk Access, Desktop, Documents and Downloads are left alone (macOS would ask)
    /// until the user chooses to include them.
    var includesConsentFolders: Bool { DevPrefs.includeConsentFolders || FullDiskAccess.check(home: context.home) == .granted }

    var skippedConsentFolders: [String] {
        includesConsentFolders ? [] : DevRoots.consentFolders(home: context.home).map(\.lastPathComponent)
    }

    func includeConsentFolders() {
        DevPrefs.includeConsentFolders = true
        refresh(.projects)
        refresh(.worktrees)
    }

    var roots: DevRoots {
        var r = DevRoots(home: context.home,
                         blocked: includesConsentFolders ? [] : DevRoots.consentFolders(home: context.home))
        r.projectRoots += DevPrefs.extraRoots.filter { !r.projectRoots.contains($0) }
        return r
    }

    func phase(_ part: Part) -> Phase { phases[part] ?? .idle }
    var anyWorking: Bool { phases.values.contains(.working) }

    func loadIfNeeded(_ part: Part, scan: ScanStore? = nil) {
        if phase(part) == .idle { refresh(part, scan: scan) }
    }

    func refresh(_ part: Part, scan: ScanStore? = nil) {
        tasks[part]?.cancel()
        phases[part] = .working
        let roots = roots
        let context = context
        tasks[part] = Task { [weak self] in
            switch part {
            case .caches:
                if let scan {
                    if scan.phase != .scanning { scan.start(modules: [.developerAI]) }
                    while scan.phase == .scanning, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
                }
            case .projects:
                let found = await WorkspaceScanner(roots: roots, gitPath: context.gitPath).projects()
                self?.projects = found
            case .worktrees:
                let found = await WorkspaceScanner(roots: roots, gitPath: context.gitPath).worktrees()
                self?.worktrees = found
            case .simulators:
                let report = await SimulatorScanner(xcrunPath: context.xcrunPath).scan()
                self?.simulators = report
            case .processes:
                let open = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
                let found = await DevProcessScanner(projectRoots: roots.projectRoots, openApps: open).scan()
                self?.processes = found
            case .models:
                let home = context.home
                let (found, dups) = await Task.detached {
                    let m = ModelLibrary(home: home).scan()
                    return (m, ModelLibrary.duplicates(m))
                }.value
                self?.models = found
                self?.duplicates = dups
            }
            guard let self, !Task.isCancelled else { return }
            self.phases[part] = .done
            self.finished[part] = Date()
            self.pruneSelections()
        }
    }

    /// Smart Dev Clean: every part at once.
    func refreshAll(scan: ScanStore) {
        devCleanSelection = []
        devCleanSeen = []
        for part in Part.allCases { refresh(part, scan: scan) }
    }

    func plan(scan: ScanStore) -> DevPlan {
        let items = scan.phase == .done ? scan.visible(.developerAI) : []
        return DevPlan.make(.init(cacheItems: items, recommendedCacheIDs: Set(items.filter(scan.recommended).map(\.id)),
                                  projects: projects.filter { !isWorktree($0) },
                                  worktrees: worktrees, simulators: simulators, processes: processes, duplicateModels: duplicates,
                                  idleDays: Prefs.projectIdle))
    }

    /// Keeps the Smart Dev Clean ticks in step with the plan: lines that left are unticked,
    /// Safe lines seen for the first time are ticked.
    func syncDevClean(_ plan: DevPlan) {
        let ids = Set(plan.lines.map(\.id))
        devCleanSelection.formIntersection(ids)
        for line in plan.lines where line.tier == .safe && !devCleanSeen.contains(line.id) { devCleanSelection.insert(line.id) }
        devCleanSeen.formUnion(ids)
    }

    func toggleDevClean(_ id: String) {
        if !devCleanSelection.insert(id).inserted { devCleanSelection.remove(id) }
    }

    private func isWorktree(_ p: ProjectInfo) -> Bool { worktrees.contains { $0.url == p.url } }

    private func pruneSelections() {
        hibernate.formIntersection(projects.filter { HibernatePolicy.protection($0) == nil }.map(\.id))
        worktreeSelection.formIntersection(worktrees.filter { verdict($0).isAllowed }.map(\.id))
        deviceSelection.formIntersection(simulators?.devices.map(\.udid) ?? [])
        runtimeSelection.formIntersection(simulators?.runtimes.filter { $0.protectedReason == nil }.map(\.identifier) ?? [])
        modelSelection.formIntersection(models.filter(\.isRemovableByPath).map(\.id))
    }

    // MARK: Worktrees

    func verdict(_ w: WorktreeInfo) -> WorktreePolicy.Verdict {
        worktreePlan == .buildData ? WorktreePolicy.clearBuildData(w) : WorktreePolicy.archive(w, idleDays: Prefs.projectIdle)
    }

    func worktreeReturns(_ w: WorktreeInfo) -> Int64 { worktreePlan == .buildData ? w.buildSize : w.totalSize }

    var worktreeSelectedBytes: Int64 {
        worktrees.filter { worktreeSelection.contains($0.id) }.reduce(0) { $0 + worktreeReturns($1) }
    }

    func toggleWorktree(_ w: WorktreeInfo) {
        guard verdict(w).isAllowed else { return }
        if !worktreeSelection.insert(w.id).inserted { worktreeSelection.remove(w.id) }
    }

    // MARK: Simulators

    func devicePlan(_ d: SimulatorDevice) -> SimulatorPlan { simulatorPlan == .erase ? .erase(d) : .removeDevice(d) }

    var simulatorSelection: (disk: Int64, memory: Int64, breaks: [String]) {
        guard let sims = simulators else { return (0, 0, []) }
        let devicePlans = sims.devices.filter { deviceSelection.contains($0.udid) }.map(devicePlan)
        let runtimePlans = sims.runtimes.filter { runtimeSelection.contains($0.identifier) }.map { SimulatorPlan.removeRuntime($0) }
        let all = devicePlans + runtimePlans
        return (all.reduce(0) { $0 + $1.disk }, all.reduce(0) { $0 + $1.memory }, Array(Set(all.flatMap(\.breaks))).sorted())
    }

    func shutDown(_ device: SimulatorDevice?) {
        guard let xcrun = context.xcrunPath else { return }
        let stopper = SimulatorStopper(xcrunPath: xcrun)
        Task {
            do {
                if let device { try await stopper.shutDown(udid: device.udid) } else { try await stopper.shutDownAll() }
                notice = device.map { "\($0.name) was shut down." } ?? "Every simulator was shut down."
            } catch {
                notice = "Could not shut down: \(error)"
            }
            refresh(.simulators)
        }
    }

    /// Shuts one device down and waits for it. Returns why it could not, or nil.
    func shutDownNow(_ device: SimulatorDevice) async -> String? {
        guard let xcrun = context.xcrunPath else { return "Xcode's command line tools are not available" }
        do {
            try await SimulatorStopper(xcrunPath: xcrun).shutDown(udid: device.udid)
            return nil
        } catch {
            return "\(error)"
        }
    }

    // MARK: Removal

    /// What one Dev plan line does when it runs.
    enum Step {
        /// A folder or file to the Trash, after a fresh read-only check.
        case trash(path: String, recheck: Recheck)
        /// A simulator device or runtime through simctl, after a fresh read of simctl.
        case simulator(SimulatorPlan)
        case quit(DevProcess)
    }

    enum Recheck {
        case none
        /// Hibernate: the project still has no uncommitted work and git does not track the folder.
        case hibernate(ProjectInfo)
        /// Remove Worktree: still clean, pushed or merged, no ignored local files, idle.
        case worktree(WorktreeInfo)
    }

    /// Runs one plan line. Folders that pass their re-check go to the Trash through the checked,
    /// receipted engine; what is left alone says why.
    func perform(_ step: Step, line: ActionLine, run: DevTrashRun) async -> ActionOutcome {
        switch step {
        case .trash(let path, let recheck):
            if let reason = await refusal(recheck, path: path) { return .skipped(reason) }
            let scope: ChoiceScope = if case .worktree = recheck { .worktree } else { .buildFolder }
            return await run.trash(id: line.id, title: line.title, path: path, bytes: line.bytes ?? 0, scope: scope)
        case .simulator(let plan):
            return await apply(plan)
        case .quit(let p):
            let alive = await quit(p)
            return alive ? .skipped("it did not stop when asked. Dev Processes offers Force Quit.") : .done("Quit")
        }
    }

    private func refusal(_ recheck: Recheck, path: String) async -> String? {
        let check = DevRecheck(gitPath: context.gitPath)
        switch recheck {
        case .none: return nil
        case .hibernate(let p): return await check.hibernate(URL(fileURLWithPath: path), of: p)
        case .worktree(let w): return await check.worktree(w, idleDays: Prefs.projectIdle)
        }
    }

    /// One simulator step: simctl is read again first, and a booted device or a runtime still
    /// needed is left alone. Shutting down runs as before; the rest goes through SimulatorRemover.
    func apply(_ plan: SimulatorPlan) async -> ActionOutcome {
        guard let xcrun = context.xcrunPath else { return .skipped("Xcode's command line tools are not available") }
        if case .shutDown(let d) = plan {
            if let error = await shutDownNow(d) { return .skipped(error) }
            return .done("Shut down")
        }
        return await SimulatorSteps.apply(plan, xcrun: xcrun)
    }

    /// The Smart Dev Clean step for one plan line, or nil when the line cannot run from here
    /// (a cache item that only Smart Scan can clean).
    func devCleanStep(_ l: DevPlan.Line, folder: DevPlan.Folder?) -> Step? {
        func key(_ prefix: String) -> String? { l.id.hasPrefix(prefix) ? String(l.id.dropFirst(prefix.count)) : nil }
        if let folder {
            if let id = key("hibernate:") {
                guard let p = projects.first(where: { $0.id == id }) else { return nil }
                return .trash(path: folder.path, recheck: .hibernate(p))
            }
            if let id = key("wt-archive:") {
                guard let w = worktrees.first(where: { $0.id == id }) else { return nil }
                return .trash(path: folder.path, recheck: .worktree(w))
            }
            if key("model:") != nil {
                let removing = Set(l.folders.map(\.path))
                guard let m = models.first(where: { $0.path.path == folder.path }),
                      DevRecheck.modelRefusal(m, keeping: models.filter { !removing.contains($0.path.path) }) == nil else { return nil }
            }
            return .trash(path: folder.path, recheck: .none)
        }
        if let udid = key("sim-stop:"), let d = simulators?.devices.first(where: { $0.udid == udid }) { return .simulator(.shutDown(d)) }
        if let udid = key("sim-remove:"), let d = simulators?.devices.first(where: { $0.udid == udid }) { return .simulator(.removeDevice(d)) }
        if let id = key("runtime:"), let r = simulators?.runtimes.first(where: { $0.identifier == id }) { return .simulator(.removeRuntime(r)) }
        if let pid = key("proc:"), let p = processes.first(where: { String($0.row.pid) == pid }) { return .quit(p) }
        return nil
    }

    /// Models the picked ones may go without: never one another kept model needs.
    func modelRefusal(_ m: ModelEntry, picked: Set<String>) -> String? {
        DevRecheck.modelRefusal(m, keeping: models.filter { !picked.contains($0.id) })
    }

    // MARK: Processes

    private let stopper = ProcessStopper()

    /// Sends a polite quit. Returns whether the process is still there a moment later, so the
    /// screen can offer Force Quit.
    func quit(_ p: DevProcess, force: Bool = false) async -> Bool {
        let outcome = stopper.quit(p.row, force: force)
        switch outcome {
        case .changed:
            notice = "That process ID now belongs to another process; nothing was sent."
            refresh(.processes)
            return false
        case .gone, .refused:
            refresh(.processes)
            return false
        case .signalled:
            try? await Task.sleep(for: .seconds(force ? 1 : 3))
            let alive = stopper.isRunning(p.row)
            if !alive { notice = "\(p.tool) (\(p.row.pid)) quit." }
            refresh(.processes)
            return alive
        }
    }
}

/// One Dev removal run: each line is deleted, or goes to the Trash ("When cleaning"), on its own through RemovalService (path
/// identity frozen now, checked again right before the move, SafetyGuard's never-touch list,
/// no links), and every line lands in one receipt, so the run can be put back from Settings.
@MainActor
final class DevTrashRun {
    private var receipt: Receipt?
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var receipts: ReceiptStore { ReceiptStore.standard(home: home) }

    /// Lines in a row that held something on the never-touch list. Like RemovalService's own
    /// limit: three in a row mean the plan no longer matches the disk, so the rest stay.
    private var protectedInARow = 0

    func trash(id: String, title: String, path: String, bytes: Int64, scope: ChoiceScope) async -> ActionOutcome {
        if protectedInARow >= 3 { return .skipped("Stopped: several items were protected, so the scan looks out of date. Scan again.") }
        let picked = [ChosenPath(id: id, title: title, url: URL(fileURLWithPath: path), scope: scope)]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        // Dev folders live in the home folder: nothing in Applications is ever taken here.
        let checker = ChoiceChecker(home: home, runningBundleIDs: running, appFolders: [])
        let permanent = CleanMode.current == .deleteRightAway
        let result = await Task.detached(priority: .userInitiated) {
            RemovalService.run(ChoicePlan.build(picked, sizes: [id: bytes], permanent: permanent), checker: checker,
                               trasher: SystemTrash(), receipts: nil)
        }.value
        if var r = receipt {
            r.entries += result.receipt.entries
            r.finishedAt = result.receipt.finishedAt
            receipt = r
        } else {
            receipt = result.receipt
        }
        if let receipt { try? receipts.save(receipt) }
        guard let outcome = result.results.first?.outcome else { return .done("Already gone") }
        if case .skipped(let reason) = outcome, reason.hasPrefix("Holds something protected") { protectedInARow += 1 } else { protectedInARow = 0 }
        switch outcome {
        case .trashed: return .done("In the Trash")
        case .deleted: return .done("Deleted")
        case .alreadyGone: return .done("Already gone")
        case .partly(_, let reason): return .skipped("partly moved: \(reason)")
        case .skipped(let reason): return .skipped(reason)
        case .failed(let reason): return .skipped("not moved: \(reason)")
        }
    }
}

/// Extra folders searched for projects, set in Settings.
enum DevPrefs {
    static let key = "pref.devExtraRoots"
    static let consentKey = "pref.devIncludeConsentFolders"

    static var includeConsentFolders: Bool {
        get { UserDefaults.standard.bool(forKey: consentKey) }
        set { UserDefaults.standard.set(newValue, forKey: consentKey) }
    }

    static var extraRoots: [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0) }
    }

    static func add(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !list.contains(url.path) { list.append(url.path) }
        UserDefaults.standard.set(list, forKey: key)
    }

    static func drop(_ path: String) {
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != path }, forKey: key)
    }
}

/// Keeps a compact record of the disk after each Space Map index of the home folder or disk,
/// for What Grew.
@MainActor @Observable
final class DiskHistory {
    static let shared = DiskHistory()
    private(set) var snapshots: [DiskSnapshot] = []
    private let store = SnapshotStore.standard()

    private init() {
        let store = store
        Task.detached {
            let loaded = store.load()
            await MainActor.run { DiskHistory.shared.snapshots = loaded }
        }
    }

    func snapshots(for root: String) -> [DiskSnapshot] { snapshots.filter { $0.root == root } }

    func record(tree: DiskTree, volume: VolumeInfo?) {
        let store = store
        let root = tree.rootPath
        let used = volume.map { Int64($0.total) - $0.free } ?? tree.totalSize
        let total = volume.map { Int64($0.total) } ?? tree.totalSize
        Task.detached(priority: .utility) {
            // Walk only the large folders near the top: four levels, 20 MB and up.
            var entries: [(path: String, size: Int64)] = []
            var level: [(id: Int32, path: String)] = [(0, root)]
            for _ in 0..<4 {
                var next: [(id: Int32, path: String)] = []
                for (id, path) in level {
                    for child in tree.children(of: id) where child.flags.contains(.directory) && child.size >= 20_000_000 {
                        let p = path == "/" ? "/" + child.name : path + "/" + child.name
                        entries.append((p, child.size))
                        next.append((child.id, p))
                    }
                }
                level = next
            }
            let snap = DiskSnapshot.make(date: Date(), root: root, used: used, total: total, entries: entries)
            let all = (try? store.append(snap)) ?? store.load()
            await MainActor.run { DiskHistory.shared.snapshots = all }
        }
    }
}

// MARK: - Simulator steps

/// One simulator removal, shared by the Simulators module and Smart Scan's Clean: simctl is read
/// again first, a booted device or a runtime still needed is left alone, and the rest goes
/// through SimulatorRemover (Xcode's own simctl, no shell).
enum SimulatorSteps {
    nonisolated static func apply(_ plan: SimulatorPlan, xcrun: String) async -> ActionOutcome {
        let now = await SimulatorScanner(xcrunPath: xcrun).scan()
        if let reason = plan.refusal(now: now) { return .skipped(reason) }
        let action: SimulatorRemover.Action
        let done: String
        switch plan {
        case .shutDown: return .skipped("nothing to run")
        case .erase(let d): action = .eraseDevice(udid: d.udid); done = "Erased"
        case .removeDevice(let d): action = .removeDevice(udid: d.udid); done = "Removed"
        case .removeRuntime(let r): action = .removeRuntime(identifier: r.identifier); done = "Removed"
        }
        do {
            try await SimulatorRemover().run(action)
            return .done(done)
        } catch {
            return .skipped("\(error)")
        }
    }

    /// A Smart Scan simulator item (a device, the unavailable ones, or a runtime), found again
    /// on a fresh read of simctl by its UDID or identifier, then removed through `apply`.
    nonisolated static func run(_ item: PlannedItem) async -> RemovalService.ItemOutcome {
        let xcrun = SimulatorRemover.xcrun
        guard FileManager.default.isExecutableFile(atPath: xcrun) else { return .skipped("Xcode's command line tools are not available") }
        guard let report = await SimulatorScanner(xcrunPath: xcrun).scan() else { return .skipped("Simulators could not be read again") }
        let key = item.id.split(separator: "|", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        let plans: [SimulatorPlan]
        switch item.ruleID {
        case "simulators.devices":
            plans = report.devices.filter { $0.udid == key }.map { .removeDevice($0) }
        case "simulators.runtimes":
            plans = report.runtimes.filter { $0.identifier == key }.map { .removeRuntime($0) }
        case "simulators.unavailable":
            // Each device folder is named by its UDID.
            let udids = Set(item.members.map(\.url.lastPathComponent))
            plans = report.devices.filter { udids.contains($0.udid) && !$0.isAvailable }.map { .removeDevice($0) }
        default:
            return .skipped("Not a simulator")
        }
        guard !plans.isEmpty else { return .alreadyGone }
        var removed = 0
        var firstSkip: String?
        for plan in plans {
            switch await apply(plan, xcrun: xcrun) {
            case .done: removed += 1
            case .skipped(let why): firstSkip = firstSkip ?? why
            }
        }
        if removed == plans.count { return .deleted(bytes: item.size.bytes) }
        if removed == 0 { return .skipped(firstSkip ?? "simctl did not remove it") }
        return .partly(bytes: item.size.bytes * Int64(removed) / Int64(plans.count), reason: firstSkip ?? "")
    }
}
