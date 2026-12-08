import AppKit
import CleanerCore
import DesignSystem
import Foundation
import Observation
import RemovalService
import RuleCatalog
import ScanEngine
import SwiftUI

/// The app's one scan: its progress, its results, what is ticked and what is ignored.
/// Smart Scan, System Junk and Developer & AI are views over this.
@MainActor @Observable
final class ScanStore {
    enum Phase: Equatable { case idle, scanning, done }

    struct GroupProgress: Equatable {
        enum State: Equatable { case waiting, running, done }
        var state: State = .waiting
        var found = 0
        var bytes: ByteCount = .zero
    }

    private(set) var phase: Phase = .idle
    private(set) var groups: [RuleGroup] = []
    private(set) var progress: [RuleGroup: GroupProgress] = [:]
    private(set) var total: ByteCount = .zero
    private(set) var items: [ScanItem] = []
    /// What the scan has found so far, keyed by id, while it runs. Used for the live
    /// "safe to clean" figure, so the counter never shows space that will not be ticked.
    private var live: [String: ScanItem] = [:]
    private(set) var summary: ScanSummary?
    private(set) var loadError: String?
    var selection: Set<String> = []
    var focused: String?
    private(set) var ignored: Set<String>

    private var run: ScanRun?
    private var fullScan = false
    private var coordinator: ScanCoordinator?
    private let cache = SizeCache(file: SizeCache.defaultFile())
    private static let ignoreKey = "ignoredItems.v1"

    init() {
        ignored = Set(UserDefaults.standard.stringArray(forKey: Self.ignoreKey) ?? [])
    }

    // MARK: Scanning

    var stepTitle: String {
        let running = groups.filter { progress[$0]?.state == .running }
        if prechecking { return "Making sure each item can go" }
        guard let first = running.first else { return phase == .scanning ? "Getting ready" : "" }
        return running.count > 1 ? "\(first.stepTitle) and \(running.count - 1) more" : first.stepTitle
    }

    var finishedGroups: Int { groups.filter { progress[$0]?.state == .done }.count }

    func start(modules: Set<ScanModule> = Set(ScanModule.allCases)) {
        guard phase != .scanning else { return }
        let coordinator: ScanCoordinator
        do {
            coordinator = ScanCoordinator(catalog: try RuleCatalog.bundled(), context: .live(projectIdleDays: Prefs.projectIdle, fullDiskAccess: FullDiskAccess.check() == .granted), cache: cache)
        } catch {
            loadError = String(describing: error)
            return
        }
        self.coordinator = coordinator
        fullScan = modules == Set(ScanModule.allCases)
        groups = coordinator.groups(for: modules)
        progress = Dictionary(uniqueKeysWithValues: groups.map { ($0, GroupProgress()) })
        items = []
        live = [:]
        total = .zero
        summary = nil
        focused = nil
        animate(Motion.morph) { phase = .scanning }

        let run = coordinator.start(modules: modules)
        self.run = run
        Task { [weak self] in
            for await event in run.events {
                self?.apply(event)
            }
        }
    }

    /// Stops early; whatever was found so far stays.
    func cancel() {
        run?.cancel()
        precheckTask?.cancel()
    }

    private func apply(_ event: ScanEvent) {
        switch event {
        case .groupStarted(let g, _):
            animate(Motion.settle) { progress[g, default: .init()].state = .running }
        case .groupFinished(let g, let found, let bytes):
            animate(Motion.settle) { progress[g] = GroupProgress(state: .done, found: found, bytes: bytes) }
        case .total(let bytes):
            animate(Motion.count) { total = bytes }
        case .itemFound(let item):
            animate(Motion.count) { addLive(item) }
        case .warning, .accessIssue:
            break
        case .finished(let summary):
            // Before the results show, the check a clean runs right before anything goes runs
            // once over what was found, so only what a clean will really take is ticked.
            precheck(summary)
        }
    }

