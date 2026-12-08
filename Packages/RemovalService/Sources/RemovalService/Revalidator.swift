import CleanerCore
import Darwin
import Foundation
import RuleCatalog
import SafetyGuard
import Synchronization

/// The checks that run right before anything moves (docs/PHASE3-DESIGN.md, section 3).
/// Read-only: it looks at the disk and never changes it. The first failed check skips the
/// path with a reason the user sees.
public struct Revalidator: Sendable {
    public var home: URL
    public var catalog: RuleCatalog
    public var policy: StagePolicy
    /// Bundle identifiers of apps running now.
    public var runningBundleIDs: Set<String>
    public var userCacheDir: URL?
    public var now: Date
    /// A folder with more entries than this, or that takes longer than this to check, is left
    /// alone. Far above any real cache: a million entries take a few seconds.
    public var walkEntryLimit = 20_000_000
    public var walkTimeLimit: Duration = .seconds(120)

    public init(home: URL, catalog: RuleCatalog, policy: StagePolicy, runningBundleIDs: Set<String>,
                userCacheDir: URL? = PathExpander.systemUserCacheDir(), now: Date = .now) {
        self.home = home
        self.catalog = catalog
        self.policy = policy
        self.runningBundleIDs = runningBundleIDs
        self.userCacheDir = userCacheDir
        self.now = now
    }

    public enum Verdict: Sendable, Equatable {
        /// Fine to move; `bytes` is the size measured now.
        case ok(bytes: Int64)
        /// Everything goes except these protected entries (paths relative to the member), which
        /// stay where they are with the folders that lead to them. `bytes` is what goes.
        case okKeeping(bytes: Int64, keep: [String], names: [String])
        /// Not there any more: nothing to do, not an error.
        case alreadyGone
        /// Left alone. `guardRefusal` marks a never-touch hit, which should never happen.
        case skip(String, guardRefusal: Bool = false)
    }

    // MARK: Per path

    public func check(_ member: PlannedMember, of item: PlannedItem) -> Verdict {
        let path = PathExpander.canonicalSystemAliases(member.url.standardizedFileURL.path)
        let homePath = PathExpander.canonicalSystemAliases(home.standardizedFileURL.path)

        // 1. Still part of what this stage allows.
        guard let rule = catalog.rule(id: item.ruleID) else { return .skip("No rule offers this any more") }
        if rule.tier == .personal || item.tier == .personal { return .skip("Your own data is never removed", guardRefusal: true) }
        guard policy.allowedTiers.contains(rule.tier), policy.allowedRuleIDs.contains(rule.id) else {
            return .skip("Not moved by this stage")
        }

        // 2. Exists, and is the same thing the scan saw.
        guard let identity = member.identity else { return .skip("Scan again first: no record of this from the scan") }
        guard let now = FileIdentity.of(URL(fileURLWithPath: path)) else { return .alreadyGone }
        guard now.isSameFile(as: identity) else { return .skip("Changed since the scan") }

        // 3. Never a link, and still a folder if it was one.
        if now.isSymlink { return .skip("Is a link, so it is left alone") }
        if identity.isDirectory != now.isDirectory { return .skip("Changed since the scan") }

        // 4. Inside the home folder, reached without links, and not protected.
        guard path.hasPrefix(homePath + "/") else { return .skip("Needs admin rights, and Macnolia never removes with those") }
        guard let resolved = resolvedPath(path), resolved == path else {
            return .skip("Reached through a link, so it is left alone")
        }
        for candidate in [path, resolved] {
            if let reason = SafetyGuard.protection(for: URL(fileURLWithPath: candidate), home: home) {
                return .skip("Protected: \(reason)", guardRefusal: true)
            }
        }

        // 5. Still matches its rule, and its owner is not running.
        if let reason = ruleMismatch(rule, path: path, homePath: homePath) { return .skip(reason) }
        var owners = rule.conditions.ownerNotRunning
        if rule.provider == "appCaches" { owners.append((path as NSString).lastPathComponent) }
        if let owner = item.ownerBundleID { owners.append(owner) }
        if let owner = owners.first(where: { runningBundleIDs.contains($0) }) {
            return .skip("Quit \(item.ownerBundleID == owner ? "the app" : owner) first")
        }

        // 6 and 7. Nothing linked across, on another disk or only in the cloud inside. A protected
        // file inside (a database, a key, web storage) stays where it is and the rest goes.
        let walk = walk(path, device: identity.device, rule: rule)
        if let problem = walk.problem { return .skip(problem.message, guardRefusal: problem.isGuard) }

        // Age conditions are checked on the newest thing inside.
        if let days = rule.conditions.minimumAgeDays, let newest = walk.newest,
           newest > self.now.addingTimeInterval(-Double(days) * 86_400) {
            return .skip("Changed in the last \(days) day\(days == 1 ? "" : "s")")
        }
        return walk.verdict
    }

