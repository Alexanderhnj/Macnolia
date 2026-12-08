import AppKit
import CleanerCore
import DesignSystem
import RemovalService
import RuleCatalog
import ScanEngine
import SwiftUI

/// Cleaning: ticked items go after a confirmation that names each one. Every path is checked
/// again right before it goes. Safe items (they rebuild on their own) are removed for good; Your
/// call items go to the Trash, where they can be put back or freed for good from the result. A
/// receipt records what went where. A clean never empties the Trash; that is its own button (TrashEmptier).
@MainActor @Observable
final class CleanStore {
    enum Phase: Equatable { case confirming, running, finished }

    var isPresented = false
    private(set) var phase: Phase = .confirming
    private(set) var plan: RemovalPlan?
    private(set) var waiting: [RemovalPlan.Refused] = []
    private(set) var planError: String?
    private(set) var current: String?
    private(set) var currentID: String?
    /// Each planned item's area and owner, kept from the scan so the sheet can group by them.
    private(set) var groupOf: [String: RuleGroup] = [:]
    private(set) var ownerOf: [String: String] = [:]
    private(set) var doneCount = 0
    private(set) var movedSoFar: Int64 = 0
    private(set) var results: [RemovalService.ItemResult] = []
    private(set) var receipt: Receipt?
    private(set) var stoppedEarly: String?
    private(set) var putBackNote: String?
    private(set) var history: [Receipt] = []
    /// Free space on the home volume right before and right after the run.
    private(set) var freeBefore: Int64?
    private(set) var freeAfter: Int64?
    /// The run removed space for good but free space barely moved, and local snapshots exist.
    private(set) var snapshotsHolding = false
    /// What "Free Now" gave back, or why some of it stayed.
    private(set) var freeNowNote: String?
    private var stopRequested = StopFlag()
    private var task: Task<Void, Never>?

    /// Stage B: Safe and Your call items you ticked (Your call is never ticked for you).
    let policy = (try? RuleCatalog.bundled()).map(StagePolicy.stageB) ?? .stageA
    /// The master switch for removal. Stage A: Safe items from the stage A rule list, ticked by
    /// the person, each re-checked right before it goes, with a receipt.
    static let movingEnabled = true
    /// Files picked by hand (Space Map, Old & Large, Duplicates, Uninstaller: Your call items).
    /// Not part of stage A, so it has its own switch.
    static let handPickedEnabled = true
    /// Dev removals (build folders, worktrees and models to the Trash; simulators through
    /// simctl).
    static let devRemovalEnabled = true
    /// Safe items removed for good instead of moved to the Trash: they rebuild on their own, so
    /// the Trash adds no safety and holds the space. Your call and hand-picked items still go
    /// to the Trash unless "When cleaning" is set to delete right away.
    static let deleteSafeEnabled = true
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var receipts: ReceiptStore { ReceiptStore.standard(home: home) }

    /// Read once: the rules do not change while the app runs.
    private static let catalog = try? RuleCatalog.bundled()

    /// How many of these ticked items stage A would take. Drives the Move to Trash button.
    func eligible(_ items: [ScanItem]) -> [ScanItem] {
        guard let catalog = Self.catalog else { return [] }
        return items.filter { policy.refusal(for: $0, rule: catalog.rule(id: $0.ruleID)) == nil }
    }

    /// Freezes the ticked items into a plan and shows the confirmation. Smart Scan's plan
    /// (`CareStore`) prepares without the sheet: its own confirmation lists the files.
    func prepare(_ ticked: [ScanItem], present: Bool = true) {
        reset()
        groupOf = Dictionary(ticked.map { ($0.id, $0.group) }, uniquingKeysWith: { a, _ in a })
        ownerOf = Dictionary(ticked.map { ($0.id, $0.owner) }, uniquingKeysWith: { a, _ in a })
        do {
            let catalog = try RuleCatalog.bundled()
            let built = try RemovalPlan.build(from: ticked, catalog: catalog, policy: policy, deleteSafe: Self.deleteSafeEnabled,
                                              deleteYourCall: CleanMode.current == .deleteRightAway)
            plan = built.plan
            waiting = built.refused
        } catch {
            planError = String(describing: error)
        }
        isPresented = present
    }

