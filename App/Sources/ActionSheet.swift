import AppKit
import DesignSystem
import RemovalService
import ScanEngine
import SwiftUI

// MARK: - Plan

/// One thing an action works on: a file, an app, a process, a device.
struct ActionLine: Identifiable {
    var id: String
    var title: String
    var detail: String
    var bytes: Int64?
    /// A file or folder to show the Finder icon of, and to reveal.
    var path: String?
    /// Shown when there is no path.
    var symbol: String = "doc"
    /// The app whose own folder this is (Uninstaller), so it goes whole with the app.
    var ownerBundleID: String?
}

/// How one line ended.
enum ActionOutcome: Equatable {
    case done(String)
    case skipped(String)

    var isDone: Bool { if case .done = self { true } else { false } }
}

/// What the result screen offers next.
struct ActionNext {
    var label: String
    var symbol: String
    var run: @MainActor () -> Void
}

/// One action a module offers on what it found, reviewed in the shared action sheet before it
/// runs. Removal actions wait for cleaning to be switched on; live ones (quit, shut down,
/// open an updater) run as soon as they are confirmed.
struct ActionPlan: Identifiable {
    enum Kind { case removal, live }

    let id = UUID()
    var module: AppModule
    var kind: Kind
    /// The button that runs it, such as "Move to Trash" or "Quit".
    var verb: String
    var symbol: String
    var title: String
    var subtitle: String
    var lines: [ActionLine]
    /// What the total measures, such as "on disk" or "memory".
    var measure: String = "on disk"
    /// The result title, such as "Quit" or "Moved to the Trash".
    var doneVerb: String
    var note: String?
    /// The confirm note when this plan deletes right away, if it needs more than the plain line.
    var deleteNote: String?
    /// Runs one line. Removal plans have none until cleaning is switched on.
    var perform: (@MainActor (ActionLine) async -> ActionOutcome)?
    var next: ActionNext?
    /// Called once the action has finished, to look again.
    var refresh: (@MainActor () -> Void)?
    /// Hand-picked files and folders (each line has a path): moved to the Trash through the
    /// checked, receipted engine once cleaning is on.
    var handPicked = false
    /// What may sit inside a hand-picked folder (build folders and worktrees hold package files).
    var choiceScope: ChoiceScope = .personal

    /// Deleted for good instead of moved to the Trash: the "When cleaning" setting, except for
    /// the user's own files (see `CleanMode.ownFilesDeleteToo`). Simulators are always removed
    /// by Xcode, so they read as deleted too.
    var deletes: Bool { kind == .removal && (CleanMode.deletes(in: module) || module == .simulators) }

    /// The run button: "Delete" where the module would have said "Move to Trash".
    var runVerb: String { deletes && verb == "Move to Trash" ? "Delete" : verb }
    var resultVerb: String { deletes && doneVerb == "Moved to the Trash" ? "Deleted" : doneVerb }
    var confirmTitle: String { deletes ? title.replacingOccurrences(of: " to the Trash", with: "").replacingOccurrences(of: "Move ", with: "Delete ") : title }
    var confirmSubtitle: String { deletes ? subtitle.replacingOccurrences(of: " just before it moves", with: " just before it goes") : subtitle }
    static let plainDeleteNote = "Deleted for good, so the space comes back now. It cannot be put back."

    /// The same plan, marked as files the person ticked one by one.
    func pickedByHand(_ scope: ChoiceScope = .personal, refresh: (@MainActor () -> Void)? = nil) -> ActionPlan {
        var p = self
        p.handPicked = true
        p.choiceScope = scope
        if let refresh { p.refresh = refresh }
        return p
    }

    var total: Int64 { lines.compactMap(\.bytes).reduce(0, +) }
}

// MARK: - Store

/// Holds the action under review and runs it. One sheet for every module, so each action reads
/// the same way: what will happen, then it happening, then what happened.
@MainActor @Observable
final class ActionStore {
    private(set) var plan: ActionPlan?
    private(set) var stage: FlowStage = .confirm {
        // A finished run may have freed space (or used it): read free space again.
        didSet {
            guard stage == .done, oldValue != .done else { return }
            freeAfter = Self.freeNow()
            DiskChange.post()
        }
    }
    /// Free space on the home volume right before and right after the run.
    private(set) var freeBefore: Int64?
    private(set) var freeAfter: Int64?
    private static func freeNow() -> Int64? { VolumeInfo.read(for: FileManager.default.homeDirectoryForCurrentUser)?.free }