    /// Step 8, for a whole item: more than 25% and 100 MB bigger than at the scan means
    /// something is writing there now.
    public static func sizeJumped(planned: ByteCount, measured: Int64) -> Bool {
        let grew = measured - planned.bytes
        return grew > 100_000_000 && Double(measured) > Double(planned.bytes) * 1.25
    }

    // MARK: Rule matching

    func ruleMismatch(_ rule: Rule, path: String, homePath: String) -> String? {
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        switch rule.provider {
        case nil:
            let expander = PathExpander(home: home, userCacheDir: userCacheDir)
            let matched = rule.paths.contains { pattern in
                expander.expand(pattern, exclude: rule.exclude, nameRegex: rule.nameRegex).matches
                    .contains { PathExpander.canonicalSystemAliases($0.standardizedFileURL.path) == path }
            }
            return matched ? nil : "No longer matches what the scan offered"
        case "appCaches":
            let ok = parent == homePath + "/Library/Caches" && name.contains(".") && !name.hasSuffix(".ShipIt")
                && CacheExceptions.bundled.reason(for: name) == nil
            return ok ? nil : "No longer matches what the scan offered"
        case "removedAppCaches":
            let ok = parent == homePath + "/Library/Caches" && CacheShapes.looksLikeBundleID(name)
                && !CacheShapes.isApple(name) && !name.hasSuffix(".ShipIt")
            return ok ? nil : "No longer matches what the scan offered"
        case "chromiumCaches":
            return chromiumMismatch(path, homePath: homePath)
        case "containerCaches":
            guard let id = CacheShapes.containerID(ofCacheMember: path, home: homePath), !CacheShapes.isApple(id),
                  CacheExceptions.bundled.reason(for: id) == nil else { return "No longer matches what the scan offered" }
            return nil
        case "cachesYourCall":
            if parent == homePath + "/Library/Caches" {
                return name.hasSuffix(".ShipIt") || CacheShapes.isApple(name) || CacheExceptions.bundled.isSystemName(name)
                    ? "Not offered" : nil
            }
            if let id = CacheShapes.containerID(ofCacheMember: path, home: homePath) {
                return CacheShapes.isApple(id) ? "Not offered" : nil
            }
            return chromiumMismatch(path, homePath: homePath)
        case "xcodeDerivedData":
            if parent == homePath + "/Library/Developer/Xcode/DerivedData" { return name == "ModuleCache.noindex" ? "Not offered" : nil }
            let fm = FileManager.default
            var isDir: ObjCBool = false
            let layout = path.hasPrefix(homePath + "/Library/Caches/")
                && fm.fileExists(atPath: path + "/info.plist")
                && fm.fileExists(atPath: path + "/Build", isDirectory: &isDir) && isDir.boolValue
            return layout ? nil : "No longer looks like a build folder"
        default:
            return "Not moved by this stage"
        }
    }

