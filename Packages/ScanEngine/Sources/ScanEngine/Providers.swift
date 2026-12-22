import CleanerCore
import Darwin
import Foundation
import RuleCatalog

/// A possible suggestion before it has passed the guard, been measured and been checked.
struct Candidate: Sendable {
    var url: URL
    var members: [URL]
    var title: String?
    var detail: String?
    var knownSize: ByteCount?
    var lastUsed: Date?
    var blocked: BlockReason?
    var gitState: String?
    /// The finder checked the rule's age itself, so the general check is skipped.
    var ageChecked = false
    var method: RemovalMethod?
    var ownerName: String?
    var ownerBundleID: String?
    var idKey: String?
    var aggregate = false
    /// Sizes from a tool (simctl, docker) for things that are not plain folders.
    var skipVolumeCheck = false

    init(url: URL, members: [URL]? = nil) {
        self.url = url
        self.members = members ?? [url]
    }
}

struct ProviderResult: Sendable {
    var candidates: [Candidate] = []
    var unreadable: [String] = []
    var warnings: [String] = []
}

// MARK: - File system helpers (names and dates only)

enum FS {
    static func lstatInfo(_ path: String) -> stat? {
        var st = stat()
        return lstat(path, &st) == 0 ? st : nil
    }

    static func exists(_ url: URL) -> Bool { lstatInfo(url.path) != nil }

    static func isDirectory(_ url: URL) -> Bool {
        guard let st = lstatInfo(url.path) else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func modified(_ url: URL) -> Date? {
        guard let st = lstatInfo(url.path) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
    }

    static func device(_ url: URL) -> dev_t? { lstatInfo(url.path)?.st_dev }

    /// Child folder names, no hidden ones, no symlinks. nil if unreadable.
    static func childDirectories(_ url: URL) -> [URL]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return nil }
        return names.filter { !$0.hasPrefix(".") }.sorted().map { url.appendingPathComponent($0) }.filter(isDirectory)
    }

    /// The newest modification time of anything in `dir` up to `maxDepth`, skipping the named folders.
    static func newestActivity(in dir: URL, skipping names: Set<String>, maxDepth: Int = 3, maxEntries: Int = 4000) -> Date? {
        guard let root = strdup(dir.path) else { return nil }
        defer { free(root) }
        var argv: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(fts) }
        var newest: Int = 0
        var seen = 0
        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            let level = Int(e.pointee.fts_level)
            if info == FTS_D {
                let name = String(cString: e.pointee.fts_name_ptr)
                if level > 0 && (names.contains(name) || name == ".git") { fts_set(fts, e, FTS_SKIP); continue }
                if level >= maxDepth { fts_set(fts, e, FTS_SKIP) }
                if let st = e.pointee.fts_statp?.pointee, st.st_flags & DirectorySizer.datalessFlag != 0, level > 0 {
                    fts_set(fts, e, FTS_SKIP)
                    continue
                }
            }
            if info == FTS_F || info == FTS_D, level > 0, let st = e.pointee.fts_statp?.pointee {
                newest = max(newest, st.st_mtimespec.tv_sec)
            }
            seen += 1
            if seen > maxEntries { break }
        }
        return newest > 0 ? Date(timeIntervalSince1970: TimeInterval(newest)) : nil
    }

    static func days(from date: Date?, to now: Date) -> Int {
        guard let date else { return Int.max }
        return max(0, Int(now.timeIntervalSince(date) / 86_400))
    }
}

extension FTSENT {
    /// `fts_name` is a flexible array member; read it through the path and name length.
    var fts_name_ptr: UnsafePointer<CChar> {
        UnsafePointer(fts_path).advanced(by: Int(fts_pathlen) - Int(fts_namelen))
    }
}

// MARK: - Providers