    /// "Free space went from A to B", for a real run that deleted for good.
    var freeSpaceLine: String? {
        guard let plan, plan.deletes, !isDemo, freed > 0 else { return nil }
        return CleanStore.freeSpaceLine(before: freeBefore, after: freeAfter, removed: freed)
    }
    private(set) var outcomes: [String: ActionOutcome] = [:]
    private(set) var current: String?
    private(set) var freed: Int64 = 0
    private(set) var isDemo = false
    private(set) var stoppedEarly = false
    private(set) var receipt: Receipt?
    private(set) var putBackNote: String?
    private var stopRequested = false
    private var task: Task<Void, Never>?

    var isPresented: Bool {
        get { plan != nil }
        set { if !newValue { close() } }
    }

    /// Only the confirmation is a sheet. Once the action runs it takes the module's place on
    /// the window (see `FlowStageHost`), and stays there with its result until Done.
    var sheetPresented: Bool {
        get { plan != nil && stage == .confirm }
        set { if !newValue, stage == .confirm { plan = nil } }
    }

    /// The action is running or finished, and shown on the window.
    var onStage: Bool { plan != nil && stage != .confirm }

    func present(_ plan: ActionPlan) {
        task?.cancel()
        outcomes = [:]
        current = nil
        freed = 0
        isDemo = false
        stoppedEarly = false
        stopRequested = false
        receipt = nil
        putBackNote = nil
        freeNowNote = nil
        stage = .confirm
        self.plan = plan
    }

    /// Removal plans stay locked until cleaning is switched on; a Debug demo run can play them.
    var isLocked: Bool {
        guard let plan else { return true }
        guard plan.kind == .removal else { return false }
        if !CleanStore.movingEnabled { return true }
        // Only Smart Scan's stage A runs (through CleanStore). Hand-picked and Dev removals wait
        // for their own go.
        if plan.handPicked { return !CleanStore.handPickedEnabled }
        return plan.perform == nil || !CleanStore.devRemovalEnabled
    }

    var canStart: Bool {
        guard let plan, stage == .confirm, !plan.lines.isEmpty else { return false }
        return !isLocked || CleanStore.demoRun
    }

    /// `demo` plays a made-up run over the list; the screenshot helpers always pass it, so a
    /// sample plan can never reach the removal engine.
    func start(demo: Bool = false) {
        guard canStart, let plan else { return }
        isDemo = demo || isLocked || CleanStore.demoRun
        freeBefore = Self.freeNow()
        freeAfter = nil
        withAnimation(Motion.morph) { stage = .working }
        if plan.handPicked && !isDemo { runHandPicked(plan); return }
        let perform = isDemo ? Self.demoPerform : plan.perform
        task = Task { [weak self] in
            for line in plan.lines {
                guard let self, !Task.isCancelled else { return }
                if self.stopRequested { self.stoppedEarly = true; break }
                withAnimation(Motion.settle) { self.current = line.id }
                let outcome = await perform?(line) ?? .skipped("nothing to run")
                withAnimation(Motion.settle) { self.outcomes[line.id] = outcome }
                if outcome.isDone { withAnimation(Motion.count) { self.freed += line.bytes ?? 0 } }
            }
            guard let self else { return }
            self.current = nil
            withAnimation(Motion.morph) { self.stage = .done }
            if !self.isDemo { self.record(plan); plan.refresh?() }
        }
    }

