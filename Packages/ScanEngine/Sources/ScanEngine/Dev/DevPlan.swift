import CleanerCore
import Foundation

/// Smart Dev Clean's one plan: every Dev module's findings as lines, Safe or Your call, each
/// with the disk and memory it returns and the module it came from. Only the lines the user
/// ticks run: folders go to the Trash, simulators through simctl, processes are asked to quit.
public struct DevPlan: Sendable {
    public enum Tier: String, Sendable, CaseIterable, Hashable {
        case safe = "Safe", yourCall = "Your call"
    }

    public enum Origin: String, Sendable, Hashable {
        case caches = "Caches & Toolchains", projects = "Projects", worktrees = "Worktrees", simulators = "Simulators"
        case processes = "Dev Processes", models = "Models"
    }

    public struct Line: Sendable, Identifiable, Hashable {
        public var id: String
        public var tier: Tier
        public var origin: Origin
        public var title: String
        public var detail: String
        /// One line on why it is in the plan and in this tier.
        public var why: String
        public var disk: Int64
        public var memory: Int64
        /// Folders the line covers, to keep totals from counting anything twice.
        public var paths: [String]
        /// The real folders on disk the line would act on, each with what it returns.
        public var folders: [Folder] = []
    }

    public struct Folder: Sendable, Hashable {
        public var path: String
        public var bytes: Int64
    }

    public var lines: [Line]

    public func lines(_ tier: Tier) -> [Line] { lines.filter { $0.tier == tier } }
    public func disk(_ tier: Tier? = nil) -> Int64 { (tier.map(lines) ?? lines).reduce(0) { $0 + $1.disk } }
    public func memory(_ tier: Tier? = nil) -> Int64 { (tier.map(lines) ?? lines).reduce(0) { $0 + $1.memory } }

    public struct Inputs: Sendable {
        public var cacheItems: [ScanItem]
        /// Ids of the cache items the cleaner would actually take (the scan's own
        /// recommendation). nil trusts every selectable Safe item.
        public var recommendedCacheIDs: Set<String>?
        public var projects: [ProjectInfo]
        public var worktrees: [WorktreeInfo]
        public var simulators: SimulatorReport?
        public var processes: [DevProcess]
        public var duplicateModels: [ModelDuplicate]
        public var now: Date
        public var idleDays: Int

        public init(cacheItems: [ScanItem] = [], recommendedCacheIDs: Set<String>? = nil, projects: [ProjectInfo] = [],
                    worktrees: [WorktreeInfo] = [], simulators: SimulatorReport? = nil, processes: [DevProcess] = [],
                    duplicateModels: [ModelDuplicate] = [], now: Date = Date(), idleDays: Int = 30) {
            self.cacheItems = cacheItems
            self.recommendedCacheIDs = recommendedCacheIDs
            self.projects = projects
            self.worktrees = worktrees
            self.simulators = simulators
            self.processes = processes
            self.duplicateModels = duplicateModels
            self.now = now
            self.idleDays = idleDays
        }
    }

    public static let minimumProjectSaving: Int64 = 100_000_000

    /// Rule groups whose findings come into the plan through their own module, with that
    /// module's checks (runtimes still needed, idle devices, git state). Their cache-scan items
    /// would bypass those checks and count the same folders again.
    public static let groupsWithOwnModule: Set<RuleGroup> = [.simulators, .worktrees, .projectBuilds, .aiModels]