enum Providers {
    /// Plain path rules: expand patterns, apply marker files and keep-newest, maybe aggregate.
    static func paths(_ rule: Rule, _ ctx: ScanContext) -> ProviderResult {
        var out = ProviderResult()
        var all: [URL] = []
        for pattern in rule.paths {
            let r = ctx.expander.expand(pattern, exclude: rule.exclude, nameRegex: rule.nameRegex)
            all += r.matches
            out.unreadable += r.unreadable
        }
        if !rule.conditions.markerFiles.isEmpty {
            all = all.filter { url in
                rule.conditions.markerFiles.contains { FS.exists(url.deletingLastPathComponent().appendingPathComponent($0)) }
            }
        }
        if let keep = rule.keepNewest {
            all = dropNewest(all, keep: keep)
        }
        if rule.aggregate {
            if all.isEmpty {
                if let first = out.unreadable.first {
                    var c = Candidate(url: URL(fileURLWithPath: first), members: [])
                    c.blocked = .noAccess
                    c.aggregate = true
                    out.candidates.append(c)
                }
            } else {
                var c = Candidate(url: all[0].deletingLastPathComponent(), members: all)
                c.aggregate = true
                out.candidates.append(c)
            }
        } else {
            out.candidates = all.map { Candidate(url: $0) }
        }
        return out
    }

    /// Group versions of the same thing (same folder, same name without its version) and
    /// leave the newest `keep` of each group out.
    static func dropNewest(_ urls: [URL], keep: Int) -> [URL] {
        let groups = Dictionary(grouping: urls) { $0.deletingLastPathComponent().path + "|" + versionKey($0.lastPathComponent) }
        var result: [URL] = []
        for (_, members) in groups {
            let sorted = members.sorted { (FS.modified($0) ?? .distantPast) > (FS.modified($1) ?? .distantPast) }
            result += sorted.dropFirst(keep)
        }
        return result.sorted { $0.path < $1.path }
    }

