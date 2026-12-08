import AppKit
import CleanerCore
import Foundation
import Observation
import ScanEngine

/// Duplicates: identical files for the user to review. Its own list, its own ticks and its own
/// total; nothing here is ever ticked on its own or added to a Smart Scan figure.
@MainActor @Observable
final class DuplicatesStore {
    enum Phase: Equatable { case idle, indexing, hashing, done }

    enum Scope: Equatable, Hashable {
        case home, folder(URL)
        var url: URL {
            switch self {
            case .home: FileManager.default.homeDirectoryForCurrentUser
            case .folder(let url): url
            }
        }
        var title: String {
            switch self {
            case .home: "Home folder"
            case .folder(let url): url.lastPathComponent
            }
        }
    }

    static let thresholds: [Int64] = [100_000, 1 << 20, 10_000_000, 100_000_000]

    private(set) var phase: Phase = .idle
    /// Debug screenshots can point at a fixture folder: --duplicates-folder=<path>.
    private(set) var scope: Scope = {
        #if DEBUG
        if let arg = AppSettings.args.first(where: { $0.hasPrefix("--duplicates-folder=") }) {
            return .folder(URL(fileURLWithPath: String(arg.dropFirst("--duplicates-folder=".count))))
        }
        #endif
        return .home
    }()
    private(set) var minimumSize: Int64 = Prefs.duplicateMinimumSize
    private(set) var report: DuplicateReport = .empty
    private(set) var indexFiles = 0
    private(set) var waitingOn: String?
    private(set) var hashing = DuplicateProgress()
    private(set) var indexDuration: Duration?
    private(set) var candidateCount = 0
    private(set) var cloudOnlySkipped = 0
    private(set) var protectedSkipped = 0
    /// Folders macOS had not allowed yet (a permission prompt is waiting); not searched.
    private(set) var notSearched: [String] = []
    var selection = DuplicateSelection()

    // MARK: Similar Photos (review only)

    enum Kind: String, CaseIterable, Identifiable {
        case identical, similar
        var id: String { rawValue }
        var title: String { self == .identical ? "Identical Files" : "Similar Photos" }
    }
    var kind: Kind = AppSettings.args.contains("--similar") ? .similar : .identical
    private(set) var similarPhase: Phase = .idle
    private(set) var similar: SimilarReport = .empty
    private(set) var similarProgress = SimilarProgress()
    private(set) var similarCloudOnly = 0
    private(set) var photoLibraries: [LibraryRow] = []
    var similarSelection = SimilarSelection()
    var compare: SimilarGroup?
    private var lastTree: DiskTree?
    /// Files below this size were folded into "small files" in `lastTree`.
    private var lastTreeLimit: Int64 = .max
    private var similarFlag = CancelFlag()
    private var similarWhenIndexed = false

    var similarTickedBytes: Int64 { similarSelection.freedBytes(similar.groups) }

    func loadSimilar(map: DiskMapStore) {
        guard similarPhase == .idle else { return }
        startSimilar(map: map)
    }

    func startSimilar(map: DiskMapStore) {
        similarFlag.set()
        // Photos start at 100 KB, so only an index that lists files that small will do. The
        // Space Map's index stops at 1 MB.
        let tree = lastTreeLimit <= SimilarPhotos.minimumSize ? lastTree : nil
        guard let tree else {
            // No fine enough index yet: build one (Identical Files reuses it), then look.
            similarWhenIndexed = true
            animate(.smooth) { similarPhase = .indexing }
            start(reusing: map)
            return
        }
        runSimilar(on: tree)
    }