    /// Called once when the run in hand has finished (Smart Scan's plan goes on from there).
    var onFinish: (@MainActor () -> Void)?

    private func finished() {
        let f = onFinish
        onFinish = nil
        f?()
    }

    func run(onCleaned: @escaping @MainActor ([String]) -> Void, onPartly: @escaping @MainActor ([String]) -> Void = { _ in }) {
        guard Self.movingEnabled, let plan, phase == .confirming, !plan.items.isEmpty else { return }
        phase = .running
        let checker: Revalidator
        do {
            checker = Revalidator(home: home, catalog: try RuleCatalog.bundled(), policy: policy,
                                  runningBundleIDs: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)))
        } catch {
            planError = String(describing: error)
            phase = .finished
            finished()
            return
        }
        let receipts = receipts
        let stop = stopRequested
        let home = home
        freeBefore = VolumeInfo.read(for: home)?.free
        let (events, sink) = AsyncStream.makeStream(of: RemovalService.Event.self)
        Task { [weak self] in
            for await event in events { self?.apply(event) }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var result = RemovalService.run(plan, checker: checker, trasher: SystemTrash(), receipts: receipts,
                                            shouldStop: { stop.isSet }) { sink.yield($0) }
            // Then simulators, through Xcode's simctl, each read again right before it goes.
            let sims = plan.simctlItems
            let first = plan.items.count - sims.count
            for (offset, item) in sims.enumerated() where result.stoppedEarly == nil {
                if stop.isSet { result.stoppedEarly = "Stopped"; break }
                sink.yield(.started(index: first + offset, of: plan.items.count, title: item.title))
                let done = RemovalService.ItemResult(item: item, outcome: await SimulatorSteps.run(item))
                RemovalService.record(&result.receipt, done, receipts: receipts)
                result.results.append(done)
                sink.yield(.finished(done))
            }
            sink.finish()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.results = result.results
                self.receipt = result.receipt
                self.stoppedEarly = result.stoppedEarly
                self.movedSoFar = result.bytesMoved
                self.current = nil
                self.currentID = nil
                self.measureFreeSpace(deleted: result.bytesDeleted)
                withAnimation(Motion.morph) { self.phase = .finished }
                let moved = result.results.filter { $0.outcome.bytes > 0 }.count
                if moved > 0 { Stats.shared.record(.clean, bytes: result.bytesMoved, count: moved, module: "smartScan") }
                // Items that left (or were already gone) drop out of the results.
                onCleaned(result.results.filter {
                    switch $0.outcome {
                    case .trashed, .deleted, .alreadyGone: true
                    default: false
                    }
                }.map(\.item.id))
                onPartly(result.results.filter { if case .partly = $0.outcome { true } else { false } }.map(\.item.id))
                self.loadHistory()
                DiskChange.post()
                self.finished()
            }
        }
    }

    /// Reads free space after a run. When space removed for good does not show up, a Time
    /// Machine or system snapshot is usually still holding it; macOS lets go of it on its own.
    private func measureFreeSpace(deleted: Int64) {
        let after = VolumeInfo.read(for: home)?.free
        freeAfter = after
        snapshotsHolding = false
        // APFS can take a few seconds to report freed space: read again until it settles.
        let home = home
        Task { [weak self] in
            for delay in FreeSpaceMonitor.settleDelays {
                try? await Task.sleep(for: delay)
                let now = await Task.detached { VolumeInfo.read(for: home)?.free }.value
                guard let self, let now else { return }
                let old = self.freeAfter
                withAnimation(Motion.count) { self.freeAfter = now }
                if let old, abs(old - now) <= FreeSpaceMonitor.settledWithin { return }
            }
        }
        guard deleted > 0, let before = freeBefore, let after, after - before < deleted / 2 else { return }
        Task { [weak self] in
            let snapshots = await VolumeInfo.localSnapshots()
            self?.snapshotsHolding = !snapshots.isEmpty
        }
    }

    /// "Free space went from A to B." Never claims more than this run removed for good (plus a
    /// little slack): when other apps freed space at the same time, it only says where it is now.
    nonisolated static func freeSpaceLine(before: Int64?, after: Int64?, removed: Int64) -> String? {
        guard let after else { return nil }
        guard let before, after > before, after - before <= removed + 1_000_000_000 else {
            return "Free space is now \(Formats.size(after))."
        }
        return "Free space went from \(Formats.size(before)) to \(Formats.size(after))."
    }

    /// What this run removed for good and what it left in the Trash.
    var deletedSoFar: Int64 { results.filter { r in plan?.items.first { $0.id == r.id }?.permanent == true }.map(\.outcome.bytes).reduce(0, +) }
    var trashedSoFar: Int64 { movedSoFar - deletedSoFar }
    /// What this run moved to the Trash that is still there, for Free Now.
    var stillInTrash: Int64 { receipt?.trashedBytes ?? (Self.demoRun ? trashedSoFar : 0) }

    /// Removes for good what this run moved to the Trash (only that, never the rest of the Trash).
    func freeNow() {
        guard var receipt else { return }
        let receipts = receipts
        let home = home
        Task.detached { [weak self] in
            let result = RemovalService.deleteTrashed(&receipt, trasher: SystemTrash(), receipts: receipts)
            let updated = receipt
            let after = VolumeInfo.read(for: home)?.free
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.receipt = updated
                self.freeAfter = after
                self.freeNowNote = result.count == 0 && result.notes.isEmpty ? "Nothing left in the Trash from this clean"
                    : "\(Formats.size(result.freed)) freed from the Trash" + (result.notes.isEmpty ? "." : ". Left: " + result.notes.joined(separator: "; "))
                self.loadHistory()
                DiskChange.post()
            }
        }
    }

    private func apply(_ event: RemovalService.Event) {
        guard phase == .running else { return }  // the final result has already replaced these
        switch event {
        case .started(let index, _, let title):
            current = title
            currentID = plan?.items.indices.contains(index) == true ? plan?.items[index].id : nil
        case .finished(let result):
            doneCount += 1
            results.append(result)
            withAnimation(Motion.count) { movedSoFar += result.outcome.bytes }
        }
    }

    /// Whether the sheet's Move to Trash can start: cleaning is on, or a Debug demo run was asked for.
    var canStart: Bool {
        guard let plan, !plan.items.isEmpty, phase == .confirming else { return false }
        return Self.movingEnabled || Self.demoRun
    }

    #if DEBUG
    /// `--demo-clean`: the sheet plays a made-up run over the real plan, for design work and
    /// screenshots. It only waits and counts; it never reads, moves or opens a file.
    static let demoRun = AppSettings.args.contains("--demo-clean")

    func runDemo() {
        guard Self.demoRun, let plan, phase == .confirming else { return }
        withAnimation(Motion.morph) { phase = .running }
        let items = plan.items
        task = Task { [weak self] in
            for (index, item) in items.enumerated() {
                try? await Task.sleep(for: .milliseconds(420))
                guard let self, self.phase == .running else { return }
                self.apply(.started(index: index, of: items.count, title: item.title))
                try? await Task.sleep(for: .milliseconds(380))
                // One in seven is shown as left alone, so the done state has an error to draw.
                let outcome: RemovalService.ItemOutcome = index % 7 == 5
                    ? .skipped("it changed after the scan") : item.permanent ? .deleted(bytes: item.size.bytes) : .trashed(bytes: item.size.bytes)
                self.apply(.finished(.init(item: item, outcome: outcome)))
                if self.stopRequested.isSet { break }
            }
            guard let self else { return }
            self.current = nil
            self.currentID = nil
            withAnimation(Motion.morph) { self.phase = .finished }
            self.finished()
        }
    }
    #else
    static let demoRun = false
    func runDemo() {}
    #endif

    /// Where this run's receipt is saved, to show it in Finder.
    func revealReceipt() {
        guard let receipt else { return }
        NSWorkspace.shared.activateFileViewerSelecting([receipts.url(for: receipt)])
    }

    /// Finishes the item in hand, then stops.
    func stop() { stopRequested.set() }

    func close() {
        if phase == .running { return }
        isPresented = false
    }

    /// Moves everything this run sent to the Trash back where it was.
    func putBackAll(onRestored: @escaping @MainActor () -> Void) {
        guard var receipt else { return }
        let receipts = receipts
        Task.detached { [weak self] in
            let result = RemovalService.putBack(&receipt, trasher: SystemTrash(), receipts: receipts)
            let updated = receipt
            await MainActor.run { [weak self] in
                self?.receipt = updated
                if result.restored > 0 { Stats.shared.record(.putBack, count: result.restored) }
                self?.putBackNote = result.restored == 0 && result.notes.isEmpty ? "Nothing to put back"
                    : "Put back \(Formats.count(result.restored, "item"))" + (result.notes.isEmpty ? "" : ". " + result.notes.joined(separator: "; "))
                self?.loadHistory()
                DiskChange.post()
                onRestored()
            }
        }
    }

    /// Put Back for an earlier clean, from Settings.
    func putBack(_ receipt: Receipt) {
        var copy = receipt
        let receipts = receipts
        Task.detached { [weak self] in
            let result = RemovalService.putBack(&copy, trasher: SystemTrash(), receipts: receipts)
            await MainActor.run { [weak self] in
                if result.restored > 0 { Stats.shared.record(.putBack, count: result.restored) }
                self?.loadHistory()
                DiskChange.post()
            }
        }
    }

    func openTrash() {
        NSWorkspace.shared.open(home.appendingPathComponent(".Trash", isDirectory: true))
    }

    func loadHistory() {
        let receipts = receipts
        Task.detached { [weak self] in
            let all = receipts.all()
            await MainActor.run { [weak self] in self?.history = all }
        }
    }

    private func reset() {
        phase = .confirming
        plan = nil
        waiting = []
        planError = nil
        current = nil
        currentID = nil
        doneCount = 0
        movedSoFar = 0
        results = []
        receipt = nil
        stoppedEarly = nil
        putBackNote = nil
        freeNowNote = nil
        freeBefore = nil
        freeAfter = nil
        snapshotsHolding = false
        stopRequested = StopFlag()
    }
}