    /// A Chromium cache folder inside an app's data folder that still has Chromium's layout,
    /// while the app that holds it is not open.
    func chromiumMismatch(_ path: String, homePath: String) -> String? {
        guard let folder = CacheShapes.chromiumDataFolder(ofMember: path, home: homePath),
              CacheShapes.isChromiumDataFolder(folder) else { return "No longer matches what the scan offered" }
        if CacheShapes.chromiumOwnerRunning(folder) { return "Quit the app first" }
        return nil
    }

    /// The real path of the parent plus the last name, so a link in the last place is kept
    /// as a link and a link higher up shows as a different path.
    func resolvedPath(_ path: String) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        guard let real = realpath(parent, nil) else { return nil }
        defer { free(real) }
        let resolvedParent = PathExpander.canonicalSystemAliases(String(cString: real))
        return resolvedParent == "/" ? "/" + (path as NSString).lastPathComponent
                                     : resolvedParent + "/" + (path as NSString).lastPathComponent
    }

    // MARK: Walking

    struct Problem {
        var message: String
        /// A real never-touch hit (a personal or system place), which counts toward stopping
        /// the run. Names that belong to downloaded packages never do.
        var isGuard = false
    }

    struct WalkResult {
        var bytes: Int64 = 0
        var newest: Date?
        var problem: Problem?
        var entries = 0
        /// Protected entries left in place, relative to the top, and their names.
        var keep: [String] = []
        var keepNames: [String] = []

        /// The verdict when there is no problem.
        var verdict: Verdict {
            if keep.isEmpty { return .ok(bytes: bytes) }
            if bytes == 0 { return .skip("Holds only protected files (\(Self.list(keepNames)))") }
            return .okKeeping(bytes: bytes, keep: keep, names: keepNames)
        }

        static func list(_ names: [String]) -> String {
            let unique = Array(Set(names)).sorted()
            return unique.prefix(2).joined(separator: ", ") + (unique.count > 2 ? " and \(unique.count - 2) more" : "")
        }
    }

    /// What may sit inside a package cache or build folder without keeping it: package
    /// checkouts, test keys and databases. Never a personal or system place.
    static let packageKinds: Set<ProtectionReason.Kind> = [.protectedName, .credential, .database]

    /// Rules whose contents are downloaded packages or build output (see `Rule.packageContents`):
    /// only Safe rules matched by path, removed directly.
    static func allowsPackageContents(_ rule: Rule) -> Bool {
        rule.packageContents && rule.tier == .safe && rule.method.kind == .direct
            && (rule.provider == nil || rule.provider == "xcodeDerivedData")
    }

    /// Looks at everything inside without following links or crossing to another disk. Package
    /// names in package caches are fine; any other protected file or folder that is not a
    /// never-touch place is kept where it is (`Inside.keep`), and the rest can go.
    func walk(_ path: String, device: Int64, rule: Rule) -> WalkResult {
        let checker = SafetyGuard.InsideChecker(top: URL(fileURLWithPath: path), home: home)
        let lenient = Self.allowsPackageContents(rule)
        return Self.walk(path, device: device, entryLimit: walkEntryLimit, timeLimit: walkTimeLimit, classify: { entry in
            guard let reason = checker.reason(parent: entry.parent, name: entry.name) else { return .fine }
            let packageName = Self.packageKinds.contains(reason.kind)
            if lenient, packageName { return .fine }
            if Self.keepableKinds.contains(reason.kind) { return .keep(entry.name) }
            return .problem(Problem(message: "Holds something protected (\(reason))", isGuard: !packageName))
        })
    }

    /// Protected things that are kept in place while the rest of their folder goes: they are
    /// files and folders by name, never a place on the never-touch list.
    static let keepableKinds: Set<ProtectionReason.Kind> = [.database, .credential, .protectedName, .userLibrary]
    /// More protected entries than this in one folder: the whole folder stays.
    static let keepLimit = 200

    /// What the walk makes of one entry.
    enum Inside: Sendable {
        case fine
        /// Leave this entry (and everything in it) where it is; `name` is shown to the user.
        case keep(String)
        case problem(Problem)
    }

    /// The walk itself, with the never-touch check passed in: each checker decides what inside a
    /// folder makes the whole folder stay. Runs on several threads; `inside` is called from
    /// each of them and must be safe to call at once.
    static func walk(_ path: String, device: Int64, entryLimit: Int, timeLimit: Duration,
                     inside: @escaping @Sendable (BulkEntry) -> Problem?) -> WalkResult {
        walk(path, device: device, entryLimit: entryLimit, timeLimit: timeLimit, classify: { entry in
            inside(entry).map(Inside.problem) ?? .fine
        })
    }

    static func walk(_ path: String, device: Int64, entryLimit: Int, timeLimit: Duration,
                     classify: @escaping @Sendable (BulkEntry) -> Inside) -> WalkResult {
        var result = WalkResult()
        var st = stat()
        guard lstat(path, &st) == 0 else { return result }  // vanished: nothing to check
        if Int64(st.st_dev) != device { result.problem = Problem(message: "Part of it is on another disk"); return result }
        if st.st_flags & BulkEntry.datalessFlag != 0 { result.problem = Problem(message: "Part of it is only in iCloud"); return result }
        result.bytes = Int64(st.st_blocks) * 512
        result.newest = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec))
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return result }

        struct State {
            var bytes: Int64 = 0
            var newest = 0
            var seen = 0
            var problem: Problem?
            var keep: [String] = []
            var keepNames: [String] = []
        }
        let clock = ContinuousClock()
        let deadline = clock.now + timeLimit
        let counted = Counter()
        let walked = BulkWalk.walk(path, makeState: { State() }) { (state: inout State, e: BulkEntry) -> BulkVisit in
            state.seen += 1
            if state.seen & 1023 == 0 {
                if counted.add(1024) > entryLimit || clock.now > deadline {
                    state.problem = Problem(message: "Too big to check in time, so it is left alone")
                    return .stop
                }
            }
            if Int64(e.device) != device || e.isMountPoint {
                state.problem = Problem(message: "Part of it is on another disk")
                return .stop
            }
            if e.isDataless {
                state.problem = Problem(message: "Part of it is only in iCloud")
                return .stop
            }
            switch classify(e) {
            case .fine: break
            case .problem(let problem):
                state.problem = problem
                return .stop
            case .keep(let name):
                state.keep.append(e.relativePath)
                state.keepNames.append(name)
                if counted.addKept(1) > keepLimit {
                    state.problem = Problem(message: "Holds too many protected files, so it is left alone")
                    return .stop
                }
                return .skip
            }
            if e.isFirstLink { state.bytes += e.allocSize }
            if e.modified > state.newest { state.newest = e.modified }
            return .go
        }
        for s in walked.states {
            result.bytes += s.bytes
            result.entries += s.seen
            result.keep += s.keep
            result.keepNames += s.keepNames
            if s.newest > 0, let newest = result.newest, Double(s.newest) > newest.timeIntervalSince1970 {
                result.newest = Date(timeIntervalSince1970: Double(s.newest))
            }
        }
        // A real never-touch hit wins over any other reason another thread stopped for.
        let problems = walked.states.compactMap(\.problem)
        if let problem = problems.first(where: \.isGuard) ?? problems.first {
            result.problem = problem
        } else if walked.summary.unreadable > 0 {
            result.problem = Problem(message: "Part of it could not be read, so it is left alone")
        } else if walked.summary.cancelled {
            result.problem = Problem(message: "Stopped")
        }
        return result
    }

    final class Counter: Sendable {
        private let value = Atomic<Int>(0)
        private let kept = Atomic<Int>(0)
        func add(_ n: Int) -> Int { value.add(n, ordering: .relaxed).newValue }
        func addKept(_ n: Int) -> Int { kept.add(n, ordering: .relaxed).newValue }
    }
}