    /// "chromium-1140" -> "chromium", "mac_arm-143.0.7499.192" -> "mac_arm", "2.1.325" -> "".
    /// A build in brackets goes first: "iPhone17,1 26.1 (23B85)" -> "iPhone17,1".
    static func versionKey(_ name: String) -> String {
        name.replacingOccurrences(of: #" *\([0-9A-Za-z.]+\)( arm64e?)?$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[-_. ]?v?[0-9][0-9A-Za-z.]*$"#, with: "", options: .regularExpression)
    }

    /// Children of ~/Library/Caches that belong to an installed app and no other rule claims: named
    /// after its bundle id, after a helper of it (`com.foo.app.helper`) or after the app itself.
    static func appCaches(_ rule: Rule, _ ctx: ScanContext, claimed: ClaimedPaths) -> ProviderResult {
        var out = ProviderResult()
        let caches = cachesFolder(ctx)
        guard let children = FS.childDirectories(caches) else {
            out.unreadable.append(caches.path)
            return out
        }
        for dir in children {
            let name = dir.lastPathComponent
            // The whole folder: anything a more specific rule finds inside is then part of it.
            guard !isClaimed(dir, claimed), let owner = safeCacheOwner(name, ctx) else { continue }
            var c = Candidate(url: dir)
            c.title = owner.id == name || !name.contains(".") ? "\(owner.name) cache" : "\(owner.name) cache · \(name)"
            c.ownerName = owner.name
            c.ownerBundleID = owner.id
            if let running = ctx.runningApps[name] ?? ctx.runningApps[owner.id] { c.blocked = .appRunning(running) }
            out.candidates.append(c)
        }
        return out
    }

    /// Xcode's DerivedData, plus custom build folders that have DerivedData's layout.
    static func derivedData(_ rule: Rule, _ ctx: ScanContext) -> ProviderResult {
        var out = ProviderResult()
        var roots = [ctx.home.appendingPathComponent("Library/Developer/Xcode/DerivedData")]
        if let custom = ctx.xcodeCustomDerivedData { roots.append(custom) }
        var seen = Set<String>()
        for root in roots where FS.isDirectory(root) {
            for child in FS.childDirectories(root) ?? [] where child.lastPathComponent != "ModuleCache.noindex" {
                guard seen.insert(child.path).inserted else { continue }
                var c = Candidate(url: child)
                c.title = "Build files: " + projectName(fromDerivedData: child.lastPathComponent)
                c.detail = "Xcode's DerivedData"
                out.candidates.append(c)
            }
        }
        // Discover custom build folders (xcodebuild -derivedDataPath) under ~/Library/Caches.
        let caches = ctx.home.appendingPathComponent("Library/Caches")
        for found in findDerivedDataRoots(under: caches, depth: 3) where !seen.contains(found.path) {
            seen.insert(found.path)
            var c = Candidate(url: found)
            let rel = found.path.replacingOccurrences(of: caches.path + "/", with: "")
            c.title = "Build files: " + rel
            c.detail = "Custom build folder with Xcode's DerivedData layout"
            // A build from the command line may be writing here now, without Xcode being open.
            if let last = FS.newestActivity(in: found, skipping: [], maxDepth: 3), FS.days(from: last, to: ctx.now) < 1 {
                c.blocked = .tooRecent(daysOld: 0, needed: 1)
            }
            out.candidates.append(c)
        }
        return out
    }

    static func isDerivedDataRoot(_ dir: URL) -> Bool {
        guard FS.exists(dir.appendingPathComponent("info.plist")), FS.isDirectory(dir.appendingPathComponent("Build")) else {
            return false
        }
        return ["ModuleCache.noindex", "Logs", "Index.noindex", "CompilationCache.noindex"]
            .contains { FS.isDirectory(dir.appendingPathComponent($0)) }
    }

    static func findDerivedDataRoots(under root: URL, depth: Int) -> [URL] {
        guard depth > 0, let children = FS.childDirectories(root) else { return [] }
        var found: [URL] = []
        for child in children {
            if isDerivedDataRoot(child) {
                found.append(child)
            } else {
                found += findDerivedDataRoots(under: child, depth: depth - 1)
            }
        }
        return found
    }

    /// "Hem-dkfjgkhsdfkjhgsdkfjhgskdjfh" -> "Hem".
    static func projectName(fromDerivedData name: String) -> String {
        name.replacingOccurrences(of: #"-[a-z]{20,}$"#, with: "", options: .regularExpression)
    }

    // MARK: Simulators (through simctl, never file operations)

    /// `simctl list -j devices`, asked once per scan and shared by every simulator rule.
    static func simctlDeviceList(_ ctx: ScanContext, xcrun: String, shared: ScanShared?) async throws -> String {
        let commands = ctx.commands
        let ask: @Sendable () async throws -> String = { try await commands.run(xcrun, ["simctl", "list", "-j", "devices"]) }
        guard let shared else { return try await ask() }
        return try await shared.outputs.output("simctl devices", ask)
    }

    static func simctlDevices(_ rule: Rule, _ ctx: ScanContext, unavailableOnly: Bool, shared: ScanShared? = nil) async -> ProviderResult {
        var out = ProviderResult()
        guard let xcrun = ctx.xcrunPath else { return out }
        let json: String
        do {
            json = try await simctlDeviceList(ctx, xcrun: xcrun, shared: shared)
        } catch {
            out.warnings.append("Could not list simulators: \(error)")
            return out
        }
        let devices = parseDevices(json)
        if unavailableOnly {
            let gone = devices.filter { !$0.isAvailable }
            guard !gone.isEmpty else { return out }
            var c = Candidate(url: ctx.home.appendingPathComponent("Library/Developer/CoreSimulator/Devices"),
                              members: gone.map(\.directory))
            c.aggregate = true
            c.knownSize = ByteCount(gone.compactMap(\.dataSize).reduce(0, +))
            c.detail = gone.map(\.name).joined(separator: ", ")
            c.idKey = "unavailable"
            c.skipVolumeCheck = true
            out.candidates.append(c)
        } else {
            for d in devices where d.isAvailable {
                var c = Candidate(url: d.directory)
                c.title = d.name
                // The device type only when the name does not already say it.
                c.detail = d.name == d.deviceType ? d.runtime : "\(d.runtime) · \(d.deviceType)"
                c.knownSize = d.dataSize.map { ByteCount($0) }
                c.lastUsed = d.lastUsed
                c.method = .command("xcrun simctl delete \(d.udid)")
                c.idKey = d.udid
                if d.state == "Booted" { c.blocked = .simulatorBooted }
                out.candidates.append(c)
            }
        }
        return out
    }

    struct SimDevice: Sendable {
        var udid, name, runtime, deviceType, state: String
        var isAvailable: Bool
        var dataSize: Int64?
        var lastUsed: Date?
        var directory: URL
    }

    static func parseDevices(_ json: String) -> [SimDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let byRuntime = root["devices"] as? [String: [[String: Any]]] else { return [] }
        var result: [SimDevice] = []
        for (runtimeKey, list) in byRuntime {
            for d in list {
                guard let udid = d["udid"] as? String, let dataPath = d["dataPath"] as? String else { continue }
                result.append(SimDevice(
                    udid: udid, name: d["name"] as? String ?? udid, runtime: runtimeName(runtimeKey),
                    deviceType: deviceTypeName(d["deviceTypeIdentifier"] as? String ?? ""),
                    state: d["state"] as? String ?? "", isAvailable: d["isAvailable"] as? Bool ?? true,
                    dataSize: (d["dataPathSize"] as? NSNumber)?.int64Value,
                    lastUsed: (d["lastUsedAt"] as? String).flatMap(parseDate),
                    directory: URL(fileURLWithPath: dataPath).deletingLastPathComponent()))
            }
        }
        return result.sorted { ($0.dataSize ?? 0) > ($1.dataSize ?? 0) }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-4" -> "iOS 26.4".
    static func runtimeName(_ key: String) -> String {
        let last = key.components(separatedBy: "SimRuntime.").last ?? key
        let parts = last.split(separator: "-")
        guard let os = parts.first else { return last }
        return parts.count > 1 ? "\(os) \(parts.dropFirst().joined(separator: "."))" : String(os)
    }

    /// "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro" -> "iPhone 17 Pro".
    static func deviceTypeName(_ key: String) -> String {
        (key.components(separatedBy: "SimDeviceType.").last ?? key).replacingOccurrences(of: "-", with: " ")
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    static func simctlRuntimes(_ rule: Rule, _ ctx: ScanContext, shared: ScanShared? = nil) async -> ProviderResult {
        var out = ProviderResult()
        guard let xcrun = ctx.xcrunPath else { return out }
        let json: String
        do {
            json = try await ctx.commands.run(xcrun, ["simctl", "runtime", "list", "-j"])
        } catch {
            out.warnings.append("Could not list simulator runtimes: \(error)")
            return out
        }
        let devicesJSON = (try? await simctlDeviceList(ctx, xcrun: xcrun, shared: shared)) ?? ""
        let devices = parseDevices(devicesJSON)
        out.candidates = parseRuntimes(json).map { r in
            let users = devices.filter { $0.runtime == r.name }.count
            var c = Candidate(url: URL(fileURLWithPath: r.mountPath))
            c.title = "\(r.name) runtime"
            c.detail = "Build \(r.build) · \(users) simulator\(users == 1 ? "" : "s") use it"
            c.knownSize = ByteCount(r.size)
            c.lastUsed = r.lastUsed
            c.method = .command("xcrun simctl runtime delete \(r.identifier)")
            c.idKey = r.identifier
            c.skipVolumeCheck = true
            return c
        }
        return out
    }

    struct SimRuntime: Sendable {
        var identifier, name, build, mountPath: String
        var size: Int64
        var lastUsed: Date?
    }

    static func parseRuntimes(_ json: String) -> [SimRuntime] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]] else { return [] }
        return root.values.compactMap { r in
            guard let id = r["identifier"] as? String, (r["deletable"] as? Bool) ?? false,
                  let mount = (r["mountPath"] as? String) ?? (r["runtimeBundlePath"] as? String) else { return nil }
            return SimRuntime(identifier: id, name: runtimeName(r["runtimeIdentifier"] as? String ?? id),
                              build: r["build"] as? String ?? "", mountPath: mount,
                              size: (r["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
                              lastUsed: (r["lastUsedAt"] as? String).flatMap(parseDate))
        }.sorted { $0.name < $1.name }
    }

    // MARK: Docker (only when its data exists; volumes never)

    static func docker(_ rule: Rule, _ ctx: ScanContext, type: String) async -> ProviderResult {
        var out = ProviderResult()
        let data = ctx.home.appendingPathComponent("Library/Containers/com.docker.docker/Data")
        guard FS.exists(data), let docker = ctx.dockerPath else { return out }
        guard let lines = try? await ctx.commands.run(docker, ["system", "df", "--format", "{{json .}}"]) else {
            out.warnings.append("Docker data is present but Docker did not answer; is Docker running?")
            return out
        }
        for entry in parseDockerDF(lines) where entry.type == type && entry.reclaimable > 0 {
            var c = Candidate(url: ctx.home.appendingPathComponent("Library/Containers/com.docker.docker"))
            c.knownSize = ByteCount(entry.reclaimable)
            c.detail = "Reported by docker system df"
            c.idKey = type
            c.skipVolumeCheck = true
            out.candidates.append(c)
        }
        return out
    }

    static func parseDockerDF(_ output: String) -> [(type: String, reclaimable: Int64)] {
        output.split(separator: "\n").compactMap { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = obj["Type"] as? String, let rec = obj["Reclaimable"] as? String else { return nil }
            return (type, parseDockerSize(rec))
        }
    }

    /// "1.234GB (40%)" -> bytes. Docker uses decimal units.
    static func parseDockerSize(_ s: String) -> Int64 {
        let token = s.split(separator: " ").first.map(String.init) ?? s
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
        for (suffix, factor) in units where token.hasSuffix(suffix) {
            return Int64((Double(token.dropLast(suffix.count)) ?? 0) * factor)
        }
        return 0
    }

    // MARK: Project build folders

    static let buildFolderMarkers = CacheShapes.buildFolderMarkers

    /// One build folder found in a project, with when the project was last worked on.
    struct BuildFolder: Sendable {
        var url: URL
        var project: URL
        var last: Date?
        var git: String?
        /// Output the next build makes again by itself, in a project left alone for a month.
        func isLeftOver(now: Date) -> Bool {
            CacheShapes.isSelfRebuilding(url.path)
                && ProjectInfo.isIdle(lastActivity: last, days: CacheShapes.idleProjectDays, now: now)
        }
    }

    /// Every build folder in the project folders. Searched once per scan when `shared` is given.
    static func buildFolders(_ ctx: ScanContext, git: GitInspector?, concurrency: Int = 6, shared: ScanShared?) async -> [BuildFolder] {
        if let shared { return await shared.projects.value { await buildFolders(ctx, git: git, concurrency: concurrency, shared: nil) } }
        // Each folder at the top of a project root is searched on its own task.
        var seen = Set<String>()
        var hits: [URL] = []
        for root in ctx.projectRoots.filter(FS.isDirectory) {
            // One disk can answer to "Code" and "code": the same folder is searched once.
            guard let st = FS.lstatInfo(root.path), seen.insert("\(st.st_dev):\(st.st_ino)").inserted else { continue }
            hits += await findBuildFoldersConcurrently(in: root)
        }
        // Then each project's last activity and git state, several projects at once.
        let projects = Array(Set(hits.map { $0.deletingLastPathComponent().path })).sorted()
        let facts: [String: (last: Date?, git: String?)] = await withTaskGroup(of: (String, Date?, String?).self) { group in
            var pending = projects[...]
            func addNext() {
                guard let path = pending.popFirst() else { return }
                group.addTask {
                    if Task.isCancelled { return (path, nil, nil) }
                    let project = URL(fileURLWithPath: path)
                    let last = CacheShapes.projectActivity(path)
                    var state: String?
                    // Git is asked only about projects that may be offered: one in use is left
                    // alone whatever it says, and there can be hundreds of those.
                    if let git, ProjectInfo.isIdle(lastActivity: last, days: ctx.projectIdleDays ?? 7, now: ctx.now), let repo = repoRoot(from: project, stopAt: ctx.home) { state = await git.state(of: repo)?.summary }
                    return (path, last, state)
                }
            }
            for _ in 0..<max(1, concurrency) { addNext() }
            var out: [String: (last: Date?, git: String?)] = [:]
            while let (path, last, state) = await group.next() {
                out[path] = (last, state)
                addNext()
            }
            return out
        }
        return hits.map { hit in
            let project = hit.deletingLastPathComponent()
            return BuildFolder(url: hit, project: project, last: facts[project.path]?.last ?? nil, git: facts[project.path]?.git ?? nil)
        }
    }

    static func candidate(for f: BuildFolder, _ ctx: ScanContext) -> Candidate {
        var c = Candidate(url: f.url)
        c.title = "\(f.url.lastPathComponent) · \(projectName(f.project, home: ctx.home))"
        c.detail = f.project.path.replacingOccurrences(of: ctx.home.path + "/", with: "~/")
        c.lastUsed = f.last
        c.gitState = f.git
        return c
    }

    /// Dependencies and build output the person decides about. Output of projects left alone for a
    /// month is the Safe rule's (`idleProjectBuilds`).
    static func projectBuilds(_ rule: Rule, _ ctx: ScanContext, git: GitInspector?, shared: ScanShared? = nil) async -> ProviderResult {
        var out = ProviderResult()
        let needed = ctx.projectIdleDays ?? rule.conditions.projectIdleDays ?? 7
        for f in await buildFolders(ctx, git: git, shared: shared) where !f.isLeftOver(now: ctx.now) {
            if Task.isCancelled { break }
            var c = candidate(for: f, ctx)
            // The Dev modules' one idle rule: no activity found is not idle.
            if !ProjectInfo.isIdle(lastActivity: f.last, days: needed, now: ctx.now) {
                c.blocked = .activeProject(daysIdle: f.last == nil ? -1 : FS.days(from: f.last, to: ctx.now), needed: needed)
            }
            out.candidates.append(c)
        }
        return out
    }

    static func idleProjectBuilds(_ rule: Rule, _ ctx: ScanContext, git: GitInspector?, shared: ScanShared? = nil) async -> ProviderResult {
        var out = ProviderResult()
        out.candidates = await buildFolders(ctx, git: git, shared: shared).filter { $0.isLeftOver(now: ctx.now) }.map { candidate(for: $0, ctx) }
        return out
    }

    /// What the walk does with a folder it meets: take it as a build folder, skip it, or go in.
    enum BuildWalkStep { case take, skip, enter }

    static func buildWalkStep(name: String, url: URL, level: Int, maxDepth: Int) -> BuildWalkStep {
        if let markers = buildFolderMarkers[name] {
            let parent = url.deletingLastPathComponent()
            let marked = markers.contains { FS.exists(parent.appendingPathComponent($0)) }
                || (name == ".venv" && FS.exists(url.appendingPathComponent("pyvenv.cfg")))
            return marked ? .take : .skip
        }
        if name == ".git" || name.hasSuffix(".app") || name == "Library" || level >= maxDepth
            || heavyNames.contains(name)
            || (name.hasPrefix(".") && name != ".codex") {
            return .skip
        }
        return .enter
    }

    /// The same search as `findBuildFolders`, with each folder at the top of `root` walked on
    /// its own task (at most `concurrency` at once). Results come in name order.
    static func findBuildFoldersConcurrently(in root: URL, maxDepth: Int = 10, concurrency: Int = 6) async -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        var direct: [URL] = []
        var tops: [URL] = []
        for name in names.sorted() {
            let url = root.appendingPathComponent(name)
            guard let st = FS.lstatInfo(url.path), (st.st_mode & S_IFMT) == S_IFDIR,
                  st.st_flags & DirectorySizer.datalessFlag == 0 else { continue }
            switch buildWalkStep(name: name, url: url, level: 1, maxDepth: maxDepth) {
            case .take: direct.append(url)
            case .skip: continue
            case .enter: tops.append(url)
            }
        }
        let folders = tops
        let found: [Int: [URL]] = await withTaskGroup(of: (Int, [URL]).self) { group in
            var pending = Array(folders.indices)[...]
            func addNext() {
                guard let i = pending.popFirst() else { return }
                group.addTask { (i, Task.isCancelled ? [] : findBuildFolders(in: folders[i], maxDepth: maxDepth - 1)) }
            }
            for _ in 0..<max(1, concurrency) { addNext() }
            var out: [Int: [URL]] = [:]
            while let (i, urls) = await group.next() {
                out[i] = urls
                addNext()
            }
            return out
        }
        return direct + tops.indices.flatMap { found[$0] ?? [] }
    }

    /// Names-only walk; prunes every match and never descends into node_modules or .git.
    static func findBuildFolders(in root: URL, maxDepth: Int = 10) -> [URL] {
        guard let r = strdup(root.path) else { return [] }
        defer { free(r) }
        var argv: [UnsafeMutablePointer<CChar>?] = [r, nil]
        // FTS_NOSTAT: files are typed from the directory listing, only folders are stat'ed.
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR | FTS_NOSTAT, nil) else { return [] }
        defer { fts_close(fts) }
        var found: [URL] = []
        while let e = fts_read(fts) {
            if Task.isCancelled { break }
            guard Int32(e.pointee.fts_info) == FTS_D else { continue }
            let level = Int(e.pointee.fts_level)
            guard level > 0 else { continue }
            let name = String(cString: e.pointee.fts_name_ptr)
            let path = String(cString: e.pointee.fts_path)
            if let st = e.pointee.fts_statp?.pointee, st.st_flags & DirectorySizer.datalessFlag != 0 {
                fts_set(fts, e, FTS_SKIP)
                continue
            }
            let url = URL(fileURLWithPath: path)
            switch buildWalkStep(name: name, url: url, level: level, maxDepth: maxDepth) {
            case .take:
                found.append(url)
                fts_set(fts, e, FTS_SKIP)
            case .skip:
                fts_set(fts, e, FTS_SKIP)
            case .enter:
                break
            }
        }
        return found
    }

    /// Folders that never hold a project root worth finding and are slow to walk.
    static let heavyNames: Set<String> = ["DerivedData", "Pods", "Carthage", "vendor", "build", "Build", "out",
                                          "__pycache__", "site-packages", "xcuserdata", "SourcePackages"]

    /// The project's name as people know it. A package inside a repository (apps/mac,
    /// packages/HemKit) is named with the repository too, so copies in several checkouts
    /// read "drag-timer › mac" and "fast-main › mac" instead of "mac" twice.
    static func projectName(_ project: URL, home: URL) -> String {
        guard let repo = repoRoot(from: project, stopAt: home), repo.path != project.path else { return project.lastPathComponent }
        return "\(repo.lastPathComponent) › \(project.lastPathComponent)"
    }

    static func repoRoot(from dir: URL, stopAt: URL) -> URL? {
        var current = dir
        while current.path.count >= stopAt.path.count {
            if FS.exists(current.appendingPathComponent(".git")) { return current }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    // MARK: Agent worktrees

    static func worktrees(_ rule: Rule, _ ctx: ScanContext, git: GitInspector?) async -> ProviderResult {
        var out = paths(Rule(id: rule.id, title: rule.title, owner: rule.owner, group: rule.group, tier: rule.tier,
                             paths: rule.paths, why: rule.why, recreates: rule.recreates), ctx)
        guard let git else {
            out.candidates = []
            return out
        }
        let repos = out.candidates.filter { FS.isDirectory($0.url) && FS.exists($0.url.appendingPathComponent(".git")) }
        // Several worktrees are asked at once; the order stays the scan's.
        let states: [Int: GitState?] = await withTaskGroup(of: (Int, GitState?).self) { group in
            var pending = Array(repos.indices)[...]
            func addNext() {
                guard let i = pending.popFirst() else { return }
                group.addTask { (i, Task.isCancelled ? nil : await git.state(of: repos[i].url)) }
            }
            for _ in 0..<6 { addNext() }
            var found: [Int: GitState?] = [:]
            while let (i, state) = await group.next() {
                found[i] = state
                addNext()
            }
            return found
        }
        var result: [Candidate] = []
        for (i, var c) in repos.enumerated() {
            if Task.isCancelled { break }
            guard let state = states[i] ?? nil else {
                out.warnings.append("Could not read git state of \(c.url.path); left out.")
                continue
            }
            c.gitState = state.summary
            c.title = c.url.lastPathComponent
            c.detail = c.url.path.replacingOccurrences(of: ctx.home.path + "/", with: "~/")
            c.lastUsed = FS.newestActivity(in: c.url, skipping: Set(buildFolderMarkers.keys), maxDepth: 2)
            c.method = .command("git worktree remove \(c.url.path)")
            if !state.isCleanAndPushed { c.blocked = .unpushedWork(state.summary) }
            result.append(c)
        }
        out.candidates = result
        return out
    }
}
