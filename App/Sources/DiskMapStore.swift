import AppKit
import CleanerCore
import DesignSystem
import Foundation
import Observation
import RemovalService
import RuleCatalog
import ScanEngine
import SwiftUI

/// The Space Map's state: one disk index, where the map is zoomed to, what is hovered, and the
/// layouts the chart draws. Layouts are computed off the main actor; this only swaps them in.
/// Nothing here changes a file: removal goes through the shared action sheet and its checks.
@MainActor @Observable
final class DiskMapStore {
    enum Phase: Equatable { case idle, indexing, done }
    enum Mode: String, CaseIterable { case sunburst, treemap }
    enum Scope: Equatable, Hashable {
        case home, disk, folder(URL)

        var url: URL {
            switch self {
            case .home: FileManager.default.homeDirectoryForCurrentUser
            case .disk: URL(fileURLWithPath: "/System/Volumes/Data")
            case .folder(let url): url
            }
        }

        var title: String {
            switch self {
            case .home: "Home"
            case .disk: VolumeInfo.read(for: URL(fileURLWithPath: "/"))?.name ?? "Macintosh HD"
            case .folder(let url): url.lastPathComponent
            }
        }
    }

    // Geometry the layouts are computed for (the chart reads the same values).
    nonisolated static let rings = 6
    nonisolated static let minArcPixels = 1.25

    private(set) var phase: Phase = .idle
    private(set) var scope: Scope = .home
    private(set) var tree: DiskTree?
    private(set) var progress = IndexProgress()
    private(set) var report: IndexReport?
    private(set) var volume: VolumeInfo?
    private(set) var snapshots: [LocalSnapshot] = []

    var mode: Mode = .sunburst
    enum Coloring: String, CaseIterable { case safety, kind }
    /// The map is coloured by safety mark unless the person asks for kinds.
    var coloring: Coloring = .safety
    /// Marks of what the layouts draw, filled in with each layout.
    private(set) var marks: [Int32: SpaceMark] = [:]
    private var verdicts: [Int32: SpaceVerdict] = [:]

