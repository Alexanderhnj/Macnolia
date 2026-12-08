import CleanerCore
import Foundation
import os
import RuleCatalog
import SafetyGuard

/// A running scan. Read `events`; call `cancel()` to stop early and keep what was found.
public final class ScanRun: Sendable {
    public let events: AsyncStream<ScanEvent>
    private let task: Task<Void, Never>

    init(events: AsyncStream<ScanEvent>, task: Task<Void, Never>) {
        self.events = events
        self.task = task
    }

    public func cancel() { task.cancel() }
}

/// Runs the rule catalog against the Mac. Strictly read-only: it lists names, reads sizes and
/// dates, and asks tools (simctl, git, docker) read-only questions. It never changes a file.
public final class ScanCoordinator: Sendable {
    public let catalog: RuleCatalog
    public let context: ScanContext
    public let cache: SizeCache
    public let maxConcurrentGroups: Int
    /// How many folders are measured at once across the whole scan, and on how many threads each.
    public let measureLimit: Int
    public let sizerThreads: Int

    public init(catalog: RuleCatalog, context: ScanContext, cache: SizeCache = SizeCache(), maxConcurrentGroups: Int = 4,
                measureLimit: Int = 6, sizerThreads: Int = 4) {
        self.catalog = catalog
        self.context = context
        self.cache = cache
        self.maxConcurrentGroups = max(1, maxConcurrentGroups)
        self.measureLimit = max(1, measureLimit)
        self.sizerThreads = max(1, sizerThreads)
    }

    static let signposter = OSSignposter(subsystem: "Macnolia", category: "Scan")

    /// Groups that will run, in display order.
    public func groups(for modules: Set<ScanModule>) -> [RuleGroup] {
        Array(Set(catalog.rules.filter { modules.contains($0.module) }.map(\.group))).sorted()
    }

    public func start(modules: Set<ScanModule> = Set(ScanModule.allCases)) -> ScanRun {
        let (stream, continuation) = AsyncStream.makeStream(of: ScanEvent.self, bufferingPolicy: .unbounded)
        let task = Task.detached(priority: .userInitiated) { [self] in
            let summary = await self.run(modules: modules, emit: { continuation.yield($0) })
            continuation.yield(.finished(summary))
            continuation.finish()
        }
        continuation.onTermination = { reason in
            if case .cancelled = reason { task.cancel() }
        }
        return ScanRun(events: stream, task: task)
    }

    /// Runs to completion (or cancellation) and returns the summary.
    public func scan(modules: Set<ScanModule> = Set(ScanModule.allCases)) async -> ScanSummary {
        await run(modules: modules, emit: { _ in })
    }

    // MARK: - Internals

    func run(modules: Set<ScanModule>, emit: @escaping @Sendable (ScanEvent) -> Void) async -> ScanSummary {
        let clock = ContinuousClock()
        let started = clock.now
        let rules = catalog.rules.filter { modules.contains($0.module) }
        let byGroup = Dictionary(grouping: rules, by: \.group)
        let order = byGroup.keys.sorted()
        let collector = Collector(emit: emit)
        let git = context.gitPath.map { GitInspector(gitPath: $0, runner: context.commands) }
        await cache.prepare()
        let claimed = claimedCachePaths()
        let shared = ScanShared(measureLimit: measureLimit)

        await withTaskGroup(of: Void.self) { group in
            var pending = order[...]
            func addNext() {
                guard let g = pending.popFirst() else { return }
                let groupRules = byGroup[g] ?? []
                group.addTask { [self] in
                    if Task.isCancelled { return }
                    emit(.groupStarted(g, title: g.stepTitle))
                    // Shows each group as an interval in Instruments (os_signpost, "Scan").
                    let signpost = Self.signposter.beginInterval("Group", id: Self.signposter.makeSignpostID(), "\(g.rawValue)")
                    defer { Self.signposter.endInterval("Group", signpost) }
                    let t0 = clock.now
                    var found = 0
                    var bytes = ByteCount.zero
                    for rule in groupRules {
                        if Task.isCancelled { break }
                        let items = await self.evaluate(rule, git: git, claimed: claimed, collector: collector, shared: shared)
                        for item in items where await collector.add(item) {
                            found += 1
                            bytes = bytes + item.size
                        }
                    }
                    let seconds = (clock.now - t0).seconds
                    await collector.finishGroup(g, seconds: seconds, rules: groupRules.count)
                    emit(.groupFinished(g, found: found, bytes: bytes))
                }
            }
            for _ in 0..<maxConcurrentGroups { addNext() }
            while await group.next() != nil { addNext() }
        }

        let duration = (clock.now - started).seconds
        if !Task.isCancelled { await cache.save() }
        return await collector.summary(duration: duration, cancelled: Task.isCancelled)
    }

