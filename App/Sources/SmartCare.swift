import AppKit
import CleanerCore
import DesignSystem
import Observation
import RemovalService
import ScanEngine
import SwiftUI

// MARK: - Store

/// Smart Scan as one plan. While the file scan runs, this checks the rest of the Mac: what holds
/// memory, which apps have updates, and which maintenance tasks are worth running. The results
/// screen shows one card per part with its own tick; Run shows the whole plan once, then does it
/// in order on the window: cleanup, the Trash, memory, maintenance, updates.
@MainActor @Observable
final class CareStore {
    enum Phase: Equatable { case idle, confirming, running, finished }

    /// Parts this Mac's Smart Scan leaves out (Settings). Stored as raw values.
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

    #if DEBUG
    /// `--care-review=<part>` opens that part's list (screenshots).
    var debugReview: CarePart?
    #endif

    var sheetPresented: Bool { phase == .confirming }
    var onStage: Bool { phase == .running || phase == .finished }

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

    /// Starts the checks that run beside the file scan.
    func start(apps: AppsStore, projectRoots: [URL]) {
        partOff = []
        trashTicked = false
        memoryOverride = [:]
        taskOverride = [:]
        updateOverride = [:]
        if Self.checks(.memory) { checkMemory(projectRoots: projectRoots) }
        if Self.checks(.updates) { checkUpdates(apps) }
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

    private func checkUpdates(_ apps: AppsStore) {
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

    /// How many things beyond files the plan does now, for the hero line.
    func stepCount(scan: ScanStore, clean: CleanStore, apps: AppsStore) -> Int {
        var n = 0
        if isOn(.trash, scan: scan, clean: clean, apps: apps) { n += 1 }
        if isOn(.memory, scan: scan, clean: clean, apps: apps) { n += tickedMemory.count }
        if isOn(.maintenance, scan: scan, clean: clean, apps: apps) { n += tickedTasks.count }
        if isOn(.updates, scan: scan, clean: clean, apps: apps) { n += tickedUpdates(apps).count }
        return n
    }

    // MARK: Confirming

    /// Reads memory again when the plan is old (a simulator may be busy now), then shows the plan.
    func prepare(scan: ScanStore, clean: CleanStore, apps: AppsStore, projectRoots: [URL]) {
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
            animate(.smooth) { phase = .confirming }
        }
    }

    private func buildRows(scan: ScanStore, clean: CleanStore, apps: AppsStore) {
        var rows: [Row] = []
        if isOn(.cleanup, scan: scan, clean: clean, apps: apps) {
            let items = cleanupItems(scan, clean)
            var groups: [String] = []
            for i in items.sorted(by: { $0.size > $1.size }) where !groups.contains(i.group.title) { groups.append(i.group.title) }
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
        guard phase == .confirming, !rows.isEmpty else { return }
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

// MARK: - Plan cards

/// "Your plan": one card per part of Smart Scan, each with its tick, what it found and a way to
/// look closer. Cleanup's Review goes to the file cards below; the others open their list.
struct CarePlanSection: View {
    @Environment(CareStore.self) private var care
    @Environment(ScanStore.self) private var scan
    @Environment(CleanStore.self) private var clean
    @Environment(AppsStore.self) private var apps
    var reviewFiles: () -> Void
    @State private var reviewing: CarePart?

    var body: some View {
        let parts = CarePart.allCases.filter { CareStore.checks($0) && ($0 != .trash || care.trashEntry(scan) != nil) }
        let on = parts.filter { care.isOn($0, scan: scan, clean: clean, apps: apps) }.count
        VStack(alignment: .leading, spacing: Spacing.s) {
            SectionHeader("Your plan") {
                Text("\(on) of \(parts.count) ticked · nothing you would miss is ticked for you")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FlowText.faint)
                    .lineLimit(1)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 196, maximum: 360), spacing: Spacing.m)], spacing: Spacing.m) {
                ForEach(parts) { part in
                    CarePartCard(part: part, figure: figure(part)) {
                        if part == .cleanup { reviewFiles() } else { reviewing = part }
                    }
                }
            }
        }
        .sheet(item: $reviewing) { part in
            CareReviewSheet(part: part)
        }
        #if DEBUG
        .onChange(of: care.debugReview) { _, part in if let part { reviewing = part } }
        #endif
    }