/// A flag the cleaning thread reads between items.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

// MARK: - Sheet

/// The clean in one sheet: the grouped list to agree to, then each area ticking off as its
/// items move, then what was freed, what was left alone and why, and the receipt.
struct CleanSheet: View {
    @Environment(CleanStore.self) private var store
    @Environment(ScanStore.self) private var scan
    let accent: AccentHue
    @State private var expanded: Set<RuleGroup> = []
    @State private var cheer = DoneLines.random()

    private struct Area: Identifiable {
        var group: RuleGroup
        var items: [PlannedItem]
        var id: RuleGroup { group }
        var bytes: Int64 { items.map(\.size.bytes).reduce(0, +) }
    }

    private var areas: [Area] {
        let items = store.plan?.items ?? []
        let grouped = Dictionary(grouping: items) { store.groupOf[$0.id] ?? .appCaches }
        return grouped.map { Area(group: $0.key, items: $0.value.sorted { $0.size > $1.size }) }
            .sorted { $0.bytes > $1.bytes }
    }

    private var stage: FlowStage {
        switch store.phase {
        case .confirming: .confirm
        case .running: .working
        case .finished: .done
        }
    }

    var body: some View {
        let count = store.plan?.items.count ?? 0
        FlowSheet(stage: stage, accent: accent, symbol: cleans ? "sparkles" : "trash", title: title(count), subtitle: subtitle,
                  total: stage == .confirm ? (store.plan?.size ?? .zero).bytes : store.movedSoFar,
                  totalCaption: totalCaption,
                  progress: Double(store.doneCount) / Double(max(1, count)),
                  cheer: store.stoppedEarly == nil && store.movedSoFar > 0 ? cheer : nil) {
            if let error = store.planError {
                FlowRow("Nothing can run", detail: error, bytes: nil, state: .failed) {
                    SymbolBadge(symbol: "exclamationmark.triangle", accent: .uninstaller, size: 30)
                }
            } else {
                ForEach(Array(areas.enumerated()), id: \.element.id) { index, area in
                    if index > 0 { Divider().padding(.leading, 54).opacity(0.5) }
                    areaRow(area)
                    if expanded.contains(area.group) || stage == .done {
                        ForEach(area.items.filter { stage != .done || expanded.contains(area.group) || isIssue($0) }) { item in
                            itemRow(item)
                        }
                    }
                }
                if !store.waiting.isEmpty, stage == .confirm {
                    Divider().padding(.leading, 54).opacity(0.5)
                    FlowRow("Left out", detail: waitingDetail, bytes: store.waiting.map(\.item.size.bytes).reduce(0, +),
                            state: .waiting) {
                        SymbolBadge(symbol: "clock", accent: .frost, size: 30)
                    }
                }
            }
        } note: {
            notes
        } leading: {
            leading
        } trailing: {
            trailing
        }
        .interactiveDismissDisabled(store.phase == .running)
    }