    nonisolated static let safety: SpaceSafety? = (try? RuleCatalog.bundled()).map {
        SpaceSafety(home: FileManager.default.homeDirectoryForCurrentUser, catalog: $0,
                    appFolders: [URL(fileURLWithPath: "/Applications"),
                                 FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")])
    }

    /// The firmlink alias of the data volume, so whole-disk paths read like everyday ones.
    nonisolated static func everydayPath(_ path: String) -> String {
        let data = "/System/Volumes/Data"
        return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
    }

    nonisolated static func verdict(path: String) -> SpaceVerdict {
        safety?.verdict(for: URL(fileURLWithPath: everydayPath(path)))
            ?? SpaceVerdict(mark: .protected, reason: "The safety rules could not be loaded, so nothing here may go.")
    }

    /// Why the selected or hovered item may go or not. Cached per node.
    func verdict(_ id: Int32?) -> SpaceVerdict? {
        guard let id, let n = node(id), n.kind != .smallFiles, let path = path(of: id) else { return nil }
        if let v = verdicts[id] { return v }
        var v = Self.verdict(path: path)
        if n.flags.contains(.mountPoint) { v = SpaceVerdict(mark: .protected, reason: "Another disk. Open it on its own to look inside.") }
        verdicts[id] = v
        return v
    }
    private(set) var focus: Int32 = 0
    private(set) var lineage: [DiskNode] = []
    private(set) var children: [DiskNode] = []
    private(set) var sunburst: SunburstLayout = .empty
    /// The layout zoomed from, kept while the zoom animates so leaving arcs can fly out.
    private(set) var previous: SunburstLayout?
    private(set) var treemap: TreemapLayout = .empty
    /// Colour categories (top-level folders) drawn in calm colours.
    private(set) var calm: Set<Int> = []
    /// Bumped whenever a new streaming layout lands, so new arcs bloom in.
    private(set) var generation = 0

    var hovered: Int32?
    var selected: Int32?
    var quickLookURL: URL?

    var centerRadius: Double = 92
    var ringWidth: Double = 44
    var treemapSize: CGSize = .zero

    private var run: DiskIndexRun?
    private var layoutTask: Task<Void, Never>?
    private var lastLayout = ContinuousClock.now - .seconds(5)
    private var layoutPending = false

    // MARK: Indexing

    func start(_ scope: Scope? = nil) {
        if let scope { self.scope = scope }
        run?.cancel()
        let run = DiskIndexer.start(root: self.scope.url, options: Self.indexOptions())
        self.run = run
        tree = run.tree
        verdicts = [:]
        report = nil
        focus = 0
        previous = nil
        selected = nil
        hovered = nil
        sunburst = .empty
        treemap = .empty
        progress = IndexProgress()
        phase = .indexing
        refreshVolume()
        relayout(force: true)
        Task { [weak self] in
            for await event in run.events {
                guard let self, self.run === run else { return }
                switch event {
                case .progress(let p):
                    self.progress = p
                    self.relayout()
                case .finished(let r):
                    self.report = r
                    self.phase = .done
                    if !r.wasCancelled, self.scope == .home || self.scope == .disk, let tree = self.tree {
                        DiskHistory.shared.record(tree: tree, volume: self.volume)
                    }
                    self.run = nil
                    self.relayout(force: true)
                    self.applyLaunchArguments()
                }
            }
        }
    }

    func cancel() { run?.cancel() }

    /// Without Full Disk Access, folders that would make macOS ask for consent are shown but
    /// not entered, so the map never waits behind a dialog.
    static func indexOptions() -> IndexOptions {
        var options = IndexOptions()
        if FullDiskAccess.check() != .granted {
            options.doNotEnter = IndexOptions.consentFolders(home: FileManager.default.homeDirectoryForCurrentUser)
        }
        return options
    }

    /// Lets the user pick any folder to map. Opening it is read-only.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Map"
        panel.message = "Choose a folder to map. \(AppBrand.displayName) only reads names and sizes."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        start(.folder(url))
    }

    private func refreshVolume() {
        let url = scope.url
        volume = VolumeInfo.read(for: url)
        Task { [weak self] in
            let snaps = await VolumeInfo.localSnapshots()
            self?.snapshots = snaps
        }
    }

    /// Screenshot helpers: --map-focus=<path inside the root> and --map-mode=treemap.
    private func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--map-mode=treemap") { mode = .treemap }
        if let arg = args.first(where: { $0.hasPrefix("--map-focus=") }), let tree {
            let rel = String(arg.dropFirst("--map-focus=".count))
            if let node = tree.find(path: scope.url.standardizedFileURL.path + "/" + rel) { zoom(to: node) }
        }
    }

    // MARK: Navigation

    func zoom(to node: Int32) {
        guard let tree, let n = tree.node(node), n.canOpen, n.hasChildren, node != focus else { return }
        previous = sunburst
        focus = node
        selected = nil
        hovered = nil
        relayout(force: true, animated: true)
    }

    func up() {
        guard let tree, focus != 0, let n = tree.node(focus) else { return }
        let from = focus
        previous = sunburst
        focus = n.parent
        selected = from
        relayout(force: true, animated: true)
    }

    func jump(to node: Int32) {
        guard node != focus else { return }
        previous = sunburst
        focus = node
        selected = nil
        relayout(force: true, animated: true)
    }

    /// Opens a folder or selects a file, as a click on the chart or the list does.
    func activate(_ node: Int32) {
        guard let tree, let n = tree.node(node) else { return }
        if n.canOpen && n.hasChildren { zoom(to: node) } else { selected = node }
    }

    // MARK: Layout