    /// Set while the after-scan check runs, for the progress line.
    private(set) var prechecking = false
    /// How long the scan and the check after it took, in seconds.
    private(set) var checkedSeconds: Double = 0
    private var precheckTask: Task<Void, Never>?

    private func precheck(_ summary: ScanSummary) {
        guard let catalog = coordinator?.catalog else {
            finish(summary, seconds: summary.duration)
            return
        }
        prechecking = true
        let items = summary.items
        let policy = StagePolicy.stageB(catalog: catalog)
        let checker = Revalidator(home: FileManager.default.homeDirectoryForCurrentUser, catalog: catalog, policy: policy,
                                  runningBundleIDs: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)))
        let started = ContinuousClock.now
        precheckTask = Task.detached(priority: .userInitiated) { [weak self] in
            let outcomes = await Precheck.run(items, catalog: catalog, policy: policy, checker: checker)
            var updated = summary
            updated.items = Precheck.apply(outcomes, to: items)
            let took = (ContinuousClock.now - started).components
            let seconds = summary.duration + Double(took.seconds) + Double(took.attoseconds) / 1e18
            let done = updated
            await MainActor.run { [weak self] in
                self?.prechecking = false
                self?.finish(done, seconds: seconds)
            }
        }
    }

    private func finish(_ summary: ScanSummary, seconds: Double) {
        self.summary = summary
        checkedSeconds = seconds
        items = summary.items
        live = [:]
        precheckTask = nil
        // Ticked for the user: Safe items the current stage of cleaning can move to the Trash.
        // Other Safe items (removed by a tool's own command, or outside the home folder) can
        // still be ticked by hand; the confirmation says which stay and why.
        selection = Set(items.filter { recommended($0) && !ignored.contains($0.id) }.map(\.id))
        animate(Motion.morph) {
            total = items.map(\.size).sum()
            phase = .done
        }
        run = nil
        if !summary.wasCancelled { Stats.shared.record(.scan, count: 1, module: fullScan ? "smartScan" : "systemJunk") }
        if fullScan { saveLastScan(date: true) }
        // Screenshot helper: open the review panel on the largest offered item.
        if AppSettings.args.contains("--focus-first") {
            focused = items.first { $0.isSelectable && $0.tier == .review }?.id
        }
    }

    /// Mirrors how the scan drops overlaps: a whole folder replaces the items found inside it,
    /// and a specific rule replaces generic app caches for the same folder.
    private func addLive(_ item: ScanItem) {
        func covered(_ i: ScanItem) -> String { (i.members.first ?? i.url).path }
        if item.memberCount <= 1 {
            let path = covered(item)
            for other in live.values where other.memberCount <= 1 {
                let o = covered(other)
                if o == path || (item.isSelectable && o.hasPrefix(path + "/")) { live[other.id] = nil }
            }
        }
        live[item.id] = item
    }

    /// While scanning: what will be ticked for you when the scan ends (Safe items the current
    /// stage of cleaning can move), for one module or all. Matches the done screen's figure.
    func safeSoFar(_ module: ScanModule? = nil, group: RuleGroup? = nil) -> ByteCount {
        live.values.filter {
            (module == nil || $0.module == module) && (group == nil || $0.group == group) && !cleanYourself($0)
                && !ignored.contains($0.id) && recommended($0)
        }.map(\.size).sum()
    }

    // MARK: Results

    func visible(_ module: ScanModule? = nil) -> [ScanItem] {
        items.filter { !ignored.contains($0.id) && (module == nil || $0.module == module) && !cleanYourself($0) }
    }

    /// What only its own tool or Finder can remove (the Trash, Docker, pnpm, Go modules, Ollama,
    /// the simulator dyld cache): shown apart with the command or place, never ticked or counted.
    func selfClean(_ module: ScanModule? = nil) -> [ScanItem] {
        items.filter { !ignored.contains($0.id) && (module == nil || $0.module == module) && cleanYourself($0) }
            .sorted { $0.size > $1.size }
    }

    /// Removed by a command Macnolia does not run, and not handled by another module either.
    func cleanYourself(_ item: ScanItem) -> Bool {
        let kind = coordinator?.catalog.rule(id: item.ruleID)?.method.kind ?? item.method.kind
        guard kind == .command || kind == .none else { return false }
        // Simulators go through simctl here; worktrees and project builds have their own modules.
        return !StagePolicy.simctlRuleIDs.contains(item.ruleID) && item.group != .worktrees && item.group != .projectBuilds
    }

    func safe(_ module: ScanModule? = nil) -> [ScanItem] { visible(module).filter { $0.tier == .safe && $0.isSelectable } }
    func review(_ module: ScanModule? = nil) -> [ScanItem] { visible(module).filter { $0.tier == .review && $0.isSelectable } }
    func blocked(_ module: ScanModule? = nil) -> [ScanItem] { visible(module).filter { !$0.isSelectable } }
    func ignoredItems(_ module: ScanModule? = nil) -> [ScanItem] {
        items.filter { ignored.contains($0.id) && (module == nil || $0.module == module) }
    }

    func selectedItems(_ module: ScanModule? = nil) -> [ScanItem] {
        visible(module).filter { selection.contains($0.id) && $0.isSelectable }
    }

    func selectedTotal(_ module: ScanModule? = nil) -> ByteCount { selectedItems(module).map(\.size).sum() }

    func item(_ id: String?) -> ScanItem? { id.flatMap { id in items.first { $0.id == id } } }

    func isSelected(_ item: ScanItem) -> Bool { selection.contains(item.id) }

    func toggle(_ item: ScanItem) {
        guard item.isSelectable else { return }
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    /// What the app ticks for the user: Safe, selectable, and movable by the current stage of
    /// cleaning. "Tick Safe Only" uses the same test, so the total never counts what cannot go.
    func recommended(_ item: ScanItem) -> Bool {
        item.tier == .safe && item.isSelectable
            && StagePolicy.stageA.refusal(for: item, rule: coordinator?.catalog.rule(id: item.ruleID)) == nil
    }

    func setAll(_ items: [ScanItem], selected: Bool) {
        for item in items where item.isSelectable {
            if selected { selection.insert(item.id) } else { selection.remove(item.id) }
        }
    }

    /// For the menu bar companion: what the last full Smart Scan offers to free safely (the
    /// recommended Safe items, the same figure "Tick Safe Only" shows), and when it ran.
    private func saveLastScan(date: Bool) {
        let safe = items.filter { !ignored.contains($0.id) && recommended($0) }
        UserDefaults.standard.set(safe.map(\.size).sum().bytes, forKey: Prefs.lastScanBytes)
        UserDefaults.standard.set(safe.count, forKey: Prefs.lastScanItems)
        if date { UserDefaults.standard.set(Date.now, forKey: Prefs.lastScanDate) }
    }

    /// Items a clean moved to the Trash (or found already gone) leave the results.
    func markCleaned(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let gone = Set(ids)
        animate(Motion.morph) {
            items.removeAll { gone.contains($0.id) }
            selection.subtract(gone)
            total = items.map(\.size).sum()
        }
        if focused.map(gone.contains) == true { focused = nil }
        if fullScan { saveLastScan(date: false) }
        // Folder sizes changed below their top level, which the cache cannot see: measure afresh.
        let cache = cache
        Task { await cache.clear() }
    }

    /// After a tool's own cleanup command: measures what is left and returns the bytes that
    /// went. An item with nothing left leaves the results.
    func remeasureAfterTool(_ item: ScanItem) async -> Int64 {
        await cache.clear()
        var left = ByteCount.zero
        for url in item.members.isEmpty ? [item.url] : item.members where FileManager.default.fileExists(atPath: url.path) {
            left = left + (await cache.size(of: url)).allocated
        }
        let freed = max(0, item.size.bytes - left.bytes)
        if left.bytes == 0 {
            markCleaned([item.id])
        } else if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].size = left
            total = items.map(\.size).sum()
        }
        return freed
    }

    /// Items a clean took only part of: what is left is measured again, so the figures show
    /// what is really still there. Members that went leave the item.
    func remeasure(_ ids: [String]) {
        let wanted = Set(ids)
        let partly = items.filter { wanted.contains($0.id) }
        guard !partly.isEmpty else { return }
        let cache = cache
        Task { [weak self] in
            await cache.clear()
            var updated: [ScanItem] = []
            for var item in partly {
                let pairs = zip(item.members, item.memberIdentities ?? item.members.map { _ in nil })
                    .filter { FileIdentity.of($0.0) != nil }
                var size = ByteCount.zero
                for (url, _) in pairs { size = size + (await cache.size(of: url)).allocated }
                item.members = pairs.map(\.0)
                item.memberIdentities = pairs.map(\.1)
                item.memberCount = max(1, item.members.count)
                item.size = size
                updated.append(item)
            }
            guard let self else { return }
            animate(Motion.morph) {
                for item in updated {
                    guard let i = self.items.firstIndex(where: { $0.id == item.id }) else { continue }
                    if item.members.isEmpty || item.size == .zero {
                        self.items.remove(at: i)
                        self.selection.remove(item.id)
                    } else {
                        self.items[i] = item
                    }
                }
                self.total = self.items.map(\.size).sum()
            }
            if self.fullScan { self.saveLastScan(date: false) }
        }
    }

    // MARK: Quit and Include

    /// Items whose app is being asked to quit.
    private(set) var quitting: Set<String> = []
    /// Apps that were asked and stayed open, by item id.
    private(set) var stillOpen: [String: String] = [:]

    /// A locked item that only waits for its app to quit.
    func canQuitToInclude(_ item: ScanItem) -> Bool { Self.appToQuit(item) != nil }

    /// The app to quit for an item to be included: a running app found by the scan, or the one
    /// the check right before cleaning named ("Quit … first").
    nonisolated static func appToQuit(_ item: ScanItem) -> String? {
        switch item.blocked {
        case .appRunning(let name): return name
        case .wontClean(let reason) where reason.hasPrefix("Quit ") && reason.hasSuffix(" first"):
            let name = String(reason.dropFirst("Quit ".count).dropLast(" first".count))
            return name.isEmpty ? nil : name
        default: return nil
        }
    }

    /// A block a fresh look can clear: the item changed since the scan, or the scan has no record.
    nonisolated static func canCheckAgain(_ item: ScanItem) -> Bool {
        guard case .wontClean(let reason) = item.blocked else { return false }
        return reason.hasPrefix("Changed since") || reason.hasPrefix("Scan again") || reason.hasPrefix("Review it again")
            || reason.hasPrefix("Its folder could not be checked")
    }

    /// Asks the app that keeps an item locked to quit (its normal Quit, never forced), waits for
    /// it, then finds and checks that one item again. Nothing else in the results changes.
    func quitAndInclude(_ item: ScanItem) {
        guard let name = Self.appToQuit(item), !quitting.contains(item.id),
              let catalog = coordinator?.catalog else { return }
        let owners = ([item.ownerBundleID] + (catalog.rule(id: item.ruleID)?.conditions.ownerNotRunning ?? [])).compactMap { $0 }
        quitting.insert(item.id)
        stillOpen[item.id] = nil
        let cache = cache
        Task { [weak self] in
            let outcome = await AppQuitter.live.quit(bundleIDs: owners, name: name)
            guard let self else { return }
            if case .stillOpen(let app) = outcome {
                self.stillOpen[item.id] = app
                self.quitting.remove(item.id)
                return
            }
            await self.checkOneAgain(item, catalog: catalog, cache: cache)
        }
    }

    /// Finds and checks one item again, the same way a scan and the check before cleaning do.
    func checkAgain(_ item: ScanItem) {
        guard !quitting.contains(item.id), let catalog = coordinator?.catalog else { return }
        quitting.insert(item.id)
        let cache = cache
        Task { [weak self] in await self?.checkOneAgain(item, catalog: catalog, cache: cache) }
    }

    private func checkOneAgain(_ item: ScanItem, catalog: RuleCatalog, cache: SizeCache) async {
        let context = ScanContext.live(projectIdleDays: Prefs.projectIdle, fullDiskAccess: FullDiskAccess.check() == .granted)
        let fresh = await Task.detached(priority: .userInitiated) { () -> ScanItem? in
            let coordinator = ScanCoordinator(catalog: catalog, context: context, cache: cache)
            guard let found = await coordinator.evaluate(itemID: item.id, ruleID: item.ruleID) else { return nil }
            let policy = StagePolicy.stageB(catalog: catalog)
            let checker = Revalidator(home: context.home, catalog: catalog, policy: policy,
                                      runningBundleIDs: Set(context.runningApps.keys))
            let outcomes = await Precheck.run([found], catalog: catalog, policy: policy, checker: checker)
            return Precheck.apply(outcomes, to: [found]).first
        }.value
        self.quitting.remove(item.id)
        animate(Motion.morph) {
            guard let i = self.items.firstIndex(where: { $0.id == item.id }) else { return }
            if let fresh {
                self.items[i] = fresh
                if self.recommended(fresh) && !self.ignored.contains(fresh.id) { self.selection.insert(fresh.id) }
            } else {
                self.items.remove(at: i)
                self.selection.remove(item.id)
            }
            self.total = self.items.map(\.size).sum()
        }
        if self.fullScan { self.saveLastScan(date: false) }
    }

    func ignore(_ item: ScanItem) {
        ignored.insert(item.id)
        selection.remove(item.id)
        if focused == item.id { focused = nil }
        saveIgnored()
    }

    func unignore(_ item: ScanItem) {
        ignored.remove(item.id)
        saveIgnored()
    }

    func unignore(id: String) {
        ignored.remove(id)
        saveIgnored()
    }

    func clearIgnored() {
        ignored = []
        saveIgnored()
    }

    private func saveIgnored() {
        UserDefaults.standard.set(Array(ignored).sorted(), forKey: Self.ignoreKey)
    }

    // MARK: Report

    func reportMarkdown() -> String? {
        guard let summary else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let shown = ScanSummary(items: summary.items.filter { !ignored.contains($0.id) }, diagnostics: summary.diagnostics,
                                duration: summary.duration, finishedAt: summary.finishedAt, wasCancelled: summary.wasCancelled)
        return MarkdownReport.make(shown, home: home, appName: AppBrand.displayName)
    }

    /// Asks where to save, then writes a new Markdown file there.
    func exportReport() {
        guard let markdown = reportMarkdown() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(AppBrand.displayName) scan report \(Date().formatted(.iso8601.year().month().day())).md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? markdown.write(to: url, atomically: true, encoding: .utf8)
    }

    func revealInFinder(_ item: ScanItem) {
        let url = item.url
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }

    var backdropState: BackdropState {
        switch phase {
        case .idle: .idle
        case .scanning: .scanning
        case .done: .done
        }
    }
}

/// Animations that respect Reduce Motion (the system setting or the debug override).
@MainActor
func animate(_ animation: Animation, _ body: () -> Void) {
    if AppSettings.reduceMotion {
        withAnimation(.easeInOut(duration: 0.2), body)
    } else {
        withAnimation(animation, body)
    }
}

/// Launch-argument overrides used to check accessibility and appearance in screenshots.
@MainActor
enum AppSettings {
    static let args = ProcessInfo.processInfo.arguments
    static let forceReduceMotion = args.contains("--reduce-motion")
    static let forceReduceTransparency = args.contains("--reduce-transparency")
    static var reduceMotion: Bool { forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func applyAppearance() {
        if args.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if args.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
    }
}

/// App icons for owners, looked up once.
@MainActor
enum OwnerIcon {
    private static var cache: [String: NSImage?] = [:]

    static func image(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[bundleID] = image
        return image
    }
}
