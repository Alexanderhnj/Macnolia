import CleanerCore
import Foundation
import RuleCatalog
import SafetyGuard
import Synchronization

/// Caches found by their shape rather than a fixed path: caches of removed apps, Chromium and
/// Electron apps' cache folders, sandboxed apps' caches, and the ones that are Your call.
/// Read-only: names, dates and links only.
extension Providers {
    static func cachesFolder(_ ctx: ScanContext) -> URL { ctx.home.appendingPathComponent("Library/Caches") }

    /// Whether a specific rule offers this whole folder.
    static func isClaimed(_ url: URL, _ claimed: ClaimedPaths) -> Bool {
        claimed.whole.contains(PathExpander.canonicalSystemAliases(url.path))
    }

    /// The installed app whose cache this is, when that cache comes back for free: by bundle id,
    /// by a helper's id, or by the app's own name. Nil for Apple's, for macOS's own folders, and
    /// for the caches on the exception list (Your call).
    static func safeCacheOwner(_ name: String, _ ctx: ScanContext) -> (id: String, name: String)? {
        if name.hasSuffix(".ShipIt") || CacheShapes.isApple(name) || ctx.exceptions.isSystemName(name)
            || ctx.exceptions.reason(for: name) != nil { return nil }
        let owner: (id: String, name: String)? = if name.contains("."), let app = ctx.appName(name) {
            (name, app)
        } else {
            installedOwner(of: name, ctx) ?? ctx.appForFolder(name)
        }
        guard let owner, !CacheShapes.isApple(owner.id), ctx.exceptions.reason(for: owner.id) == nil else { return nil }
        return owner
    }

    /// The installed app a cache name belongs to: the name itself or a shorter id of three
    /// parts or more (`com.foo.app.helper` belongs to `com.foo.app`).
    static func installedOwner(of id: String, _ ctx: ScanContext) -> (id: String, name: String)? {
        guard CacheShapes.looksLikeBundleID(id) else { return nil }
        var parts = id.split(separator: ".").map(String.init)
        while parts.count >= 3 {
            let candidate = parts.joined(separator: ".")
            if let name = ctx.appName(candidate) { return (candidate, name) }
            parts.removeLast()
        }
        return nil
    }