    private func runSimilar(on tree: DiskTree) {
        let flag = CancelFlag()
        similarFlag = flag
        similarProgress = SimilarProgress()
        animate(.smooth) { similarPhase = .hashing }
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task.detached(priority: .userInitiated) { [weak self] in
            let c = tree.similarPhotoCandidates(home: home)
            let libraries = tree.photoLibraries()
            let throttle = Throttle()
            let report = SimilarPhotos.find(c.files, isCancelled: { flag.isSet }) { p in
                guard throttle.ready() || p.done == p.total else { return }
                Task { @MainActor in self?.similarProgress = p }
            }
            await MainActor.run {
                guard let self, self.similarFlag === flag else { return }
                self.similar = report
                #if DEBUG
                // Counts only (no paths) for measuring on a real Mac.
                print("similar-photos: candidates \(c.files.count) examined \(report.examined) groups \(report.groups.count) "
                      + "photos-in-groups \(report.groups.reduce(0) { $0 + $1.members.count }) reclaimable \(report.reclaimable) "
                      + "cloud-only \(c.cloudOnly + report.cloudOnlySkipped) unreadable \(report.unreadable) libraries \(libraries.count)")
                #endif
                self.similarCloudOnly = c.cloudOnly + report.cloudOnlySkipped
                self.photoLibraries = libraries
                self.similarSelection.keepOnly(report.groups)
                if AppSettings.args.contains("--compare-first") { self.compare = report.groups.first }
                animate(.smooth) { self.similarPhase = report.wasCancelled ? .idle : .done }
            }
        }
    }

    func cancelSimilar() {
        similarFlag.set()
        similarWhenIndexed = false
        if similarPhase != .done { similarPhase = .idle }
    }

