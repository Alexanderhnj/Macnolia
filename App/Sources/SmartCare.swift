import AppKit
import CleanerCore
import DesignSystem
import Observation
import RemovalService
import ScanEngine
import SwiftUI

// MARK: - Store

/// Home's clean as one plan. While the file scan runs, this checks the rest of the Mac: what holds
/// memory and, when you started the scan, which apps have updates. Only the files are on from the
/// start; the other parts wait to be added. A clean with nothing but Safe files starts at once.
/// Anything else is listed first. Then it runs in order: cleanup, the Trash, memory,
/// maintenance, updates.
@MainActor @Observable
final class CareStore {
    enum Phase: Equatable { case idle, confirming, running, finished }

    /// Parts Home leaves out on this Mac (Settings). Stored as raw values.
    static var skipped: Set<CarePart> {
        get {
            let raw = UserDefaults.standard.string(forKey: Prefs.smartScanSkips) ?? ""
            return Set(raw.split(separator: ",").compactMap { CarePart(rawValue: String($0)) })
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue).sorted().joined(separator: ","), forKey: Prefs.smartScanSkips) }
    }

    static func checks(_ part: CarePart) -> Bool { !skipped.contains(part) }

    private(set) var phase: Phase = .idle
    /// Parts the person unticked on their card.
    private(set) var partOff: Set<CarePart> = []

    // Trash
    private(set) var trashTicked = false

    // Memory
    private(set) var memoryChecking = false
    private(set) var memoryItems: [MemoryReliefItem] = []
    private(set) var memoryNow: MemoryStats?
    private(set) var memoryCheckedAt: Date?
    private var memoryOverride: [String: Bool] = [:]

    // Maintenance
    private var taskOverride: [String: Bool] = [:]

    // Updates
    private var updateOverride: [String: Bool] = [:]

    // The run
    private(set) var rows: [Row] = []
    private(set) var rowState: [String: FlowRowState] = [:]
    private(set) var rowNote: [String: String] = [:]
    private(set) var outcome: CareOutcome?
    private(set) var preparing = false
    private var memoryTask: Task<Void, Never>?
    private let context = ScanContext.live()

    var sheetPresented: Bool { phase == .confirming }

    /// One line of the confirmation and the run.
    struct Row: Identifiable, Equatable {
        var id: String
        var part: CarePart
        var title: String
        var detail: String
        var bytes: Int64?
        var symbol: String
    }

    // MARK: Checking

    /// The parts that wait to be added: everything but the files.
    private static var waiting: Set<CarePart> {
        Set(CarePart.allCases.filter { !CareDefaults.partTicked($0, hasTickedInside: true) })
    }

    /// Starts the checks that run beside the file scan. Update checks go online, so they only
    /// run when `checkUpdates` says the person asked for this scan.
    func start(apps: AppsStore, projectRoots: [URL], checkUpdates: Bool) {
        partOff = Self.waiting
        trashTicked = false
        memoryOverride = [:]
        taskOverride = [:]
        updateOverride = [:]
        if Self.checks(.memory) { checkMemory(projectRoots: projectRoots) }
        if checkUpdates, Self.checks(.updates) { self.checkUpdates(apps) }
    }

    func checkMemory(projectRoots: [URL]) {
        memoryTask?.cancel()
        memoryChecking = true
        if CleanStore.demoRun {
            memoryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self else { return }
                self.memoryItems = Self.demoMemoryItems
                self.memoryNow = DemoActions.stats(used: 26_400_000_000, cached: 5_200_000_000, pressure: .warning)
                self.memoryCheckedAt = .now
                self.memoryChecking = false
            }
            return
        }
        let xcrun = context.xcrunPath
        memoryTask = Task { [weak self] in
            let (items, stats) = await MemoryPlanning.live(projectRoots: projectRoots, xcrunPath: xcrun)
            guard let self, !Task.isCancelled else { return }
            self.memoryItems = items
            self.memoryNow = stats
            self.memoryCheckedAt = .now
            self.memoryChecking = false
        }
    }

    func checkUpdates(_ apps: AppsStore) {
        if apps.phase == .idle { apps.load() }
        Task {
            // The list of apps comes first; the update check needs it.
            for _ in 0..<240 where apps.phase != .done { try? await Task.sleep(for: .milliseconds(250)) }
            guard apps.phase == .done, !apps.checking else { return }
            if let at = apps.checkedAt, Date.now.timeIntervalSince(at) < 3600 { return }
            apps.checkUpdates()
        }
    }

    // MARK: What is ticked

    func cleanupItems(_ scan: ScanStore, _ clean: CleanStore) -> [ScanItem] { clean.eligible(scan.selectedItems()) }

    /// The Trash, when it holds something (an empty or unreadable Trash reads as 0 bytes).
    func trashEntry(_ scan: ScanStore) -> ScanItem? { scan.selfClean().first { $0.ruleID == "system.trash" && $0.size.bytes > 0 } }

    var memoryDefaults: Set<String> { CareDefaults.memoryTicked(memoryItems, pressure: memoryNow?.pressure ?? .unknown) }

    func memoryTicked(_ item: MemoryReliefItem) -> Bool { memoryOverride[item.id] ?? memoryDefaults.contains(item.id) }
    func toggleMemory(_ item: MemoryReliefItem) { memoryOverride[item.id] = !memoryTicked(item); partOff.remove(.memory) }
    var tickedMemory: [MemoryReliefItem] { memoryItems.filter(memoryTicked) }

    func taskTicked(_ task: MaintenanceTask) -> Bool { taskOverride[task.id] ?? CareDefaults.maintenanceTicked.contains(task.id) }
    func toggleTask(_ task: MaintenanceTask) { taskOverride[task.id] = !taskTicked(task); partOff.remove(.maintenance) }
    var tickedTasks: [MaintenanceTask] { MaintenanceTask.all.filter(taskTicked) }

    func installsInPlace(_ app: InstalledApp, _ apps: AppsStore) -> Bool {
        guard let info = apps.info(app) else { return false }
        switch apps.installer.route(app, info) {
        case .install, .homebrew: return true
        case .appStore, .openApp: return false
        }
    }

    func updateTicked(_ app: InstalledApp, _ apps: AppsStore) -> Bool {
        updateOverride[app.path] ?? CareDefaults.updateTicked(installsInPlace: installsInPlace(app, apps),
                                                              isRunning: apps.installer.isRunning(app))
    }

    func toggleUpdate(_ app: InstalledApp, _ apps: AppsStore) { updateOverride[app.path] = !updateTicked(app, apps); partOff.remove(.updates) }
    func tickedUpdates(_ apps: AppsStore) -> [InstalledApp] { apps.pending.filter { updateTicked($0, apps) } }

    func setTrash(_ on: Bool) { trashTicked = on; if on { partOff.remove(.trash) } }

    /// Whether anything inside the part is ticked.
    func hasTicked(_ part: CarePart, scan: ScanStore, clean: CleanStore, apps: AppsStore) -> Bool {
        switch part {
        case .cleanup: !cleanupItems(scan, clean).isEmpty
        case .trash: trashTicked && trashEntry(scan) != nil
        case .memory: !tickedMemory.isEmpty
        case .maintenance: !tickedTasks.isEmpty
        case .updates: !tickedUpdates(apps).isEmpty
        }
    }

    func isOn(_ part: CarePart, scan: ScanStore, clean: CleanStore, apps: AppsStore) -> Bool {
        Self.checks(part) && !partOff.contains(part) && hasTicked(part, scan: scan, clean: clean, apps: apps)
    }

    /// The card's tick: off keeps what is ticked inside for later; on brings back the defaults
    /// when nothing inside was ticked.
    func togglePart(_ part: CarePart, scan: ScanStore, clean: CleanStore, apps: AppsStore) {
        if isOn(part, scan: scan, clean: clean, apps: apps) {
            partOff.insert(part)
            return
        }
        partOff.remove(part)
        guard !hasTicked(part, scan: scan, clean: clean, apps: apps) else { return }
        switch part {
        case .cleanup: scan.setAll(scan.safe().filter(scan.recommended), selected: true)
        case .trash: trashTicked = true
        case .memory: for item in memoryItems where item.preselected || item.action == .purgeFileCache { memoryOverride[item.id] = true }
        case .maintenance: for id in CareDefaults.maintenanceTicked { taskOverride[id] = true }
        case .updates: for app in apps.pending where installsInPlace(app, apps) { updateOverride[app.path] = true }
        }
    }

    // MARK: Confirming

    /// The Clean button. Reads memory again when the plan is old (a simulator may be busy now).
    /// Safe files alone start at once: the page already showed what goes. Everything that cannot
    /// come back by itself, quits something or needs a password is listed first.
    func start(scan: ScanStore, clean: CleanStore, tools: ToolActions, apps: AppsStore, projectRoots: [URL]) {
        guard phase == .idle || phase == .finished, !preparing else { return }
        preparing = true
        Task {
            if isOn(.memory, scan: scan, clean: clean, apps: apps),
               Date.now.timeIntervalSince(memoryCheckedAt ?? .distantPast) > 60 {
                checkMemory(projectRoots: projectRoots)
                for _ in 0..<40 where memoryChecking { try? await Task.sleep(for: .milliseconds(150)) }
            }
            buildRows(scan: scan, clean: clean, apps: apps)
            preparing = false
            outcome = nil
            guard !rows.isEmpty else { return }
            if asksFirst(scan: scan, clean: clean) {
                animate(.smooth) { phase = .confirming }
            } else {
                run(scan: scan, clean: clean, tools: tools, apps: apps, projectRoots: projectRoots)
            }
        }
    }

    /// Whether the plan is shown once more before it runs.
    private func asksFirst(scan: ScanStore, clean: CleanStore) -> Bool {
        if UserDefaults.standard.bool(forKey: Prefs.confirmEveryClean) { return true }
        if rows.contains(where: { $0.part != .cleanup }) { return true }
        return cleanupItems(scan, clean).contains { $0.tier != .safe || StagePolicy.simctlRuleIDs.contains($0.ruleID) }
    }

    // MARK: Words for the page

    /// How far the run is, 0 to 1: finished steps, and the files done in the step in hand.
    func progress(_ clean: CleanStore) -> Double {
        guard !rows.isEmpty else { return 0 }
        var done = Double(rows.filter { [.done, .partly, .failed].contains(rowState[$0.id] ?? .listed) }.count)
        if rowState["cleanup"] == .working, let plan = clean.plan, !plan.items.isEmpty {
            done += Double(clean.doneCount) / Double(plan.items.count)
        }
        return done / Double(rows.count)
    }

    /// The step in hand, or the file while files go.
    func workingLine(_ clean: CleanStore) -> String {
        guard let row = rows.first(where: { rowState[$0.id] == .working }) else { return "Getting ready" }
        return row.id == "cleanup" ? clean.current ?? "Checking each item once more" : row.title
    }

    /// Under the freed total: the other things the run did.
    var outcomeLine: String {
        guard let o = outcome else { return "" }
        var parts = ["freed"]
        if o.memoryFreed > 0 { parts.append("\(Formats.memory(o.memoryFreed)) of memory released") }
        if o.tasksDone > 0 { parts.append(Formats.count(o.tasksDone, "task") + " done") }
        if o.appsUpdated > 0 { parts.append(Formats.count(o.appsUpdated, "app") + " updated") }
        return parts.joined(separator: " · ")
    }

    private func buildRows(scan: ScanStore, clean: CleanStore, apps: AppsStore) {
        var rows: [Row] = []
        if isOn(.cleanup, scan: scan, clean: clean, apps: apps) {
            let items = cleanupItems(scan, clean)
            var groups: [String] = []
            for i in items.sorted(by: { $0.size > $1.size }) {
                let title = ScanCategory(group: i.group, tier: i.tier).title
                if !groups.contains(title) { groups.append(title) }
            }
            let named = groups.prefix(3).joined(separator: ", ") + (groups.count > 3 ? " and \(groups.count - 3) more" : "")
            rows.append(Row(id: "cleanup", part: .cleanup, title: "Clean \(Formats.count(items.count, "item"))", detail: named,
                            bytes: items.map(\.size.bytes).reduce(0, +), symbol: CarePart.cleanup.symbol))
        }
        if isOn(.trash, scan: scan, clean: clean, apps: apps), let trash = trashEntry(scan) {
            rows.append(Row(id: "trash", part: .trash, title: "Empty the Trash", detail: "Gone for good: the Trash cannot be undone",
                            bytes: trash.size.bytes, symbol: CarePart.trash.symbol))
        }
        if isOn(.memory, scan: scan, clean: clean, apps: apps) {
            for item in tickedMemory {
                let detail = item.action == .purgeFileCache
                    ? "Inactive memory macOS keeps as cache. It fills again as you work"
                    : item.detail
                rows.append(Row(id: "mem:" + item.id, part: .memory, title: item.action == .purgeFileCache ? "Release inactive memory" : item.title,
                                detail: detail, bytes: item.bytes, symbol: Self.symbol(item.section)))
            }
        }
        if isOn(.maintenance, scan: scan, clean: clean, apps: apps) {
            for task in tickedTasks {
                rows.append(Row(id: "task:" + task.id, part: .maintenance, title: task.title, detail: task.cost, bytes: nil, symbol: task.symbol))
            }
        }
        if isOn(.updates, scan: scan, clean: clean, apps: apps) {
            for app in tickedUpdates(apps) {
                let to = apps.info(app)?.available ?? ""
                let running = apps.installer.isRunning(app)
                rows.append(Row(id: "app:" + app.path, part: .updates, title: "Update \(app.name)",
                                detail: "\(app.version) to \(to)" + (running ? ". Quits it first; it can ask you to save" : ""),
                                bytes: nil, symbol: CarePart.updates.symbol))
            }
        }
        self.rows = rows
        rowState = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, FlowRowState.listed) })
        rowNote = [:]
    }

    /// The administrator prompt is needed for these rows (named in the confirmation).
    var needsPassword: [String] {
        rows.filter { row in
            if row.id == "mem:purge" { return true }
            guard row.part == .maintenance else { return false }
            return MaintenanceTask.all.first { "task:" + $0.id == row.id }?.adminScript != nil
        }.map(\.title)
    }

    func cancel() {
        guard phase == .confirming else { return }
        animate(.smooth) { phase = .idle }
    }

    func close() {
        guard phase == .finished else { return }
        animate(.smooth) { phase = .idle }
    }

    // MARK: Running

    func run(scan: ScanStore, clean: CleanStore, tools: ToolActions, apps: AppsStore, projectRoots: [URL]) {
        guard phase != .running, !rows.isEmpty else { return }
        let rows = rows
        for row in rows { rowState[row.id] = .waiting }
        animate(.smooth) { phase = .running }
        Task {
            var out = CareOutcome()
            let demo = CleanStore.demoRun

            // 1. Files, through the same plan, re-check and receipt as Clean.
            if rows.contains(where: { $0.id == "cleanup" }) {
                set("cleanup", .working)
                clean.prepare(cleanupItems(scan, clean), present: false)
                if clean.canStart {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        clean.onFinish = { done.resume() }
                        if demo { clean.runDemo() } else {
                            clean.run(onCleaned: { scan.markCleaned($0) }, onPartly: { scan.remeasure($0) })
                        }
                    }
                    out.spaceFreed += clean.movedSoFar
                    let left = clean.results.filter { $0.outcome.bytes == 0 }.count
                    let note = "\(Formats.size(clean.movedSoFar)) freed" + (left > 0 ? ", \(Formats.count(left, "item")) left alone" : "")
                    out.results[.cleanup] = left > 0 || clean.stoppedEarly != nil ? .partly(note) : .done(note)
                    set("cleanup", left > 0 ? .partly : .done, note)
                } else {
                    let why = clean.planError ?? "Nothing could go after the check"
                    out.results[.cleanup] = .skipped(why)
                    set("cleanup", .partly, why)
                }
            }

            // 2. The Trash.
            if rows.contains(where: { $0.id == "trash" }), let item = trashEntry(scan) {
                set("trash", .working)
                await tools.listTrash()
                let state = await tools.emptyTrashNow(for: item, store: scan)
                apply(state, to: "trash", part: .trash, into: &out)
                if case .done = state { out.spaceFreed += demo ? item.size.bytes : tools.lastTrashBytes }
            }

            // 3. Memory: stop what was ticked, then purge with the maintenance prompt below.
            let memoryRows = rows.filter { $0.part == .memory }
            let actions: any MemoryReliefActions = demo ? DemoActions() : LiveMemoryReliefActions(xcrunPath: context.xcrunPath)
            let memoryBefore = memoryRows.isEmpty ? nil : await actions.sampleMemory()
            let stops = memoryItems.filter { item in item.action != .purgeFileCache && memoryRows.contains { $0.id == "mem:" + item.id } }
            if !stops.isEmpty {
                for item in stops { set("mem:" + item.id, .waiting) }
                var selection = MemoryReliefSelection(stops)
                for item in stops where !selection.ids.contains(item.id) { selection.toggle(item.id) }
                let result = await MemoryRelief.run(stops, selection: selection, actions: actions, settle: .zero) { item in
                    Task { @MainActor in self.set("mem:" + item.id, .working) }
                }
                for r in result.results {
                    switch r.result {
                    case .done: set("mem:" + r.item.id, .done, "Stopped")
                    case .stillRunning: set("mem:" + r.item.id, .partly, "Still open, maybe waiting for you to save")
                    case .failed(let why): set("mem:" + r.item.id, .failed, why)
                    }
                }
            }

            // 4. Maintenance: one administrator prompt for everything that needs root, then the rest.
            let purge = rows.contains { $0.id == "mem:purge" }
            let tasks = MaintenanceTask.all.filter { t in rows.contains { $0.id == "task:" + t.id } }
            let adminRows = tasks.filter { $0.adminScript != nil }.map { "task:" + $0.id } + (purge ? ["mem:purge"] : [])
            if !adminRows.isEmpty {
                for id in adminRows { set(id, .working) }
                let state = await tools.runAdminBatch(tasks, purge: purge)
                for id in adminRows { apply(state, to: id, part: id.hasPrefix("task:") ? .maintenance : .memory, into: &out) }
                if case .done = state { out.tasksDone += tasks.filter { $0.adminScript != nil }.count }
            }
            for task in MaintenanceTask.userTasks(tasks) {
                set("task:" + task.id, .working)
                let state = await tools.runNow(task)
                apply(state, to: "task:" + task.id, part: .maintenance, into: &out)
                if case .done = state { out.tasksDone += 1 }
            }
            if let before = memoryBefore {
                try? await Task.sleep(for: .seconds(2))
                if let after = await actions.sampleMemory() {
                    out.memoryFreed = max(0, before.used - after.used) + max(0, before.cached - after.cached)
                }
            }

            // 5. Updates, one app at a time.
            for row in rows where row.part == .updates {
                let path = String(row.id.dropFirst(4))
                guard let app = apps.available.first(where: { $0.path == path }), let info = apps.info(app) else {
                    set(row.id, .partly, "No longer needs an update")
                    continue
                }
                // Opened since the plan was made and not ticked by you: left for later, nothing quits.
                if apps.installer.isRunning(app), updateOverride[app.path] != true {
                    set(row.id, .partly, "\(app.name) is open now, so it was left for later")
                    continue
                }
                set(row.id, .working)
                if demo {
                    try? await Task.sleep(for: .seconds(1))
                    set(row.id, .done, "Demo run: nothing was installed")
                    continue
                }
                _ = await apps.installer.update(app, info)
                switch apps.installer.states[app.path] {
                case .installed(let text, _)?:
                    out.appsUpdated += 1
                    set(row.id, .done, text)
                case .handedOff(let text)?: set(row.id, .partly, text)
                case .failed(let text)?: set(row.id, .failed, text)
                default: set(row.id, .partly, "Did not finish")
                }
            }

            outcome = out
            if !memoryRows.isEmpty { Stats.shared.record(.memoryFreed, bytes: out.memoryFreed, count: stops.count) }
            animate(.smooth) { phase = .finished }
            // What the run changed is read again for the cards behind the result.
            if !memoryRows.isEmpty { checkMemory(projectRoots: projectRoots) }
        }
    }

    private func set(_ id: String, _ state: FlowRowState, _ note: String? = nil) {
        animate(.smooth) {
            rowState[id] = state
            if let note { rowNote[id] = note }
        }
    }

    private func apply(_ state: ToolActions.State, to id: String, part: CarePart, into out: inout CareOutcome) {
        switch state {
        case .done(let text):
            set(id, .done, text)
            if out.results[part] == nil { out.results[part] = .done(text) }
        case .failed(let text):
            set(id, .failed, text)
            out.results[part] = .failed(text)
        case .running:
            set(id, .working)
        }
    }

    static func symbol(_ s: MemoryReliefItem.Section) -> String {
        switch s {
        case .simulators: "iphone.gen3"
        case .devProcesses: "terminal"
        case .apps: "app"
        case .system: "memorychip"
        }
    }

    private static var demoMemoryItems: [MemoryReliefItem] {
        var input = MemoryReliefPlanner.Inputs()
        input.simulators = [SimulatorDevice(udid: "D1", name: "iPhone 17 Pro", runtime: "iOS 27.0", deviceType: "", state: "Booted",
                                            isAvailable: true, diskSize: 0, lastUsed: nil, memory: 2_310_000_000)]
        input.simulatorCPU = ["D1": 0.004]
        input.apps = [HeavyApp(pid: 501, name: "Safari", bundleID: "com.apple.Safari", memory: 3_420_000_000)]
        input.fileCache = 5_200_000_000
        input.purgeAvailable = true
        return MemoryReliefPlanner.plan(input)
    }
}