    /// Exact children of ~/Library/Caches and ~/Library/Application Support that a specific
    /// rule names, so the generic cache finders leave them to that rule.
    func claimedCachePaths() -> Set<String> {
        let caches = PathExpander.canonicalSystemAliases(context.home.appendingPathComponent("Library/Caches").path)
        let support = PathExpander.canonicalSystemAliases(context.home.appendingPathComponent("Library/Application Support").path)
        var claimed = Set<String>()
        for rule in catalog.rules where rule.provider == nil {
            for pattern in rule.paths {
                for url in context.expander.expand(pattern, exclude: rule.exclude, nameRegex: rule.nameRegex).matches {
                    let path = PathExpander.canonicalSystemAliases(url.path)
                    for root in [caches, support] where path.hasPrefix(root + "/") {
                        let rest = path.dropFirst(root.count + 1)
                        if let first = rest.split(separator: "/").first { claimed.insert(root + "/" + first) }
                    }
                }
            }
        }
        // A cache that holds a custom DerivedData folder belongs to the Xcode rule.
        for root in Providers.findDerivedDataRoots(under: URL(fileURLWithPath: caches), depth: 3) {
            let rest = root.path.dropFirst(caches.count + 1)
            if let first = rest.split(separator: "/").first { claimed.insert(caches + "/" + first) }
        }
        return claimed
    }

    func provide(_ rule: Rule, git: GitInspector?, claimed: Set<String>, shared: ScanShared? = nil) async -> ProviderResult {
        switch rule.provider {
        case nil: Providers.paths(rule, context)
        case "appCaches": Providers.appCaches(rule, context, claimed: claimed)
        case "removedAppCaches": Providers.removedAppCaches(rule, context, claimed: claimed)
        case "chromiumCaches": Providers.chromiumCaches(rule, context, claimed: claimed, yourCall: false)
        case "containerCaches": Providers.containerCaches(rule, context, yourCall: false)
        case "cachesYourCall": Providers.cachesYourCall(rule, context, claimed: claimed)
        case "xcodeDerivedData": Providers.derivedData(rule, context)
        case "simctlUnavailable": await Providers.simctlDevices(rule, context, unavailableOnly: true, shared: shared)
        case "simctlDevices": await Providers.simctlDevices(rule, context, unavailableOnly: false, shared: shared)
        case "simctlRuntimes": await Providers.simctlRuntimes(rule, context, shared: shared)
        case "dockerBuildCache": await Providers.docker(rule, context, type: "Build Cache")
        case "dockerImages": await Providers.docker(rule, context, type: "Images")
        case "projectBuilds": await Providers.projectBuilds(rule, context, git: git)
        case "worktrees": await Providers.worktrees(rule, context, git: git)
        default: ProviderResult(warnings: ["Rule \(rule.id) names an unknown finder."])
        }
    }

    /// Finds and checks one item again, for example after its app quit. nil when it is gone or
    /// no longer offered. Only that item is measured.
    public func evaluate(itemID: String, ruleID: String) async -> ScanItem? {
        guard let rule = catalog.rule(id: ruleID) else { return nil }
        await cache.prepare()
        let git = context.gitPath.map { GitInspector(gitPath: $0, runner: context.commands) }
        let collector = Collector(emit: { _ in })
        let items = await evaluate(rule, git: git, claimed: claimedCachePaths(), collector: collector, only: itemID)
        return items.first { $0.id == itemID }
    }