    private func figure(_ part: CarePart) -> CarePartCard.Figure {
        switch part {
        case .cleanup:
            let items = care.cleanupItems(scan, clean)
            return .init(value: .bytes(items.map(\.size.bytes).reduce(0, +)),
                         line: items.isEmpty ? "Nothing safe is ticked" : "\(Formats.count(items.count, "item")) that rebuild on their own",
                         action: "Review files")
        case .trash:
            let bytes = care.trashEntry(scan)?.size.bytes ?? 0
            return .init(value: .bytes(bytes), line: "Already thrown away. Emptying cannot be undone, so it is never ticked for you",
                         action: "Review")
        case .memory:
            if care.memoryChecking && care.memoryItems.isEmpty { return .init(value: .checking, line: "Reading what holds memory", action: "Review") }
            let pressure = care.memoryNow?.pressure ?? .unknown
            let ticked = care.tickedMemory
            let line: String = if !ticked.isEmpty {
                ticked.map { $0.action == .purgeFileCache ? "inactive memory" : $0.title.replacingOccurrences(of: "Shut down ", with: "") }
                    .joined(separator: ", ").capitalizedFirst
            } else if pressure == .normal {
                "Pressure is normal: nothing needs stopping"
            } else {
                "Nothing idle to stop. Quitting an app frees the most"
            }
            return .init(value: .text("Pressure \(pressure.title.lowercased())", pressureColor(pressure)), line: line, action: "Review")
        case .maintenance:
            let n = care.tickedTasks.count
            return .init(value: .count(n, "task"), line: care.tickedTasks.map(\.title).joined(separator: ", ").ifEmpty("Each task says when it helps"),
                         action: "Review")
        case .updates:
            if apps.checking || apps.phase != .done { return .init(value: .checking, line: "Asking each app for its newest version", action: "Review") }
            let pending = apps.pending
            let ticked = care.tickedUpdates(apps)
            if pending.isEmpty { return .init(value: .text("Up to date", AccentHue.success.color), line: "Every app that can say so is current", action: "Review") }
            let open = pending.count - ticked.count
            return .init(value: .count(pending.count, "update"),
                         line: ticked.isEmpty ? "Open apps and App Store apps wait for you" : ticked.map(\.name).joined(separator: ", ")
                            + (open > 0 ? ". \(open) more wait for you" : ""),
                         action: "Review")
        }
    }
}

struct CarePartCard: View {
    enum Value: Equatable {
        case bytes(Int64)
        case count(Int, String)
        case text(String, Color)
        case checking
    }

    struct Figure: Equatable {
        var value: Value
        var line: String
        var action: String
    }

    @Environment(CareStore.self) private var care
    @Environment(ScanStore.self) private var scan
    @Environment(CleanStore.self) private var clean
    @Environment(AppsStore.self) private var apps
    @Environment(\.colorScheme) private var colorScheme
    let part: CarePart
    let figure: Figure
    var review: () -> Void
    @State private var hovered = false

    private var accent: AccentHue {
        switch part {
        case .cleanup: .systemJunk
        case .trash: .uninstaller
        case .memory: .performance
        case .maintenance: .brand
        case .updates: .updater
        }
    }