// MARK: - Review

/// One part's list with a tick per thing, what each does and what it costs.
struct CareReviewSheet: View {
    @Environment(CareStore.self) private var care
    @Environment(ScanStore.self) private var scan
    @Environment(AppsStore.self) private var apps
    @Environment(\.dismiss) private var dismiss
    let part: CarePart

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(spacing: Spacing.m) {
                SymbolBadge(symbol: part.symbol, accent: .brand, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.title).font(Typography.sectionTitle)
                    Text(subtitle)
                        .font(Typography.cardDetail)
                        .foregroundStyle(FlowText.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ScrollView {
                VStack(spacing: Spacing.xs) { rows }
                    .padding(Spacing.xs)
            }
            .frame(maxHeight: 420)
            .surface(.card)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.action(.primary, .large))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 560)
    }

    private var subtitle: String {
        switch part {
        case .cleanup: "Files that rebuild on their own."
        case .trash: "Emptying the Trash removes these for good. Nothing can bring them back."
        case .memory:
            care.memoryNow.map { m in
                "\(Formats.size(m.used)) of \(Formats.size(m.total)) in use, pressure \(m.pressure.title.lowercased()). \(m.pressure.explanation)"
            } ?? "What holds memory and can stop."
        case .maintenance: "None of these speeds up a Mac that works well. Each fixes one kind of problem; tick the ones you have."
        case .updates: "Signed downloads and Homebrew install here, old versions kept in the Trash. Open apps quit first, so they are not ticked for you."
        }
    }

    @ViewBuilder private var rows: some View {
        switch part {
        case .cleanup:
            EmptyView()
        case .trash:
            if let item = care.trashEntry(scan) {
                line(title: "Everything in the Trash", detail: "\(Formats.size(item.size.bytes)), already thrown away", on: care.trashTicked) {
                    care.setTrash(!care.trashTicked)
                }
            }
        case .memory:
            if care.memoryItems.isEmpty {
                Text(care.memoryChecking ? "Reading what holds memory…" : "No idle simulators, orphaned dev processes or heavy apps.")
                    .font(Typography.cardDetail)
                    .foregroundStyle(FlowText.detail)
                    .padding(Spacing.m)
            }
            ForEach(care.memoryItems) { item in
                let purge = item.action == .purgeFileCache
                line(title: purge ? "Release inactive memory" : item.title,
                     detail: purge ? "Needs your password. macOS keeps this as cache and fills it again as you work; it helps most right before something big."
                         : item.detail + (item.warning.map { ". " + $0 } ?? ""),
                     bytes: item.bytes, on: care.memoryTicked(item)) { care.toggleMemory(item) }
            }
        case .maintenance:
            ForEach(MaintenanceTask.all) { task in
                line(title: task.title, detail: "Helps: \(task.helps) \(task.cost)", on: care.taskTicked(task)) { care.toggleTask(task) }
            }
        case .updates:
            if apps.pending.isEmpty {
                Text(apps.checking ? "Checking for updates…" : "Every app that can say so is up to date.")
                    .font(Typography.cardDetail)
                    .foregroundStyle(FlowText.detail)
                    .padding(Spacing.m)
            }
            ForEach(apps.pending) { app in
                let info = apps.info(app)
                let running = apps.installer.isRunning(app)
                let how = care.installsInPlace(app, apps) ? (running ? "Quits it first, then updates" : "Installs here")
                    : apps.installer.verb(app, info ?? UpdateInfo(available: ""))
                line(title: app.name, detail: "\(app.version) to \(info?.available ?? "?") · \(how)",
                     on: care.updateTicked(app, apps)) { care.toggleUpdate(app, apps) }
            }
        }
    }

    private func line(title: String, detail: String, bytes: Int64? = nil, on: Bool, toggle: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            TickBox(on: on, label: "Include \(title)", toggle: toggle)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowText.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.s)
            if let bytes {
                Text(Formats.size(bytes))
                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(FlowText.detail)
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
    }
}