    /// Turns one rule into checked, measured items (or only the one with id `only`).
    func evaluate(_ rule: Rule, git: GitInspector?, claimed: Set<String>, collector: Collector,
                  only: String? = nil, shared: ScanShared? = nil) async -> [ScanItem] {
        var found = await provide(rule, git: git, claimed: claimed, shared: shared)
        if let only { found.candidates = found.candidates.filter { rule.id + "|" + ($0.idKey ?? $0.url.path) == only } }
        for path in found.unreadable {
            await collector.accessIssue(AccessIssue(area: rule.title, path: path))
        }
        for w in found.warnings { await collector.warning(w) }

        let home = context.home
        let homeDevice = FS.device(home)
        var items: [ScanItem] = []
        var prepared: [Candidate] = []
        for var c in found.candidates {
            if Task.isCancelled { break }
            let toolManaged = c.skipVolumeCheck && (c.method ?? rule.method).kind == .command

            // 1. The never-touch list. Tool-managed items are removed by the tool's own
            //    command, never by path, so their path is only shown, not acted on.
            if !toolManaged {
                if c.aggregate {
                    var kept: [URL] = []
                    for m in c.members {
                        if let reason = SafetyGuard.protection(for: m, home: home) {
                            await collector.protected(ProtectedHit(ruleID: rule.id, path: m.path, reason: reason.description))
                        } else {
                            kept.append(m)
                        }
                    }
                    if kept.isEmpty && c.blocked == nil { continue }
                    c.members = kept
                } else if let reason = SafetyGuard.protection(for: c.url, home: home) {
                    await collector.protected(ProtectedHit(ruleID: rule.id, path: c.url.path, reason: reason.description))
                    continue
                }
            }

            // 2. Stay on the home volume.
            if !c.skipVolumeCheck, let homeDevice {
                let other = c.members.filter { FS.device($0) != homeDevice }
                if !other.isEmpty {
                    for m in other { await collector.warning("Skipped \(m.path): it is on another disk.") }
                    c.members.removeAll { FS.device($0) != homeDevice }
                    if c.members.isEmpty && c.blocked == nil { continue }
                }
            }

            // 3. Minimum age.
            if let days = rule.conditions.minimumAgeDays {
                if c.aggregate {
                    c.members = c.members.filter { FS.days(from: newest($0), to: context.now) >= days }
                    if c.members.isEmpty && c.blocked == nil { continue }
                } else {
                    let age = FS.days(from: newest(c.url), to: context.now)
                    if age < days, c.blocked == nil { c.blocked = .tooRecent(daysOld: age, needed: days) }
                }
            }

            // 4. Owner app running.
            if c.blocked == nil, let running = context.runningName(for: rule.conditions.ownerNotRunning) {
                c.blocked = .appRunning(running)
            }

            prepared.append(c)
        }
        if Task.isCancelled { return [] }

        // 5. Size: every member of every candidate at once, under the scan's cap.
        let sizes = await measure(prepared, shared: shared)
        for (c, (size, partial)) in zip(prepared, sizes) {
            if Task.isCancelled { break }
            if partial {
                await collector.accessIssue(AccessIssue(area: rule.title, path: c.url.path))
            }
            if let min = rule.conditions.minimumBytes, size.bytes < min, c.blocked != .noAccess { continue }
            if size == .zero && c.blocked != .noAccess && c.knownSize == nil { continue }
            items.append(makeItem(rule, c, size: size, partial: partial))
        }
        return items
    }

    /// Sizes of the candidates, in order, measuring their members concurrently. Each folder is
    /// itself walked on several threads; the gate keeps the total in check.
    func measure(_ candidates: [Candidate], shared: ScanShared?) async -> [(ByteCount, Bool)] {
        let jobs = candidates.enumerated().flatMap { i, c in c.knownSize == nil ? c.members.map { (i, $0) } : [] }
        var totals = candidates.map { ($0.knownSize ?? .zero, false) }
        guard !jobs.isEmpty else { return totals }
        let cache = cache
        let gate = shared?.gate ?? AsyncGate(limit: measureLimit)
        let sizer = DirectorySizer(threads: sizerThreads)
        await withTaskGroup(of: (Int, SizeResult).self) { group in
            for (i, url) in jobs {
                group.addTask {
                    if Task.isCancelled { return (i, .empty) }
                    return (i, await gate.run { await cache.size(of: url, sizer: sizer) })
                }
            }
            for await (i, r) in group {
                totals[i].0 = totals[i].0 + r.allocated
                if r.unreadable > 0 { totals[i].1 = true }
            }
        }
        return totals
    }

    func newest(_ url: URL) -> Date? {
        FS.isDirectory(url) ? (FS.newestActivity(in: url, skipping: [], maxDepth: 2) ?? FS.modified(url)) : FS.modified(url)
    }