    var body: some View {
        let on = care.isOn(part, scan: scan, clean: clean, apps: apps)
        let can = care.hasTicked(part, scan: scan, clean: clean, apps: apps) || figure.value != .checking
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                SymbolBadge(symbol: part.symbol, accent: accent, size: 30)
                Text(part.title)
                    .font(Typography.cardTitle)
                    .lineLimit(1)
                Spacer(minLength: 0)
                TickBox(on: on, label: "Include \(part.title)") {
                    withAnimation(Motion.settle) { care.togglePart(part, scan: scan, clean: clean, apps: apps) }
                }
                .disabled(!can)
                .opacity(can ? 1 : 0.4)
            }
            value
                .frame(height: 31, alignment: .bottomLeading)
            Text(figure.line)
                .font(Typography.cardDetail)
                .foregroundStyle(FlowText.detail)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
            Button(action: review) {
                HStack(spacing: Spacing.xs) {
                    Text(figure.action)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent.text(dark: colorScheme == .dark))
            }
            .buttonStyle(.plain)
        }
        .padding(Spacing.m + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect(cornerRadius: Radius.card))
        .onTapGesture(perform: review)
        .glassEffect(.regular.tint(on ? accent.color.opacity(colorScheme == .dark ? 0.16 : 0.12) : nil).interactive(),
                     in: .rect(cornerRadius: Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(accent.color.opacity(on ? 0.6 : 0), lineWidth: 1.5)
        }
        .scaleEffect(hovered ? 1.01 : 1)
        .onHover { h in withAnimation(Motion.pop) { hovered = h } }
        .animation(Motion.settle, value: on)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(part.title)
        .accessibilityAction(named: "Review", review)
    }

    @ViewBuilder private var value: some View {
        switch figure.value {
        case .bytes(let bytes):
            let parts = Formats.sizeParts(bytes)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(parts.value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: Double(bytes)))
                Text(parts.unit)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(FlowText.detail)
            }
            .animation(Motion.count, value: bytes)
        case .count(let n, let noun):
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(n)")
                    .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: Double(n)))
                Text(n == 1 ? noun : noun + "s")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(FlowText.detail)
            }
        case .text(let text, let tint):
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(text)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
            }
        case .checking:
            HStack(spacing: Spacing.s) {
                FlowSpinner()
                Text("Checking")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(FlowText.detail)
            }
            .environment(\.moduleAccent, accent)
        }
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

// MARK: - Confirmation, run and result

struct CareSheet: View {
    @Environment(CareStore.self) private var care
    @Environment(ScanStore.self) private var scan
    @Environment(CleanStore.self) private var clean
    @Environment(ToolActions.self) private var tools
    @Environment(AppsStore.self) private var apps
    @Environment(DevStore.self) private var dev
    @State private var cheer = DoneLines.random()
    private let accent = AppModule.smartScan.accent

    private var stage: FlowStage {
        switch care.phase {
        case .idle, .confirming: .confirm
        case .running: .working
        case .finished: .done
        }
    }