    // MARK: Rows

    private func areaRow(_ area: Area) -> some View {
        let state = areaState(area)
        let moved = stage == .confirm ? area.bytes : movedBytes(area)
        return FlowRow(area.group.title, detail: areaDetail(area), bytes: moved, state: state,
                       expanded: expanded.contains(area.group),
                       onToggle: { withAnimation(Motion.settle) { toggle(area.group) } }) {
            SymbolBadge(symbol: area.group.symbol, accent: area.group.accent, size: 30)
        }
        .help(expanded.contains(area.group) ? "Hide the items" : "Show each item")
    }

    private func itemRow(_ item: PlannedItem) -> some View {
        let outcome = store.results.first { $0.id == item.id }?.outcome
        return FlowRow(item.title, detail: outcome.map { detail($0, item) } ?? location(item), bytes: item.size.bytes,
                       state: itemState(item, outcome)) {
            if let image = OwnerIcon.image(for: item.ownerBundleID) {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: 24, height: 24)
            } else if let path = item.members.first?.url.path {
                FileIcon(path: item.members.count == 1 ? path : (path as NSString).deletingLastPathComponent, size: 22)
            }
        }
        .padding(.leading, Spacing.xl)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func toggle(_ g: RuleGroup) {
        if expanded.contains(g) { expanded.remove(g) } else { expanded.insert(g) }
    }