    func toggleSimilar(_ path: String, in group: SimilarGroup) {
        if !similarSelection.canTick(path, in: group) {
            refusal = "One photo of every group always stays. Untick another first."
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                self.refusal = nil
            }
            return
        }
        similarSelection.toggle(path, in: group)
    }
    var expanded: Set<String> = []
    var quickLookURL: URL?
    /// Shown briefly when the user tries to tick the last copy of a group.
    var refusal: String?

    private var run: DiskIndexRun?
    private var cancelFlag = CancelFlag()

    var ticked: Int { selection.ticked.count }
    var tickedBytes: Int64 { selection.freedBytes(report.groups) }

    func load(reusing map: DiskMapStore) {
        guard phase == .idle else { return }
        start(reusing: map)
    }

    func start(reusing map: DiskMapStore? = nil) {
        cancel()
        let flag = CancelFlag()
        cancelFlag = flag
        report = .empty
        hashing = DuplicateProgress()
        indexFiles = 0
        waitingOn = nil
        notSearched = []
        // The Space Map's home index already holds every file of 1 MB or more.
        let limit = min(DiskMapStore.indexOptions().smallFileLimit, max(4096, minimumSize),
                        similarWhenIndexed ? SimilarPhotos.minimumSize : .max)
        if let map, scope == .home, !similarWhenIndexed, minimumSize >= DiskMapStore.indexOptions().smallFileLimit, map.phase == .done, map.scope == .home, let tree = map.tree {
            indexDuration = map.report?.duration
            notSearched = map.report?.waitingForPermission ?? []
            find(in: tree, limit: DiskMapStore.indexOptions().smallFileLimit, flag: flag)
            return
        }
        var options = DiskMapStore.indexOptions()
        options.smallFileLimit = limit
        let run = DiskIndexer.start(root: scope.url, options: options)
        self.run = run
        animate(.smooth) { phase = .indexing }
        Task { [weak self] in
            for await event in run.events {
                guard let self, self.run === run else { return }
                switch event {
                case .progress(let p):
                    self.indexFiles = p.files
                    self.waitingOn = p.waitingOn.first
                case .finished(let r):
                    self.run = nil
                    self.indexDuration = r.duration
                    self.notSearched = r.waitingForPermission
                    if r.wasCancelled { self.phase = .idle; return }
                    self.find(in: run.tree, limit: limit, flag: flag)
                }
            }
        }
    }

    private func find(in tree: DiskTree, limit: Int64, flag: CancelFlag) {
        animate(.smooth) { phase = .hashing }
        lastTree = tree
        lastTreeLimit = limit
        if similarWhenIndexed {
            similarWhenIndexed = false
            runSimilar(on: tree)
        }
        let minimum = minimumSize
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task.detached(priority: .userInitiated) { [weak self] in
            let c = tree.duplicateCandidates(minimumSize: minimum, home: home)
            await MainActor.run {
                self?.candidateCount = c.paths.count
                self?.cloudOnlySkipped = c.cloudOnly
                self?.protectedSkipped = c.protected
            }
            let throttle = Throttle()
            let report = DuplicateFinder.find(paths: c.paths, options: DuplicateOptions(minimumSize: minimum),
                                              isCancelled: { flag.isSet }) { p in
                guard throttle.ready() || p.stage == .done else { return }
                Task { @MainActor in self?.hashing = p }
            }
            await MainActor.run {
                guard let self, self.cancelFlag === flag else { return }
                self.report = report
                self.selection.keepOnly(report.groups)
                // Screenshot helper: --expand-first opens the first group.
                if ProcessInfo.processInfo.arguments.contains("--expand-first"), let first = report.groups.first {
                    self.expanded.insert(first.id)
                }
                animate(.smooth) { self.phase = report.wasCancelled ? .idle : .done }
            }
        }
    }

    func cancel() {
        cancelFlag.set()
        run?.cancel()
        run = nil
        if phase != .done { phase = .idle }
    }

    func setMinimum(_ size: Int64, map: DiskMapStore) {
        minimumSize = size
        start(reusing: map)
    }

    func chooseFolder(map: DiskMapStore) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Look Here"
        panel.message = "Choose a folder to look for duplicates in. \(AppBrand.displayName) only reads files to compare them."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scope = .folder(url)
        start(reusing: map)
    }

    func useHome(map: DiskMapStore) {
        scope = .home
        start(reusing: map)
    }

    // MARK: Ticks (the user's only; at least one copy per group always stays)

    func toggle(_ copy: DuplicateCopy, in group: DuplicateGroup) {
        if !selection.toggle(copy.path, in: group) {
            refusal = "At least one copy of every file always stays. Untick another copy first."
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                self.refusal = nil
            }
        }
    }

    func clearTicks() { selection.clear() }

    func toggleExpanded(_ group: DuplicateGroup) {
        animate(.smooth) {
            if expanded.contains(group.id) { expanded.subtract([group.id]) } else { expanded.insert(group.id) }
        }
    }

    // MARK: Looking (read-only)

    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    func quickLook(_ path: String) { quickLookURL = URL(fileURLWithPath: path) }

    /// Drops copies and photos that are no longer there, after a move to the Trash.
    func forgetGone() {
        report.groups = report.groups.compactMap { g in
            let left = g.copies.filter { Self.exists($0.path) }
            guard left.count > 1 else { return nil }
            // Rebuilt the same way as after a scan: keeper, clone families and freed space.
            return left.count == g.copies.count ? g : DuplicateFinder.makeGroup(digest: g.digest, copies: left)
        }
        selection.keepOnly(report.groups)
        similar.groups = similar.groups.compactMap { g in
            let kept = g.bestShot
            var g = g
            g.members.removeAll { !Self.exists($0.path) }
            guard g.members.count > 1, let best = g.members.firstIndex(of: kept) else { return nil }
            g.best = best
            return g
        }
        similarSelection.keepOnly(similar.groups)
    }

    private static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

}

final class CancelFlag: Sendable {
    private let flag = SendableBool()
    func set() { flag.value = true }
    var isSet: Bool { flag.value }
}

private final class SendableBool: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}

/// Lets progress through at most ten times a second.
final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    func ready() -> Bool {
        lock.withLock {
            let now = Date()
            guard now.timeIntervalSince(last) > 0.1 else { return false }
            last = now
            return true
        }
    }
}