    var body: some View {
        FlowSheet(stage: stage, accent: accent, symbol: "sparkles", title: title, subtitle: subtitle,
                  total: total, totalCaption: caption, progress: progress,
                  cheer: stage == .done && (care.outcome?.spaceFreed ?? 0) > 0 ? cheer : nil) {
            ForEach(Array(care.rows.enumerated()), id: \.element.id) { index, row in
                if index > 0, care.rows[index - 1].part != row.part {
                    Divider().padding(.leading, 54).opacity(0.5)
                }
                FlowRow(row.title, detail: detail(row), bytes: row.bytes, state: care.rowState[row.id] ?? .listed) {
                    SymbolBadge(symbol: row.symbol, accent: accent(row.part), size: 30)
                }
            }
        } note: {
            notes
        } leading: {
            if stage == .done, clean.receipt != nil {
                Button("Show Receipt", systemImage: "doc.text") { clean.revealReceipt() }
                    .buttonStyle(.action(.tertiary, .large))
                    .help("Show the record of what was cleaned, in Finder")
            }
        } trailing: {
            switch stage {
            case .confirm:
                Button("Cancel") { care.cancel() }
                    .buttonStyle(.action(.secondary, .large))
                    .keyboardShortcut(.cancelAction)
                Button("Run", systemImage: "sparkles") {
                    care.run(scan: scan, clean: clean, tools: tools, apps: apps, projectRoots: dev.roots.projectRoots)
                }
                .buttonStyle(.action(.primary, .large))
                .keyboardShortcut(.defaultAction)
                .disabled(care.rows.isEmpty)
                #if DEBUG
                // Screenshot helper: --care-run plays the plan, only with --demo-clean (nothing real runs).
                .task {
                    guard CleanStore.demoRun, AppSettings.args.contains("--care-run") else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    care.run(scan: scan, clean: clean, tools: tools, apps: apps, projectRoots: dev.roots.projectRoots)
                }
                #endif
            case .working:
                Button("Stop", systemImage: "stop.fill") { clean.stop() }
                    .buttonStyle(.action(.secondary, .large))
                    .disabled(clean.phase != .running)
                    .help("Stops the file cleanup after the item in hand")
            case .done:
                Button("Done") { care.close(); clean.close() }
                    .buttonStyle(.action(.primary, .large))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .interactiveDismissDisabled(care.phase == .running)
    }

    private func accent(_ part: CarePart) -> AccentHue {
        switch part {
        case .cleanup: .systemJunk
        case .trash: .uninstaller
        case .memory: .performance
        case .maintenance: .brand
        case .updates: .updater
        }
    }

    private func detail(_ row: CareStore.Row) -> String {
        if row.id == "cleanup", care.rowState[row.id] == .working, let plan = clean.plan {
            return "\(clean.doneCount) of \(plan.items.count)" + (clean.current.map { " · \($0)" } ?? "")
        }
        return care.rowNote[row.id] ?? row.detail
    }

    private var title: String {
        switch stage {
        case .confirm: care.rows.count == 1 ? "1 step" : "\(care.rows.count) steps"
        case .working: "Running your plan"
        case .done: "Plan done"
        }
    }

    private var subtitle: String {
        switch stage {
        case .confirm: return "Each file is checked again right before it goes."
        case .working: return care.rows.first { care.rowState[$0.id] == .working }.map { "\($0.title)…" } ?? "Starting…"
        case .done:
            guard let o = care.outcome else { return "" }
            var parts: [String] = []
            if o.memoryFreed > 0 { parts.append("\(Formats.size(o.memoryFreed)) of memory released") }
            if o.tasksDone > 0 { parts.append(Formats.count(o.tasksDone, "task") + " done") }
            if o.appsUpdated > 0 { parts.append(Formats.count(o.appsUpdated, "app") + " updated") }
            return parts.isEmpty ? "Every step is listed with how it went." : parts.joined(separator: " · ").capitalizedFirst + "."
        }
    }

    private var total: Int64 {
        switch stage {
        case .confirm: care.rows.filter { $0.part == .cleanup || $0.part == .trash }.compactMap(\.bytes).reduce(0, +)
        case .working: clean.movedSoFar
        case .done: care.outcome?.spaceFreed ?? 0
        }
    }

    private var caption: String {
        switch stage {
        case .confirm: "of disk space to free"
        case .working: "freed so far"
        case .done: "of disk space freed"
        }
    }

    private var progress: Double? {
        guard stage == .working, !care.rows.isEmpty else { return nil }
        let finished = care.rows.filter { [.done, .partly, .failed].contains(care.rowState[$0.id] ?? .listed) }.count
        return Double(finished) / Double(care.rows.count)
    }

    @ViewBuilder private var notes: some View {
        switch stage {
        case .confirm:
            // What cannot be undone first, in one note, so it shows without scrolling.
            let lines = [care.rows.contains { $0.part == .cleanup } ? "Safe files are removed for good: they rebuild on their own."
                             + (CleanMode.current == .deleteRightAway ? "" : " Your call files go to the Trash.") : nil,
                         care.rows.contains { $0.part == .trash } ? "The Trash is emptied for good." : nil,
                         care.rows.contains { $0.part == .updates } ? "Each update is checked first, and the old version goes to the Trash." : nil,
                         care.needsPassword.isEmpty ? nil
                             : "macOS asks for your administrator password once, for: \(care.needsPassword.joined(separator: ", ")). Macnolia never sees it."]
                .compactMap { $0 }
            if !lines.isEmpty {
                FlowNote(lines.joined(separator: " "), symbol: care.needsPassword.isEmpty ? "checkmark.shield" : "lock.shield",
                         tint: AccentHue.success.color)
            }
        case .working:
            FlowNote("Steps run one at a time. Apps can ask you to save before they quit.", symbol: "hourglass")
        case .done:
            if let o = care.outcome, o.memoryFreed > 0 {
                FlowNote("macOS fills free memory with cache again as you work. That is normal and quick to hand back.", symbol: "info.circle")
            }
            if let line = CleanStore.freeSpaceLine(before: clean.freeBefore, after: clean.freeAfter, removed: care.outcome?.spaceFreed ?? 0),
               care.rows.contains(where: { $0.part == .cleanup }) {
                FlowNote(line, symbol: "internaldrive")
            }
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