    /// A cache named after an app that is gone: shaped like a bundle id, not Apple's, no app
    /// (or app it is a helper of) on this Mac or running, and settings or saved state that only
    /// a real app writes are still there.
    static func isRemovedApp(_ id: String, _ ctx: ScanContext) -> Bool {
        guard CacheShapes.looksLikeBundleID(id), !CacheShapes.isApple(id), !id.hasSuffix(".ShipIt"),
              !AppFootprint.systemIDs.contains(id.lowercased()) else { return false }
        var parts = id.split(separator: ".").map(String.init)
        while parts.count >= 3 {
            let candidate = parts.joined(separator: ".")
            if ctx.appName(candidate) != nil || ctx.isKnownApp(candidate) { return false }
            if ctx.runningApps.keys.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) { return false }
            parts.removeLast()
        }
        let library = ctx.home.appendingPathComponent("Library")
        let evidence = ["Preferences/\(id).plist", "Saved Application State/\(id).savedState", "Containers/\(id)",
                        "HTTPStorages/\(id)", "Application Scripts/\(id)", "WebKit/\(id)"]
        return evidence.contains { FS.exists(library.appendingPathComponent($0)) }
    }

    /// The running app with this name, ignoring case ("discord" is Discord).
    static func runningApp(named name: String, _ ctx: ScanContext) -> String? {
        ctx.runningApps.values.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    // MARK: Removed apps

    static func removedAppCaches(_ rule: Rule, _ ctx: ScanContext, claimed: ClaimedPaths) -> ProviderResult {
        var out = ProviderResult()
        let caches = cachesFolder(ctx)
        guard let children = FS.childDirectories(caches) else {
            out.unreadable.append(caches.path)
            return out
        }
        for dir in children where !isClaimed(dir, claimed) && isRemovedApp(dir.lastPathComponent, ctx) {
            var c = Candidate(url: dir)
            let id = dir.lastPathComponent
            let name = AppFootprint.readableName(id)
            c.title = "\(name) cache"
            c.detail = "No app on this Mac uses \(id)"
            c.ownerName = name
            c.ownerBundleID = id
            out.candidates.append(c)
        }
        return out
    }

    // MARK: Chromium and Electron apps

    /// The cache folders inside `~/Library/Application Support/<App>/` for folders that have
    /// Chromium's layout. The Safe rule takes apps found in the app folders; the Your call rule
    /// takes the ones no app names, and the ones on the exception list.
    static func chromiumCaches(_ rule: Rule, _ ctx: ScanContext, claimed: ClaimedPaths, yourCall: Bool) -> ProviderResult {
        var out = ProviderResult()
        let support = ctx.home.appendingPathComponent("Library/Application Support")
        guard let children = FS.childDirectories(support) else {
            if !yourCall { out.unreadable.append(support.path) }
            return out
        }
        for dir in children {
            let folder = dir.lastPathComponent
            if isClaimed(dir, claimed) || CacheShapes.isApple(folder) { continue }
            // Browser profiles and other never-touch folders are not looked into at all.
            if SafetyGuard.protection(for: dir, home: ctx.home) != nil { continue }
            guard CacheShapes.isChromiumDataFolder(dir.path) else { continue }
            let members = CacheShapes.chromiumCacheFolders.map { dir.appendingPathComponent($0) }.filter(FS.isDirectory)
            guard !members.isEmpty else { continue }
            let owner = ctx.appForFolder(folder)
            let exception = ctx.exceptions.reason(for: folder) ?? owner.flatMap { ctx.exceptions.reason(for: $0.id) }
            let isYourCall = owner == nil || exception != nil
            guard isYourCall == yourCall else { continue }

            let name = owner?.name ?? folder
            var c = Candidate(url: dir, members: members)
            c.aggregate = true
            c.title = "\(name) web caches"
            c.detail = exception ?? (owner == nil ? "No app on this Mac is named \(folder)" : nil)
            c.ownerName = name
            c.ownerBundleID = owner?.id
            if let id = owner?.id, let running = ctx.runningApps[id] {
                c.blocked = .appRunning(running)
            } else if let running = runningApp(named: name, ctx) ?? runningApp(named: folder, ctx) {
                c.blocked = .appRunning(running)
            } else if CacheShapes.chromiumOwnerRunning(dir.path) {
                c.blocked = .appRunning(name)
            }
            out.candidates.append(c)
        }
        return out
    }

    // MARK: Sandboxed apps

    /// What is inside `~/Library/Containers/<id>/Data/Library/Caches`, only with Full Disk
    /// Access (without it macOS asks the person for every container). Apple's containers and
    /// the never-touch ones are not looked into.
    static func containerCaches(_ rule: Rule, _ ctx: ScanContext, yourCall: Bool) -> ProviderResult {
        var out = ProviderResult()
        guard ctx.fullDiskAccess else { return out }
        let containers = ctx.home.appendingPathComponent("Library/Containers")
        guard let children = FS.childDirectories(containers) else { return out }
        for dir in children {
            let id = dir.lastPathComponent
            if CacheShapes.isApple(id) || SafetyGuard.protection(for: dir, home: ctx.home) != nil { continue }
            let exception = ctx.exceptions.reason(for: id)
            guard (exception != nil) == yourCall else { continue }
            let caches = dir.appendingPathComponent("Data/Library/Caches")
            // A real folder only: containers link Desktop, Downloads and more to your own folders.
            guard FS.isDirectory(caches), let members = FS.childDirectories(caches), !members.isEmpty else { continue }
            let name = ctx.appName(id) ?? AppFootprint.readableName(id)
            var c = Candidate(url: caches, members: members)
            c.aggregate = true
            c.title = "\(name) cache"
            c.detail = exception
            c.ownerName = name
            c.ownerBundleID = id
            c.idKey = caches.path
            if let running = ctx.runningApps[id] { c.blocked = .appRunning(running) }
            out.candidates.append(c)
        }
        return out
    }

    // MARK: Tagged by their tool

    /// Folders in ~/Library/Caches and ~/.cache that carry the standard cache tag, which says that
    /// everything inside can be made again. SwiftPM build folders kept there are the big ones.
    static func taggedCaches(_ rule: Rule, _ ctx: ScanContext, claimed: ClaimedPaths) -> ProviderResult {
        var out = ProviderResult()
        let home = PathExpander.canonicalSystemAliases(ctx.home.path)
        out.candidates = claimed.tagged.map { path in
            var c = Candidate(url: URL(fileURLWithPath: path))
            let rel = path.replacingOccurrences(of: home + "/Library/Caches/", with: "").replacingOccurrences(of: home + "/.cache/", with: "")
            c.title = "Build files: " + rel
            c.detail = "Marked by its tool as safe to make again"
            c.idKey = path
            return c
        }
        return out
    }

    // MARK: Caches nobody uses

    /// Folders in ~/Library/Caches that no rule and no installed app names, and that nothing has
    /// written, moved or read for two weeks. One that holds a repository or a document library
    /// stays the person's call.
    static func idleCaches(_ rule: Rule, _ ctx: ScanContext, claimed: ClaimedPaths) -> ProviderResult {
        var out = ProviderResult()
        for (dir, base) in unnamedCaches(ctx, claimed) where isIdle(base, ctx) {
            if Task.isCancelled { break }
            var c = base
            c.title = "Cache · \(dir.lastPathComponent)"
            c.detail = "Not used for \(CacheShapes.idleCacheDays) days or more"
            out.candidates.append(c)
        }
        return out
    }

    /// The folders in ~/Library/Caches nobody names, with what may be offered of each.
    static func unnamedCaches(_ ctx: ScanContext, _ claimed: ClaimedPaths) -> [(dir: URL, candidate: Candidate)] {
        (FS.childDirectories(cachesFolder(ctx)) ?? []).compactMap { dir in
            let name = dir.lastPathComponent
            if name.hasSuffix(".ShipIt") || CacheShapes.isApple(name) || ctx.exceptions.isSystemName(name)
                || ctx.exceptions.reason(for: name) != nil || safeCacheOwner(name, ctx) != nil || ctx.appName(name) != nil
                || installedOwner(of: name, ctx) != nil || isRemovedApp(name, ctx)
                || ctx.runningApps[name] != nil || runningApp(named: name, ctx) != nil { return nil }
            return claimed.candidate(for: dir).map { (dir, $0) }
        }
    }

    static func isIdle(_ c: Candidate, _ ctx: ScanContext) -> Bool {
        let cutoff = ctx.now.addingTimeInterval(-Double(CacheShapes.idleCacheDays) * 86_400)
        return c.members.allSatisfy {
            IdleCheck.look(at: $0.path, idleSince: cutoff, openPaths: [], holds: { SafetyGuard.holdsOwnWork(named: $0.name) }) == .leftOver
        }
    }

    // MARK: Temporary files

    /// Left-over files and folders in the shared temporary folder: the person's own, not written,
    /// moved or read for as long as the rule says, and not open in any program. Whole units only.
    static func tempFiles(_ rule: Rule, _ ctx: ScanContext) -> ProviderResult {
        var out = ProviderResult()
        guard let folder = ctx.tempDir else { return out }
        let root = PathExpander.canonicalSystemAliases(folder.path)
        let days = rule.conditions.minimumAgeDays ?? 3
        let cutoff = ctx.now.addingTimeInterval(-Double(days) * 86_400)
        let open = OpenFiles.paths(under: root)
        // There can be thousands of units and most are tiny, so several are looked at at once.
        let units = Array(TempUnits.units(in: root).prefix(20_000))
        let leftOver = Mutex([Int]())
        let next = Atomic<Int>(0)
        let cancelled = Atomic<Bool>(false)
        @Sendable func look(_ i: Int) {
            let unit = units[i]
            let checker = SafetyGuard.InsideChecker(top: URL(fileURLWithPath: unit), home: ctx.home)
            let verdict = IdleCheck.look(at: unit, idleSince: cutoff, openPaths: open) { entry in
                // A repository, a key or a login keeps the whole unit. A database here is throwaway,
                // as in a cache folder: macOS empties this place at every restart.
                checker.reason(parent: entry.parent, name: entry.name).map { $0.kind != .database } ?? false
            }
            if verdict == .leftOver { leftOver.withLock { $0.append(i) } }
        }
        withUnsafeCurrentTask { task in
            nonisolated(unsafe) let task = task
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                while !cancelled.load(ordering: .relaxed) {
                    let i = next.add(1, ordering: .relaxed).oldValue
                    guard i < units.count else { return }
                    if task?.isCancelled == true { cancelled.store(true, ordering: .relaxed); return }
                    look(i)
                }
            }
        }
        let members = leftOver.withLock { $0.sorted() }.prefix(2_000).map { URL(fileURLWithPath: units[$0]) }
        guard !members.isEmpty else { return out }
        var c = Candidate(url: URL(fileURLWithPath: root), members: members)
        c.aggregate = true
        // Every file in them was just looked at, more strictly than the general age check.
        c.ageChecked = true
        c.title = "Old temporary files"
        c.detail = "\(members.count) item\(members.count == 1 ? "" : "s") nothing has used for \(days) days or more"
        out.candidates = [c]
        return out
    }

    // MARK: Your call

    /// Caches that are the person's call: installed apps' caches on the exception list, folders
    /// in ~/Library/Caches that no rule and no app names and that were used lately, and the
    /// Chromium and sandbox caches above that no app names or that are on the exception list.
    /// Never macOS's own folders.
    static func cachesYourCall(_ rule: Rule, _ ctx: ScanContext, claimed: ClaimedPaths) -> ProviderResult {
        var out = ProviderResult()
        let caches = cachesFolder(ctx)
        for dir in FS.childDirectories(caches) ?? [] {
            let name = dir.lastPathComponent
            if name.hasSuffix(".ShipIt") || CacheShapes.isApple(name) || ctx.exceptions.isSystemName(name)
                || isRemovedApp(name, ctx) || safeCacheOwner(name, ctx) != nil { continue }
            guard var c = claimed.candidate(for: dir) else { continue }
            let owner = ctx.appName(name).map { (id: name, name: $0) } ?? installedOwner(of: name, ctx) ?? ctx.appForFolder(name)
            let reason = ctx.exceptions.reason(for: name) ?? owner.flatMap { ctx.exceptions.reason(for: $0.id) }
            if let owner {
                c.title = owner.id == name || !name.contains(".") ? "\(owner.name) cache" : "\(owner.name) cache · \(name)"
                c.detail = reason ?? "A part of \(owner.name) keeps this"
                c.ownerName = owner.name
                c.ownerBundleID = owner.id
            } else {
                c.title = "Cache · \(name)"
                c.detail = reason ?? "No app on this Mac names this folder"
            }
            if let id = c.ownerBundleID, let running = ctx.runningApps[id] {
                c.blocked = .appRunning(running)
            } else if let running = ctx.runningApps[name] ?? runningApp(named: c.ownerName ?? name, ctx) {
                c.blocked = .appRunning(running)
            }
            // Left over for two weeks and nobody's: the Safe rule offers it (`idleCaches`).
            if owner == nil, reason == nil, c.blocked == nil, isIdle(c, ctx) { continue }
            out.candidates.append(c)
        }
        let web = chromiumCaches(rule, ctx, claimed: claimed, yourCall: true)
        let sandbox = containerCaches(rule, ctx, yourCall: true)
        out.candidates += web.candidates + sandbox.candidates
        return out
    }
}