    /// Recomputes the layouts off the main actor. While indexing, at most every 0.4 s.
    func relayout(force: Bool = false, animated: Bool = false) {
        guard let tree else { return }
        let now = ContinuousClock.now
        if !force, now - lastLayout < .milliseconds(400) || layoutTask != nil {
            layoutPending = true
            return
        }
        lastLayout = now
        layoutPending = false
        layoutTask?.cancel()
        let focus = self.focus
        let center = centerRadius, ring = ringWidth
        let size = treemapSize
        let mode = self.mode
        layoutTask = Task.detached(priority: .userInitiated) { [weak self] in
            let sun = SunburstLayout.compute(tree: tree, focus: focus, rings: Self.rings, centerRadius: center,
                                             ringWidth: ring, minArcPixels: Self.minArcPixels)
            let map = mode == .treemap || size.width > 0
                ? TreemapLayout.compute(tree: tree, focus: focus, width: max(1, size.width), height: max(1, size.height))
                : .empty
            var marks: [Int32: SpaceMark] = [:]
            for id in Set(sun.arcs.filter { !$0.isRest }.map(\.node)).union(map.tiles.filter { !$0.isRest }.map(\.node)) {
                marks[id] = Self.verdict(path: tree.path(of: id)).mark
            }
            let kids = tree.children(of: focus)
            let chain = tree.lineage(of: focus)
            let top = tree.children(of: 0)
            await MainActor.run {
                guard let self, !Task.isCancelled, self.focus == focus else { return }
                let apply = {
                    self.sunburst = sun
                    self.treemap = map
                    self.marks = marks
                    self.children = kids
                    self.lineage = chain
                    self.calm = Set(top.enumerated().filter { self.isCalm(category: $0.element.name) }.map(\.offset))
                    self.generation &+= 1
                }
                if animated {
                    animate(Motion.morph) { apply() }
                } else {
                    apply()
                }
                self.layoutTask = nil
                if animated { self.dropPreviousSoon() }
                if self.layoutPending { self.relayout() }
            }
        }
    }

    /// Leaving arcs are only needed while the zoom animates.
    private func dropPreviousSoon() {
        let focus = self.focus
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, self.focus == focus else { return }
            self.previous = nil
        }
    }

    func treemapResized(_ size: CGSize) {
        guard abs(size.width - treemapSize.width) > 1 || abs(size.height - treemapSize.height) > 1 else { return }
        treemapSize = size
        relayout(force: true)
    }

    // MARK: Actions (all read-only)

    func path(of node: Int32) -> String? { tree?.path(of: node) }

    func node(_ id: Int32?) -> DiskNode? { id.flatMap { tree?.node($0) } }

    func reveal(_ node: Int32) {
        guard let path = path(of: node) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyPath(_ node: Int32) {
        guard let path = path(of: node) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    func quickLook(_ node: Int32?) {
        guard let node, let n = self.node(node), n.kind != .smallFiles, let path = path(of: node) else { return }
        quickLookURL = URL(fileURLWithPath: path)
    }

    var focusNode: DiskNode? { node(focus) }

    /// The shared sheet's plan for one item. Nil when it is protected.
    func trashPlan(_ id: Int32, next: @escaping @MainActor () -> Void) -> ActionPlan? {
        guard let n = node(id), let path = path(of: id), let v = verdict(id), v.mark != .protected else { return nil }
        let everyday = Self.everydayPath(path)
        let line = ActionLine(id: everyday, title: n.name, detail: Formats.path(everyday), bytes: n.size, path: everyday)
        return ActionPlan(module: .spaceMap, kind: .removal, verb: "Move to Trash", symbol: "trash",
                          title: "Move \(n.name) to the Trash",
                          subtitle: v.mark == .safe ? "Marked safe: \(v.reason)" : "Your call: \(v.reason)",
                          lines: [line], doneVerb: "Moved to the Trash",
                          note: "Goes to the Trash, where you can put it back. Folders are checked inside first.",
                          next: ActionNext(label: "Old & Large Files", symbol: "doc.badge.clock", run: next))
            .pickedByHand { [weak self] in
                self?.selected = nil
                self?.start(self?.scope)
            }
    }

    /// Areas drawn in calmer colours: macOS, app data and hidden folders.
    func isCalm(category name: String) -> Bool {
        let calm: Set<String> = ["Library", "System", "private", "usr", "bin", "sbin", "opt", "cores"]
        return name.hasPrefix(".") || calm.contains(name)
    }
}