// MARK: - Confirmation

/// The one question Home asks, and only when the plan holds more than files that rebuild
/// themselves: what you added, each on its own line with what it costs. The run itself happens
/// on Home's page.
struct CareSheet: View {
    @Environment(CareStore.self) private var care
    @Environment(ScanStore.self) private var scan
    @Environment(CleanStore.self) private var clean
    @Environment(ToolActions.self) private var tools
    @Environment(AppsStore.self) private var apps
    @Environment(DevStore.self) private var dev

    var body: some View {
        let cleans = care.rows.contains { $0.part == .cleanup }
        let items = cleans ? care.cleanupItems(scan, clean) : []
        let safe = items.filter { $0.tier == .safe }
        let added = Dictionary(grouping: items.filter { $0.tier != .safe }) { ScanCategory(group: $0.group, tier: $0.tier) }
            .map { (category: $0.key, items: $0.value, bytes: $0.value.map(\.size.bytes).reduce(0, +)) }
            .sorted { ($0.bytes, $0.category.id) > ($1.bytes, $1.category.id) }
        let steps = care.rows.filter { $0.part != .cleanup }
        let total = items.map(\.size.bytes).reduce(0, +) + steps.filter { $0.part == .trash }.compactMap(\.bytes).reduce(0, +)
        FlowSheet(stage: .confirm, accent: AccentHue.brand, symbol: "sparkles", title: "Before it starts",
                  subtitle: "Nothing has gone yet. Each file is checked once more right before it goes.",
                  total: total, totalCaption: "of disk space to free") {
            if !safe.isEmpty {
                FlowRow("\(Formats.count(safe.count, "item")) that rebuild\(safe.count == 1 ? "s itself" : " themselves")",
                        detail: "Caches, build files and temporary files", bytes: safe.map(\.size.bytes).reduce(0, +), state: .listed) {
                    SymbolBadge(symbol: "leaf", accent: .success, size: 30)
                }
            }
            ForEach(added, id: \.category) { a in
                FlowRow(a.category.title, detail: "\(Formats.count(a.items.count, "item")). \(a.category.cost)", bytes: a.bytes, state: .listed) {
                    SymbolBadge(symbol: a.category.group.symbol, accent: a.category.group.accent, size: 30)
                }
            }
            ForEach(steps) { row in
                FlowRow(row.title, detail: row.detail, bytes: row.bytes, state: .listed) {
                    SymbolBadge(symbol: row.symbol, accent: .brand, size: 30)
                }
            }
        } note: {
            note(added: !added.isEmpty)
        } leading: {
            EmptyView()
        } trailing: {
            Button("Cancel") { care.cancel() }
                .buttonStyle(.action(.secondary, .large))
                .keyboardShortcut(.cancelAction)
            Button(cleans ? "Clean" : "Start", systemImage: "sparkles", action: run)
                .buttonStyle(.action(.primary, .large))
                .keyboardShortcut(.defaultAction)
                .disabled(care.rows.isEmpty)
                #if DEBUG
                // Screenshot helper: --care-run plays the plan, only with --demo-clean (nothing real runs).
                .task {
                    guard CleanStore.demoRun, AppSettings.args.contains("--care-run") else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    run()
                }
                #endif
        }
    }