    public static func make(_ input: Inputs) -> DevPlan {
        var lines: [Line] = []
        var covered: Set<String> = []
        /// Not counted yet: not the same as, inside, or around a folder already counted.
        func isFresh(_ p: String) -> Bool {
            !covered.contains { p == $0 || p.hasPrefix($0 + "/") || $0.hasPrefix(p + "/") }
        }
        func add(_ line: Line) {
            guard line.paths.allSatisfy(isFresh) else { return }
            covered.formUnion(line.paths)
            lines.append(line)
        }
        func fresh(_ folders: [RegenerableFolder]) -> [RegenerableFolder] { folders.filter { isFresh($0.url.path) } }
        func asFolders(_ folders: [RegenerableFolder]) -> [Folder] { folders.map { Folder(path: $0.url.path, bytes: $0.size) } }
        let idleLimit = TimeInterval(input.idleDays) * 86_400
        let caches = input.cacheItems.filter { !groupsWithOwnModule.contains($0.group) && $0.isSelectable && $0.size.bytes > 0 }

        // Two lines must never read the same: a rule with several folders names the folder.
        // (Worktrees go by their branch, as in the Worktrees module.)
        let safeCaches = caches.filter { $0.tier == .safe && (input.recommendedCacheIDs?.contains($0.id) ?? true) }
        let titleCounts = Dictionary(safeCaches.map { ($0.title, 1) }, uniquingKeysWith: +)
        func cacheTitle(_ item: ScanItem) -> String {
            (titleCounts[item.title] ?? 0) > 1 ? "\(item.title): \(item.url.lastPathComponent)" : item.title
        }

        // Safe: caches that rebuild themselves and that the cleaner would take.
        for item in safeCaches {
            add(Line(id: "cache:\(item.id)", tier: .safe, origin: .caches, title: cacheTitle(item), detail: item.owner, why: item.why,
                     disk: item.size.bytes, memory: 0, paths: [item.url.path], folders: cacheFolders(item)))
        }
        // Safe: build data in worktrees whose work is merged or pushed.
        for w in input.worktrees where WorktreePolicy.clearBuildData(w).isAllowed {
            let folders = fresh(w.buildFolders)
            guard !folders.isEmpty else { continue }
            add(Line(id: "wt-build:\(w.id)", tier: .safe, origin: .worktrees, title: "Build data in \(w.displayName)",
                     detail: "\(w.repositoryName) · \(w.git?.summary ?? "")",
                     why: "Its work is merged or pushed; the build folders come back with the next build",
                     disk: folders.reduce(0) { $0 + $1.size }, memory: 0, paths: folders.map(\.url.path), folders: asFolders(folders)))
        }
        // Your call: finished worktrees, whole.
        for w in input.worktrees where WorktreePolicy.archive(w, idleDays: input.idleDays, now: input.now).isAllowed {
            let rest = max(0, w.totalSize - (WorktreePolicy.clearBuildData(w).isAllowed ? w.buildSize : 0))
            add(Line(id: "wt-archive:\(w.id)", tier: .yourCall, origin: .worktrees, title: "Remove worktree \(w.displayName)",
                     detail: "\(w.repositoryName) · \(w.git?.summary ?? "")",
                     why: "Clean, merged or pushed, and unused for \(input.idleDays)+ days",
                     disk: rest, memory: 0, paths: [], folders: [Folder(path: w.url.path, bytes: rest)]))
        }
        // Your call: hibernate idle projects.
        for p in input.projects where p.isIdle(days: input.idleDays, now: input.now) && HibernatePolicy.protection(p) == nil {
            let plan = HibernatePlan(project: p)
            let folders = fresh(plan.folders)
            let frees = folders.reduce(0) { $0 + $1.size }
            guard frees >= minimumProjectSaving else { continue }
            var wake: [String] = []
            for f in folders where !wake.contains(f.wake) { wake.append(f.wake) }
            add(Line(id: "hibernate:\(p.id)", tier: .yourCall, origin: .projects, title: "Hibernate \(p.name)",
                     detail: "Wake with " + wake.joined(separator: ", "),
                     why: "Idle \(input.idleDays)+ days; waking it runs the install or build again",
                     disk: frees, memory: 0, paths: folders.map(\.url.path), folders: asFolders(folders)))
        }
        if let sims = input.simulators {
            for d in sims.booted {
                add(Line(id: "sim-stop:\(d.udid)", tier: .yourCall, origin: .simulators, title: "Shut down \(d.name)",
                         detail: "\(d.runtime) · booted", why: "Gives back its memory; its apps and data stay",
                         disk: 0, memory: d.memory, paths: []))
            }
            for d in sims.devices where !d.isBooted && d.diskSize > 0 {
                let idle = d.lastUsed.map { input.now.timeIntervalSince($0) >= idleLimit } ?? true
                guard idle || !d.isAvailable else { continue }
                add(Line(id: "sim-remove:\(d.udid)", tier: d.isAvailable ? .yourCall : .safe, origin: .simulators,
                         title: "Remove \(d.name)", detail: d.runtime,
                         why: !d.isAvailable ? "Unavailable: its runtime is gone"
                            : d.lastUsed == nil ? "Never used" : "Unused for \(input.idleDays)+ days",
                         disk: d.diskSize, memory: 0, paths: ["sim:\(d.udid)"]))
            }
            for r in sims.runtimes where r.protectedReason == nil && r.size > 0 {
                add(Line(id: "runtime:\(r.identifier)", tier: .yourCall, origin: .simulators, title: "Remove \(r.name) runtime",
                         detail: r.build, why: "No simulator uses it; Xcode downloads it again when needed",
                         disk: r.size, memory: 0, paths: ["runtime:\(r.identifier)"]))
            }
        }
        for p in input.processes where p.kind == .orphan && p.protectedReason == nil {
            add(Line(id: "proc:\(p.row.pid)", tier: .yourCall, origin: .processes, title: "Quit \(p.tool) (\(p.row.pid))",
                     detail: p.project ?? p.command, why: "Its terminal or app has closed",
                     disk: 0, memory: p.memory, paths: []))
        }
        for dup in input.duplicateModels {
            guard let keep = dup.members.first else { continue }
            // Only copies that can go by path; the largest copy stays.
            let extra = dup.members.dropFirst().filter { $0.isRemovableByPath && isFresh($0.path.path) }
            let disk = extra.reduce(0) { $0 + $1.size }
            guard disk > 0 else { continue }
            let names = dup.members.map { "\($0.source.rawValue)" }.joined(separator: ", ")
            add(Line(id: "model:\(dup.id)", tier: .yourCall, origin: .models, title: "Keep one copy of \(keep.name)",
                     detail: "\(dup.kind.rawValue) in \(names)", why: "The same model is kept more than once; the largest copy stays",
                     disk: disk, memory: 0, paths: extra.map(\.path.path),
                     folders: extra.map { Folder(path: $0.path.path, bytes: $0.size) }))
        }
        // Your call: caches that need a look first.
        for item in caches where item.tier == .review {
            add(Line(id: "cache:\(item.id)", tier: .yourCall, origin: .caches, title: item.title, detail: item.owner, why: item.why,
                     disk: item.size.bytes, memory: 0, paths: [item.url.path], folders: cacheFolders(item)))
        }
        return DevPlan(lines: lines)
    }

    /// The folder a cache line can go to the Trash by: only an item that is exactly one path,
    /// removed by path (not by a tool's own command). Anything else has no folder, so Smart
    /// Dev Clean leaves it to Smart Scan, which checks it against its rule.
    public static func cacheFolders(_ item: ScanItem) -> [Folder] {
        guard item.members.count == 1, item.members[0].standardizedFileURL.path == item.url.standardizedFileURL.path,
              item.method.kind == .direct || item.method.kind == .trash else { return [] }
        return [Folder(path: item.url.path, bytes: item.size.bytes)]
    }
}