    /// Hand-picked paths: frozen with their identity now, checked again right before each moves,
    /// moved only to the Trash, written to a receipt so Put Back works.
    private func runHandPicked(_ plan: ActionPlan) {
        let picked = plan.lines.compactMap { l in
            l.path.map { ChosenPath(id: l.id, title: l.title, url: URL(fileURLWithPath: $0),
                                    scope: l.ownerBundleID == nil ? plan.choiceScope : .appData, ownerBundleID: l.ownerBundleID) }
        }
        let sizes = Dictionary(plan.lines.map { ($0.id, $0.bytes ?? 0) }, uniquingKeysWith: { a, _ in a })
        let home = FileManager.default.homeDirectoryForCurrentUser
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let checker = ChoiceChecker(home: home, runningBundleIDs: running,
                                    appFolders: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")])
        let receipts = ReceiptStore.standard(home: home)
        let stop = StopFlag()
        stopFlag = stop
        let (events, sink) = AsyncStream.makeStream(of: RemovalService.Event.self)
        Task { [weak self] in
            for await event in events {
                guard let self else { return }
                switch event {
                case .started(_, _, let title):
                    withAnimation(Motion.settle) { self.current = plan.lines.first { $0.title == title }?.id }
                case .finished(let r):
                    withAnimation(Motion.settle) { self.outcomes[r.id] = Self.outcome(r.outcome) }
                    if r.outcome.bytes > 0 { withAnimation(Motion.count) { self.freed += r.outcome.bytes } }
                }
            }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let built = ChoicePlan.build(picked, sizes: sizes, permanent: plan.deletes)
            let result = RemovalService.run(built, checker: checker, trasher: SystemTrash(), receipts: receipts,
                                            shouldStop: { stop.isSet }) { sink.yield($0) }
            sink.finish()
            await MainActor.run { [weak self] in
                guard let self else { return }
                for line in plan.lines where self.outcomes[line.id] == nil {
                    self.outcomes[line.id] = .skipped(built.items.contains { $0.id == line.id } ? (result.stoppedEarly ?? "not reached") : "already gone")
                }
                self.receipt = result.receipt
                self.stoppedEarly = result.stoppedEarly != nil
                self.current = nil
                withAnimation(Motion.morph) { self.stage = .done }
                self.record(plan)
                plan.refresh?()
            }
        }
    }

    /// Adds what a finished run did to the local stats.
    private func record(_ plan: ActionPlan) {
        let done = doneLines
        guard !done.isEmpty else { return }
        switch plan.kind {
        case .removal:
            Stats.shared.record(.clean, bytes: freed, count: done.count, module: plan.module.rawValue)
            if plan.module == .uninstaller {
                Stats.shared.record(.appUninstalled, count: done.filter { $0.path?.hasSuffix(".app") == true }.count)
            }
        case .live:
            break  // updates and memory are recorded where they happen
        }
    }

    private static func outcome(_ o: RemovalService.ItemOutcome) -> ActionOutcome {
        switch o {
        case .trashed: .done("In the Trash")
        case .deleted: .done("Deleted")
        case .alreadyGone: .done("Already gone")
        case .partly(_, let reason): .skipped(reason.hasPrefix("kept ") ? "Done, " + reason : "partly done: \(reason)")
        case .skipped(let reason): .skipped(reason)
        case .failed(let reason): .skipped("not moved: \(reason)")
        }
    }

    /// Moves everything this run sent to the Trash back where it was.
    func putBackAll() {
        guard var receipt else { return }
        let receipts = ReceiptStore.standard(home: FileManager.default.homeDirectoryForCurrentUser)
        let refresh = plan?.refresh
        Task.detached { [weak self] in
            let result = RemovalService.putBack(&receipt, trasher: SystemTrash(), receipts: receipts)
            let updated = receipt
            await MainActor.run { [weak self] in
                self?.receipt = updated
                if result.restored > 0 { Stats.shared.record(.putBack, count: result.restored) }
                self?.putBackNote = result.restored == 0 && result.notes.isEmpty ? "Nothing to put back"
                    : "Put back \(Formats.count(result.restored, "item"))" + (result.notes.isEmpty ? "" : ". " + result.notes.joined(separator: "; "))
                refresh?()
                DiskChange.post()
            }
        }
    }

    private(set) var freeNowNote: String?
    /// What this run moved to the Trash that is still there, for Free Now.
    var stillInTrash: Int64 { receipt?.trashedBytes ?? 0 }

    /// Removes for good what this run moved to the Trash (only that, never the rest of the Trash).
    func freeNow() {
        guard var receipt else { return }
        let receipts = ReceiptStore.standard(home: FileManager.default.homeDirectoryForCurrentUser)
        Task.detached { [weak self] in
            let result = RemovalService.deleteTrashed(&receipt, trasher: SystemTrash(), receipts: receipts)
            let updated = receipt
            await MainActor.run { [weak self] in
                self?.receipt = updated
                self?.freeNowNote = result.count == 0 && result.notes.isEmpty ? "Nothing left in the Trash from this run"
                    : "\(Formats.size(result.freed)) freed from the Trash" + (result.notes.isEmpty ? "." : ". Left: " + result.notes.joined(separator: "; "))
                DiskChange.post()
            }
        }
    }

    private var stopFlag: StopFlag?

    /// Finishes the line in hand, then stops.
    func stop() {
        stopRequested = true
        stopFlag?.set()
    }

    func close() {
        guard stage != .working else { return }
        plan = nil
    }

    /// A made-up run for design work: it waits and counts, and never touches a file.
    private static let demoPerform: @MainActor (ActionLine) async -> ActionOutcome = { line in
        try? await Task.sleep(for: .milliseconds(520))
        return line.id.utf8.count % 5 == 2 ? .skipped("it changed after the scan") : .done("Demo: nothing removed")
    }

    var doneLines: [ActionLine] { plan?.lines.filter { outcomes[$0.id]?.isDone == true } ?? [] }
    var leftLines: [ActionLine] { plan?.lines.filter { outcomes[$0.id].map { !$0.isDone } ?? (stage == .done) } ?? [] }
}

// MARK: - Sheet

/// The shared action sheet: review, run, result.
struct ActionSheet: View {
    @Environment(ActionStore.self) private var store
    let plan: ActionPlan
    @State private var cheer = DoneLines.random()