    private func areaDetail(_ area: Area) -> String {
        let names = Array(Set(area.items.map { store.ownerOf[$0.id] ?? $0.title })).sorted()
        let shown = names.prefix(3).joined(separator: ", ")
        let more = names.count > 3 ? " and \(names.count - 3) more" : ""
        let lead = Formats.count(area.items.count, "item")
        if stage == .done {
            let issues = area.items.filter(isIssue).count
            let gone = area.items.allSatisfy(\.permanent) ? "deleted" : area.items.contains(where: \.permanent) ? "cleaned" : "in the Trash"
            return issues == 0 ? "\(lead) \(gone)" : "\(lead) · \(Formats.count(issues, "left alone", "left alone"))"
        }
        return "\(lead) · \(shown)\(more)"
    }

    private func areaState(_ area: Area) -> FlowRowState {
        guard stage != .confirm else { return .listed }
        let outcomes = area.items.compactMap { id in store.results.first { $0.id == id.id }?.outcome }
        if outcomes.count == area.items.count {
            if outcomes.allSatisfy(isMoved) { return .done }
            return outcomes.contains(where: isMoved) ? .partly : (outcomes.contains(where: isFailure) ? .failed : .partly)
        }
        if stage == .working, area.items.contains(where: { $0.id == store.currentID }) { return .working }
        return outcomes.isEmpty ? .waiting : (stage == .working ? .working : .partly)
    }

    private func itemState(_ item: PlannedItem, _ outcome: RemovalService.ItemOutcome?) -> FlowRowState {
        guard let outcome else {
            if stage == .working, store.currentID == item.id { return .working }
            return stage == .confirm ? .listed : .waiting
        }
        switch outcome {
        case .trashed, .deleted, .alreadyGone: return .done
        case .partly, .skipped: return .partly
        case .failed: return .failed
        }
    }