    private func run() {
        care.run(scan: scan, clean: clean, tools: tools, apps: apps, projectRoots: dev.roots.projectRoots)
    }

    /// What cannot be undone, in one note.
    @ViewBuilder private func note(added: Bool) -> some View {
        let gone = CleanMode.current == .deleteRightAway
        let password = care.needsPassword
        let lines = [added ? (gone ? "What you added is deleted for good." : "What you added goes to the Trash.") : nil,
                     care.rows.contains { $0.part == .trash } ? "The Trash is emptied for good." : nil,
                     care.rows.contains { $0.part == .updates } ? "Each update is checked first, and the old version goes to the Trash." : nil,
                     password.isEmpty ? nil
                         : "macOS asks for your administrator password once, for: \(password.joined(separator: ", ")). \(AppBrand.displayName) never sees it."]
            .compactMap { $0 }
        if !lines.isEmpty {
            FlowNote(lines.joined(separator: " "), symbol: password.isEmpty ? "info.circle" : "lock.shield", tint: AccentHue.brand.color)
        }
    }
}

extension String {
    /// "iPhone 17 Pro, inactive memory" stays as it is; "inactive memory" becomes "Inactive memory".
    var capitalizedFirst: String {
        guard let first, first.isLowercase, dropFirst().first?.isUppercase != true else { return self }
        return prefix(1).uppercased() + dropFirst()
    }
}