    var body: some View {
        let accent = plan.module.accent
        FlowSheet(stage: store.stage, accent: accent, symbol: plan.symbol, title: title, subtitle: subtitle,
                  total: store.stage == .confirm ? plan.total : store.freed,
                  totalCaption: caption,
                  progress: Double(store.outcomes.count) / Double(max(1, plan.lines.count)),
                  cheer: plan.kind == .removal && store.freed > 0 ? cheer : nil) {
            if store.stage == .done { ActionResult(plan: plan) }
            ForEach(Array(ordered.enumerated()), id: \.element.id) { index, line in
                if index > 0 || store.stage == .done { Divider().padding(.leading, 54).opacity(0.5) }
                FlowRow(line.title, detail: detail(line), bytes: line.bytes, state: state(line)) {
                    if let path = line.path {
                        FileIcon(path: path, size: 28)
                    } else {
                        SymbolBadge(symbol: line.symbol, accent: accent, size: 30)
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
        .interactiveDismissDisabled(store.stage == .working)
    }

    /// Lines left alone come first on the result, with their reasons.
    private var ordered: [ActionLine] {
        guard store.stage == .done else { return plan.lines }
        return store.leftLines + store.doneLines
    }

    private func state(_ line: ActionLine) -> FlowRowState {
        if let o = store.outcomes[line.id] { return o.isDone ? .done : .partly }
        switch store.stage {
        case .confirm: return .listed
        case .working: return store.current == line.id ? .working : .waiting
        case .done: return .partly
        }
    }

    private func detail(_ line: ActionLine) -> String {
        switch store.outcomes[line.id] {
        case .done(let s): s
        case .skipped(let reason): "Left alone: \(reason)"
        case nil: store.stage == .done ? "Left alone: stopped before it" : line.detail
        }
    }

    // MARK: Words

    private var title: String {
        switch store.stage {
        case .confirm: plan.confirmTitle
        case .working: "\(plan.runVerb)…"
        case .done:
            store.stoppedEarly ? "Stopped early"
                : store.leftLines.isEmpty ? "\(plan.resultVerb): all \(Formats.count(plan.lines.count, "item"))"
                : "\(plan.resultVerb): \(store.doneLines.count) of \(plan.lines.count)"
        }
    }

    private var subtitle: String {
        switch store.stage {
        case .confirm: return plan.confirmSubtitle
        case .working:
            return plan.lines.first { $0.id == store.current }.map { "Working on \($0.title)" } ?? "Getting ready"
        case .done:
            let left = store.leftLines.count
            return left == 0 ? "Everything went as planned." : "\(Formats.count(left, "item")) left alone, listed first with the reason."
        }
    }

    private var caption: String {
        switch store.stage {
        case .confirm: plan.measure
        case .working: "so far"
        case .done: store.isDemo ? "demo, nothing moved" : plan.measure + " given back"
        }
    }

    @ViewBuilder private var notes: some View {
        switch store.stage {
        case .confirm:
            VStack(spacing: Spacing.s) {
                if plan.deletes, !store.isLocked {
                    FlowNote(plan.deleteNote ?? ActionPlan.plainDeleteNote, symbol: "exclamationmark.triangle", tint: Palette.tier(.review))
                } else if let note = plan.note {
                    // Only Trash moves can be put back; a removal run by a tool's own command (simctl) cannot.
                    let undoable = plan.kind == .removal && !note.contains("cannot be put back")
                    FlowNote(note, symbol: undoable ? "arrow.uturn.backward.circle" : plan.kind == .removal ? "exclamationmark.triangle" : "info.circle",
                             tint: undoable ? AccentHue.success.color : plan.kind == .removal ? Palette.tier(.review) : nil)
                }
                if store.isLocked {
                    FlowNote(CleanStore.demoRun ? "Demo run: nothing moves. The sheet plays a made-up run over this list."
                             : "This kind of removal is not switched on yet, so this list cannot run. It shows exactly what would go.",
                             symbol: "lock", tint: Palette.tier(.review))
                }
            }
        case .working:
            FlowNote("Stop finishes the item in hand, then stops.", symbol: "hand.raised")
        case .done:
            if store.isDemo {
                FlowNote("Demo run: nothing was moved, so there is nothing to put back.", symbol: "eye", tint: Palette.tier(.review))
            } else if let note = store.putBackNote {
                FlowNote(note, symbol: "arrow.uturn.backward.circle", tint: AccentHue.success.color)
            } else if let note = store.freeNowNote {
                FlowNote(note, symbol: "checkmark.circle", tint: AccentHue.success.color)
            } else if plan.kind == .removal, store.stillInTrash > 0 {
                FreeNowNote(bytes: store.stillInTrash) { store.freeNow() }
            } else if plan.deletes {
                if store.freed > 0 {
                    FlowNote("Deleted for good. " + (store.freeSpaceLine ?? "The space is free now."),
                             symbol: "checkmark.circle", tint: AccentHue.success.color)
                }
            } else if plan.kind == .removal {
                FlowNote("Until you empty the Trash, everything here can be put back where it was.",
                         symbol: "arrow.uturn.backward.circle", tint: AccentHue.success.color)
            } else {
                FlowNote("Nothing was deleted. What stopped can be started again at any time.", symbol: "info.circle")
            }
        }
    }

    // MARK: Buttons

    @ViewBuilder private var leading: some View {
        if store.stage == .done, plan.kind == .removal, store.receipt?.canPutBack == true || (!plan.deletes && store.isDemo) {
            Button("Put Back All", systemImage: "arrow.uturn.backward") { store.putBackAll() }
                .buttonStyle(.action(.secondary, .large))
                .disabled(store.receipt?.canPutBack != true)
                .help(store.isDemo ? "Demo run: nothing moved" : "Put everything back where it was")
        }
    }

    @ViewBuilder private var trailing: some View {
        switch store.stage {
        case .confirm:
            Button("Cancel") { store.close() }
                .buttonStyle(.action(.secondary, .large))
                .keyboardShortcut(.cancelAction)
            if store.isLocked && !CleanStore.demoRun {
                Button("Not Switched On Yet", systemImage: "lock.fill") {}
                    .buttonStyle(.action(.primary, .large))
                    .disabled(true)
                    .help("Nothing in this list can be run by Macnolia.")
            } else {
                Button(plan.runVerb, systemImage: plan.symbol) { store.start() }
                    .buttonStyle(.action(plan.kind == .removal ? .destructive : .primary, .large))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!store.canStart)
            }
        case .working:
            Button("Stop", systemImage: "stop.fill") { store.stop() }
                .buttonStyle(.action(.secondary, .large))
        case .done:
            if let next = plan.next {
                Button(next.label, systemImage: next.symbol) {
                    store.close()
                    next.run()
                }
                .buttonStyle(.action(.secondary, .large))
            }
            Button("Done") { store.close() }
                .buttonStyle(.action(.primary, .large))
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// The top of the result: before and after, done and left alone.
struct ActionResult: View {
    @Environment(ActionStore.self) private var store
    let plan: ActionPlan
    @State private var shown = false

    var body: some View {
        let before = plan.total
        let after = max(0, before - store.freed)
        HStack(spacing: Spacing.m) {
            stat("Done", "\(store.doneLines.count)", tint: AccentHue.success.color)
            stat("Left alone", "\(store.leftLines.count)", tint: store.leftLines.isEmpty ? Palette.tertiaryText : Palette.tier(.review))
            if before > 0 {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Before and after").font(Typography.cardDetail).foregroundStyle(FlowText.detail)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Palette.tertiaryText.opacity(0.22))
                            Capsule().fill(plan.module.accent.color.gradient)
                                .frame(width: geo.size.width * (shown ? CGFloat(after) / CGFloat(before) : 1))
                        }
                    }
                    .frame(height: 6)
                    Text("\(Formats.size(before)) → \(Formats.size(after))\(store.isDemo ? " in a real run" : "")")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(Spacing.m)
        .onAppear {
            withAnimation(.easeOut(duration: 1.1).delay(0.2)) { shown = true }
        }
    }

    private func stat(_ label: String, _ value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label).font(Typography.cardDetail).foregroundStyle(FlowText.detail)
        }
        .frame(minWidth: 70, alignment: .leading)
    }
}

// MARK: - Bar

/// Says in the action bar that removal waits for cleaning to be switched on.
struct CleaningOffBadge: View {
    /// Whether this module's removal is still switched off.
    var locked = !CleanStore.movingEnabled
    /// Says "Trash only" once removal is on, for modules whose removal only ever goes to the Trash.
    var trashOnly = false
    /// The module the bar belongs to: with "Delete right away" its removals do not stop in the
    /// Trash (unless it lists the user's own files), and the chip has to say so.
    var module: AppModule?

    var body: some View {
        if !locked, trashOnly, let module, CleanMode.deletes(in: module) {
            FooterChip("Deletes for good", symbol: "trash", symbolTint: Palette.tier(.review))
                .help("Settings > Cleaning is set to Delete right away: what you pick here is removed for good and the space comes back at once. Choose Move to Trash there to be able to put things back.")
        } else if !locked, trashOnly {
            TrashOnlyBadge()
        } else if locked {
            FooterChip("Removal off", symbol: "lock", symbolTint: Palette.tier(.review))
                .help("Removal is switched off in this build. Review shows exactly what would go.")
        }
    }
}

extension View {
    /// Shows the shared action sheet when an action is under review.
    func actionSheetHost(_ store: ActionStore) -> some View {
        @Bindable var store = store
        return sheet(isPresented: $store.sheetPresented) {
            if let plan = store.plan { ActionSheet(plan: plan).environment(store) }
        }
    }
}

/// What the ticked items add up to, in the action bar.
struct SelectionCapsule: View {
    let text: String

    var body: some View {
        FooterChip(text)
    }
}

#if DEBUG
extension ActionPlan {
    /// A made-up plan for screenshots and the gallery. Nothing in it exists on disk.
    @MainActor static func sample(live: Bool) -> ActionPlan {
        let names = [("Final Cut export.mov", 4_200_000_000), ("Xcode_16.xip", 3_100_000_000), ("Holiday photos.zip", 1_800_000_000),
                     ("old-backup.dmg", 960_000_000), ("Recording 2024-03-02.m4a", 210_000_000), ("Sketches.key", 84_000_000)]
        if live {
            let procs = [("vite", 412_000_000), ("next-server", 690_000_000), ("webpack --watch", 320_000_000)]
            return ActionPlan(module: .devProcesses, kind: .live, verb: "Quit", symbol: "xmark.circle", title: "Quit 3 processes",
                              subtitle: "Each is asked to stop, the way Terminal's Control-C does.",
                              lines: procs.enumerated().map { i, p in
                                  ActionLine(id: "\(i)", title: p.0, detail: "Process \(4100 + i * 37)", bytes: Int64(p.1), symbol: "network")
                              },
                              measure: "memory", doneVerb: "Quit", note: "Anything a process had not saved is lost.",
                              perform: { line in
                                  try? await Task.sleep(for: .milliseconds(600))
                                  return line.id == "2" ? .skipped("it did not stop when asked. Its row offers Force Quit.") : .done("Quit")
                              },
                              next: ActionNext(label: "Performance", symbol: "gauge.with.dots.needle.67percent") {})
        }
        switch AppSettings.args.first(where: { $0.hasPrefix("--action-sample=") })?.split(separator: "=").last {
        case "uninstaller":
            let files = [("Example Editor.app", 412_000_000, "/Applications", "app"), ("Caches", 96_000_000, "~/Library/Caches/com.example.editor", "folder"),
                         ("Application Support", 41_000_000, "~/Library/Application Support/Example Editor", "folder"),
                         ("Preferences", 12_000, "~/Library/Preferences/com.example.editor.plist", "doc")]
            return ActionPlan(module: .uninstaller, kind: .removal, verb: "Uninstall", symbol: "trash",
                              title: "Uninstall Example Editor", subtitle: "The app and the 3 files you ticked. Each is checked again just before it moves.",
                              lines: files.map { ActionLine(id: $0.0, title: $0.0, detail: $0.2, bytes: Int64($0.1), symbol: $0.3) },
                              doneVerb: "Moved to the Trash", note: "Goes to the Trash, where you can put it back. An open app is never forced to quit.",
                              deleteNote: "Deleted for good with everything the app keeps in its own folders, documents and databases included. It cannot be put back. The app must be quit first.",
                              next: nil).pickedByHand()
        case "simulators":
            let sims = [("iPhone 15 · iOS 17.5", 6_400_000_000), ("iPad Air · iOS 17.5", 4_100_000_000), ("iOS 17.5 runtime", 7_800_000_000)]
            return ActionPlan(module: .simulators, kind: .removal, verb: "Apply Plan", symbol: "iphone.gen3",
                              title: "Apply the simulator plan", subtitle: "Devices and runtimes you ticked, through Xcode's own simctl.",
                              lines: sims.map { ActionLine(id: $0.0, title: $0.0, detail: "Remove", bytes: Int64($0.1), symbol: "iphone.gen3") },
                              doneVerb: "Removed",
                              note: "Removed simulators and runtimes cannot be put back; Xcode downloads them again when needed.",
                              perform: { _ in .done("Removed") }, next: nil)
        default:
            return ActionPlan(module: .oldLargeFiles, kind: .removal, verb: "Move to Trash", symbol: "trash",
                              title: "Move 6 files to the Trash", subtitle: "Files you ticked. Each is checked again just before it moves.",
                              lines: names.map { ActionLine(id: $0.0, title: $0.0, detail: "~/Downloads", bytes: Int64($0.1), symbol: "doc") },
                              doneVerb: "Moved to the Trash", note: "Goes to the Trash, where you can put it back.",
                              next: ActionNext(label: "Find Duplicates", symbol: "square.on.square") {}).pickedByHand()
        }
    }
}
#endif

/// What a run left in the Trash, with a way to get that space back now. Asks first: removing
/// from the Trash cannot be undone. Only what the run moved; the rest of the Trash stays.
struct FreeNowNote: View {
    let bytes: Int64
    var free: () -> Void
    @State private var asking = false

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "trash")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.tier(.review))
            Text("\(Formats.size(bytes)) is in the Trash, so it still takes up space. Keep it there to put it back, or free it now.")
                .font(.system(size: 12))
                .foregroundStyle(FlowText.detail)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Spacing.s)
            Button("Free \(Formats.size(bytes))") { asking = true }
                .buttonStyle(.action(.secondary, .small))
                .help("Remove what this run put in the Trash for good. The rest of your Trash stays.")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 2)
        .surface(.inset)
        .confirmationDialog("Remove \(Formats.size(bytes)) from the Trash for good?", isPresented: $asking) {
            Button("Remove for Good", role: .destructive) { free() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only what this run moved. The rest of your Trash stays. This cannot be undone.")
        }
    }
}