    private func movedBytes(_ area: Area) -> Int64 {
        area.items.compactMap { i in store.results.first { $0.id == i.id }?.outcome.bytes }.reduce(0, +)
    }

    private func isIssue(_ item: PlannedItem) -> Bool {
        guard let o = store.results.first(where: { $0.id == item.id })?.outcome else { return false }
        return !isMoved(o)
    }

    private func isMoved(_ o: RemovalService.ItemOutcome) -> Bool {
        switch o {
        case .trashed, .deleted, .alreadyGone: true
        default: false
        }
    }

    private func isFailure(_ o: RemovalService.ItemOutcome) -> Bool {
        if case .failed = o { return true }
        return false
    }

    private func location(_ item: PlannedItem) -> String {
        let first = Formats.path(item.members.first?.url.path ?? "")
        return item.members.count == 1 ? first : "\(item.members.count) items in " + (first as NSString).deletingLastPathComponent
    }

    private func detail(_ o: RemovalService.ItemOutcome, _ item: PlannedItem) -> String {
        switch o {
        case .trashed: "In the Trash"
        case .deleted: item.viaSimctl ? "Removed by Xcode" : item.tier == .safe ? "Deleted. It rebuilds on its own" : "Deleted"
        case .partly(let bytes, let reason):
            reason.hasPrefix("kept ") ? "Freed \(Formats.size(bytes)), " + reason : "Partly done: \(reason)"
        case .alreadyGone: "Already gone"
        case .skipped(let reason): "Left alone: \(reason)"
        case .failed(let reason): "Not removed: \(reason)"
        }
    }

    /// The reasons, most common first: a running simulator, or a tool only its own command clears.
    private var waitingDetail: String {
        let counts = Dictionary(grouping: store.waiting, by: \.reason).sorted { $0.value.count > $1.value.count }
        let reasons = counts.prefix(2).map { "\($0.key) (\($0.value.count))" }.joined(separator: "; ")
        return "\(Formats.count(store.waiting.count, "ticked item")) stay. \(reasons)"
    }

    // MARK: Words

    /// Whether this plan removes anything for good (Safe items), so it reads as cleaning.
    private var cleans: Bool { (store.plan?.permanentSize ?? .zero) > .zero }
    private var trashes: Bool { (store.plan?.trashSize ?? .zero) > .zero }
    /// Whether Your call items are deleted for good too ("Delete right away").
    private var deletesYourCall: Bool { store.plan?.items.contains { $0.permanent && $0.tier == .review && !$0.viaSimctl } == true }

    private var totalCaption: String {
        switch stage {
        case .confirm: cleans ? "to free" : "to move"
        case .working: cleans ? "cleaned so far" : "moved so far"
        case .done: store.trashedSoFar == 0 ? "given back" : store.deletedSoFar == 0 ? "moved to the Trash" : "cleaned"
        }
    }

    private func title(_ count: Int) -> String {
        switch stage {
        case .confirm: deletesYourCall ? "Delete \(Formats.count(count, "item"))"
            : cleans ? "Clean \(Formats.count(count, "item"))" : "Move \(Formats.count(count, "item")) to the Trash"
        case .working: deletesYourCall ? "Deleting" : cleans ? "Cleaning" : "Moving to the Trash"
        case .done:
            store.stoppedEarly != nil ? "Stopped early" : cleans ? "Cleaned" : "Moved to the Trash"
        }
    }