    func makeItem(_ rule: Rule, _ c: Candidate, size: ByteCount, partial: Bool) -> ScanItem {
        let home = PathExpander.canonicalSystemAliases(context.home.path)
        let tilde = PathExpander.canonicalSystemAliases(c.url.path).replacingOccurrences(of: home, with: "~", options: .anchored)
        let globbed = rule.paths.contains { PathExpander.hasGlob($0) }
        let title = c.title ?? (c.aggregate || !globbed ? rule.title : "\(rule.title) · \(c.url.lastPathComponent)")
        let detail: String
        if let d = c.detail {
            detail = d
        } else if c.aggregate {
            // "97 temp files in your home folder" rather than "97 items in ~", which reads as
            // if the whole home folder were meant.
            let noun = rule.group == .leftovers ? "temp file" : "item"
            let place = tilde == "~" ? "your home folder" : tilde
            detail = "\(c.members.count) \(noun)\(c.members.count == 1 ? "" : "s") in \(place)"
        } else {
            detail = tilde
        }
        let lastUsed = c.lastUsed ?? (c.aggregate ? c.members.compactMap(FS.modified).max() : FS.modified(c.url))
        return ScanItem(
            id: rule.id + "|" + (c.idKey ?? c.url.path), url: c.url, memberCount: max(1, c.members.count), members: c.members.isEmpty ? [c.url] : c.members, title: title,
            detail: detail, size: size, tier: rule.tier, ruleID: rule.id, group: rule.group,
            owner: c.ownerName ?? rule.owner, ownerBundleID: c.ownerBundleID ?? rule.ownerBundleID,
            why: rule.why, recreates: rule.recreates, method: c.method ?? rule.method, lastUsed: lastUsed,
            blocked: c.blocked, gitState: c.gitState, partiallyUnreadable: partial,
            memberIdentities: (c.members.isEmpty ? [c.url] : c.members).map(FileIdentity.of))
    }
}

/// Collects results from groups running at the same time and removes overlaps:
/// an item inside another item's folder is dropped (the outer one already counts it).
actor Collector {
    private var items: [String: ScanItem] = [:]
    private var diagnostics = ScanDiagnostics()
    private let emit: @Sendable (ScanEvent) -> Void

    init(emit: @escaping @Sendable (ScanEvent) -> Void) { self.emit = emit }

    /// Returns false when the item overlaps one already found.
    func add(_ item: ScanItem) -> Bool {
        guard items[item.id] == nil else { return false }
        // A one-member aggregate (e.g. one temp file found in a folder) covers only that member,
        // not the folder it was found in, so compare the real covered path.
        let path = Self.covered(item)
        let isWhole = item.memberCount <= 1
        if isWhole {
            for other in items.values where other.memberCount <= 1 {
                let o = Self.covered(other)
                if o == path {
                    // The same folder from two rules: the specific rule wins over generic app caches.
                    if item.ruleID == "system.app-caches" { return false }
                    if other.ruleID == "system.app-caches" { items[other.id] = nil; continue }
                    return false
                }
                if path.hasPrefix(o + "/") && other.blocked == nil { return false }
            }
            if item.blocked == nil {
                for other in items.values where other.memberCount <= 1 && Self.covered(other).hasPrefix(path + "/") {
                    items[other.id] = nil
                }
            }
        }
        items[item.id] = item
        emit(.itemFound(item))
        emit(.total(total))
        return true
    }

    /// The one path a single-member item stands for: its member, else its url.
    static func covered(_ item: ScanItem) -> String { (item.members.first ?? item.url).path }

    var total: ByteCount { items.values.map(\.size).sum() }

    func protected(_ hit: ProtectedHit) { diagnostics.protectedHits.append(hit) }

    func accessIssue(_ issue: AccessIssue) {
        guard !diagnostics.accessIssues.contains(issue) else { return }
        diagnostics.accessIssues.append(issue)
        emit(.accessIssue(issue))
    }

    func warning(_ text: String) {
        diagnostics.warnings.append(text)
        emit(.warning(text))
    }

    func finishGroup(_ group: RuleGroup, seconds: Double, rules: Int) {
        diagnostics.groupDurations[group.rawValue] = seconds
        diagnostics.rulesRun += rules
    }

    func summary(duration: Double, cancelled: Bool) -> ScanSummary {
        let sorted = items.values.sorted { $0.size != $1.size ? $0.size > $1.size : $0.id < $1.id }
        return ScanSummary(items: sorted, diagnostics: diagnostics, duration: duration, finishedAt: Date(), wasCancelled: cancelled)
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