    private var subtitle: String {
        switch stage {
        case .confirm:
            if deletesYourCall {
                return trashes ? "Deleted for good, except your own files, which go to the Trash." : "Deleted for good, so the space comes back now. It cannot be put back."
            }
            if cleans && trashes {
                return "Safe items are removed for good: they rebuild on their own. Your call items go to the Trash, where you can put them back."
            }
            if cleans, store.plan?.simctlItems.isEmpty == false {
                return trashes ? "Caches are removed for good and simulators by Xcode. Your call items go to the Trash, where you can put them back."
                    : "Caches are removed for good: they rebuild on their own. Simulators are removed by Xcode, which makes fresh ones."
            }
            return cleans ? "All of it rebuilds on its own, so it is removed for good and the space comes back now."
                : "Everything you ticked. It goes to the Trash, where you can put it back."
        case .working: return store.current.map { "Checking and cleaning \($0)" } ?? "Getting ready"
        case .done:
            let left = store.results.filter { !isMoved($0.outcome) }.count
            guard left == 0 else { return "\(Formats.count(left, "item")) left alone, listed below with the reason." }
            var parts: [String] = []
            if store.deletedSoFar > 0 { parts.append("\(Formats.size(store.deletedSoFar)) deleted") }
            if store.stillInTrash > 0 { parts.append("\(Formats.size(store.stillInTrash)) in the Trash") }
            return parts.isEmpty ? "Everything went as planned." : parts.joined(separator: " · ")
        }
    }

    /// Simulators go through Xcode and cannot be put back; said once, in the first note.
    private var simNote: String {
        guard let sims = store.plan?.simctlItems, !sims.isEmpty else { return "" }
        return " \(sims.count == 1 ? "The simulator is" : "Simulators are") removed by Xcode and cannot be put back, with the apps and data on them."
    }

    /// "Free space 131,3 GB → 140,8 GB", when both readings exist.
    private var freeSpaceLine: String? {
        CleanStore.freeSpaceLine(before: store.freeBefore, after: store.freeAfter, removed: store.deletedSoFar)
    }

    @ViewBuilder private var notes: some View {
        switch stage {
        case .confirm:
            VStack(spacing: Spacing.s) {
                if deletesYourCall {
                    FlowNote("Each item is checked again just before it goes, and anything that changed or is in use is left alone." + simNote,
                             symbol: "checkmark.shield", tint: AccentHue.success.color)
                } else if cleans {
                    FlowNote("Each item is checked again just before it goes, and anything that changed or is in use is left alone. Safe items are caches and build data the apps make again when they need them." + simNote,
                             symbol: "checkmark.shield", tint: AccentHue.success.color)
                }
                if trashes {
                    FlowNote(cleans ? "Your call items go to the Trash, so you can put them back. You can free that space too once it is done."
                             : "Goes to the Trash, where you can put it back. Each item is checked again just before it moves, and anything that changed is left alone.",
                             symbol: "arrow.uturn.backward.circle", tint: AccentHue.success.color)
                }
                if !CleanStore.movingEnabled {
                    FlowNote(CleanStore.demoRun ? "Demo run: nothing moves. The sheet plays a made-up run over this list."
                             : "Cleaning is not switched on yet, so this list cannot run. It shows exactly what would go.",
                             symbol: "eye", tint: Palette.tier(.review))
                }
            }
        case .working:
            FlowNote("Stop finishes the item in hand, then stops.", symbol: "hand.raised")
        case .done:
            VStack(spacing: Spacing.s) {
                if let note = store.putBackNote {
                    FlowNote(note, symbol: "arrow.uturn.backward.circle", tint: AccentHue.success.color)
                } else if let note = store.stoppedEarly {
                    FlowNote(note, symbol: "pause.circle", tint: Palette.tier(.review))
                }
                if let note = store.freeNowNote {
                    FlowNote(note, symbol: "checkmark.circle", tint: AccentHue.success.color)
                } else if store.stillInTrash > 0 && store.putBackNote == nil {
                    FreeNowNote(bytes: store.stillInTrash) { store.freeNow() }
                }
                if store.deletedSoFar > 0 {
                    FlowNote([deletesYourCall ? "Deleted for good. The space is free now." : "Removed for good. The apps make it again when they need it.", freeSpaceLine].compactMap { $0 }.joined(separator: " "),
                             symbol: "sparkles", tint: AccentHue.success.color)
                }
                if store.snapshotsHolding {
                    FlowNote("A Time Machine or system snapshot still holds some of this space. macOS lets go of it on its own, usually within a day.",
                             symbol: "clock.arrow.circlepath", tint: Palette.tier(.review))
                }
            }
        }
    }

    // MARK: Buttons

    @ViewBuilder private var leading: some View {
        if stage == .done {
            Button("Show Receipt", systemImage: "doc.text") { store.revealReceipt() }
                .buttonStyle(.action(.tertiary, .large))
                .disabled(store.receipt == nil)
                .help("Show this clean's record in Finder")
            if store.receipt?.canPutBack == true {
                Button("Put Back All", systemImage: "arrow.uturn.backward") { store.putBackAll { scan.start() } }
                    .buttonStyle(.action(.secondary, .large))
                    .help("Move what this clean put in the Trash back where it was")
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch stage {
        case .confirm:
            Button("Cancel") { store.close() }
                .buttonStyle(.action(.secondary, .large))
                .keyboardShortcut(.cancelAction)
            if !CleanStore.movingEnabled && !CleanStore.demoRun {
                Button("Cleaning Is Off", systemImage: "lock.fill") {}
                    .buttonStyle(.action(.primary, .large))
                    .disabled(true)
                    .help("Moving to the Trash switches on once cleaning is confirmed")
            } else {
                Button(deletesYourCall ? "Delete" : cleans ? "Clean" : "Move to Trash", systemImage: deletesYourCall ? "trash" : cleans ? "sparkles" : "trash") {
                    // A Debug demo (`--demo-clean`) never touches a file, even with cleaning on.
                    if CleanStore.demoRun { store.runDemo() } else if CleanStore.movingEnabled { store.run(onCleaned: { ids in scan.markCleaned(ids) }, onPartly: { ids in scan.remeasure(ids) }) }
                }
                .buttonStyle(.action(.primary, .large))
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canStart)
                .help(deletesYourCall ? "Delete these items for good" : cleans ? "Remove the Safe items for good and move the rest to the Trash" : "Move these items to the Trash")
            }
        case .working:
            Button("Stop", systemImage: "stop.fill") { store.stop() }
                .buttonStyle(.action(.secondary, .large))
                .help("Finish the item in hand, then stop")
        case .done:
            Button("Done") { store.close() }
                .buttonStyle(.action(.primary, .large))
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// Short lines for the top of a done sheet, in the app's voice. One is picked at random.
enum DoneLines {
    static let all = [
        "Lighter already.", "That feels better.", "Room to breathe.", "Nice and tidy.",
        "Freshly swept.", "A little more room for you.", "Clear skies.", "Neat.",
    ]

    static func random() -> String { all.randomElement() ?? all[0] }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

/// Earlier cleans, for Settings: when, how much, and Put Back while the Trash still holds them.
struct CleanHistory: View {
    @Environment(CleanStore.self) private var store

    var body: some View {
        Group {
            if store.history.isEmpty {
                Text("No cleans yet. Each clean leaves a record here. Only what went to the Trash can be put back.")
                    .font(.callout).foregroundStyle(Palette.secondaryText)
            } else {
                ForEach(store.history.prefix(10)) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.startedAt.formatted(date: .abbreviated, time: .shortened))
                            Text(Self.summary(r))
                                .font(.caption).foregroundStyle(Palette.secondaryText)
                        }
                        Spacer()
                        if r.canPutBack { Button("Put Back") { store.putBack(r) } }
                    }
                }
            }
        }
        .task { store.loadHistory() }
    }

    /// "2 GB deleted · 1 item in the Trash": sizes when known, else how many items.
    static func summary(_ r: Receipt) -> String {
        func part(_ outcome: Receipt.Entry.Outcome, _ bytes: Int64, _ what: String) -> String? {
            let n = r.entries.filter { $0.outcome == outcome }.count
            guard n > 0 else { return nil }
            return bytes > 0 ? "\(Formats.size(bytes)) \(what)" : "\(Formats.count(n, "item")) \(what)"
        }
        return [part(.deleted, r.deletedBytes, "deleted"), part(.trashed, r.trashedBytes, "in the Trash")]
            .compactMap { $0 }.joined(separator: " · ").ifEmpty("Nothing removed")
    }
}
