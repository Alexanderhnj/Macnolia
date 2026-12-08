import CleanerCore
import Foundation
import RuleCatalog
import SafetyGuard

/// Caches found by their shape rather than a fixed path: caches of removed apps, Chromium and
/// Electron apps' cache folders, sandboxed apps' caches, and the ones that are Your call.
/// Read-only: names, dates and links only.
extension Providers {
    static func cachesFolder(_ ctx: ScanContext) -> URL { ctx.home.appendingPathComponent("Library/Caches") }

    /// Whether a specific rule names this folder (paths compared as the expander writes them).
    static func isClaimed(_ url: URL, _ claimed: Set<String>) -> Bool {
        claimed.contains(PathExpander.canonicalSystemAliases(url.path))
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

    static func removedAppCaches(_ rule: Rule, _ ctx: ScanContext, claimed: Set<String>) -> ProviderResult {
        var out = ProviderResult()
        let caches = cachesFolder(ctx)
        guard let children = FS.childDirectories(caches) else {
            out.unreadable.append(caches.path)
            return out
        }
        for dir in children where !isClaimed(dir, claimed) && isRemovedApp(dir.lastPathComponent, ctx) {
            let id = dir.lastPathComponent
            let name = AppFootprint.readableName(id)
            var c = Candidate(url: dir)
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
    static func chromiumCaches(_ rule: Rule, _ ctx: ScanContext, claimed: Set<String>, yourCall: Bool) -> ProviderResult {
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

    // MARK: Your call

    /// Caches that are the person's call: installed apps' caches on the exception list, folders
    /// in ~/Library/Caches that no rule and no app names, and the Chromium and sandbox caches
    /// above that no app names or that are on the exception list. Never macOS's own folders.
    static func cachesYourCall(_ rule: Rule, _ ctx: ScanContext, claimed: Set<String>) -> ProviderResult {
        var out = ProviderResult()
        let caches = cachesFolder(ctx)
        for dir in FS.childDirectories(caches) ?? [] {
            let name = dir.lastPathComponent
            if isClaimed(dir, claimed) || name.hasSuffix(".ShipIt") || CacheShapes.isApple(name)
                || ctx.exceptions.isSystemName(name) || isRemovedApp(name, ctx) { continue }
            var c = Candidate(url: dir)
            if let appName = ctx.appName(name) {
                guard let reason = ctx.exceptions.reason(for: name) else { continue }  // a Safe app cache
                c.title = "\(appName) cache"
                c.detail = reason
                c.ownerName = appName
                c.ownerBundleID = name
            } else if let owner = installedOwner(of: name, ctx) {
                c.title = "\(owner.name) cache · \(name)"
                c.detail = ctx.exceptions.reason(for: name) ?? "A part of \(owner.name) keeps this"
                c.ownerName = owner.name
                c.ownerBundleID = owner.id
            } else {
                c.title = "Cache · \(name)"
                c.detail = "No app on this Mac names this folder"
            }
            if let id = c.ownerBundleID, let running = ctx.runningApps[id] {
                c.blocked = .appRunning(running)
            } else if let running = ctx.runningApps[name] ?? runningApp(named: c.ownerName ?? name, ctx) {
                c.blocked = .appRunning(running)
            }
            out.candidates.append(c)
        }
        let web = chromiumCaches(rule, ctx, claimed: claimed, yourCall: true)
        let sandbox = containerCaches(rule, ctx, yourCall: true)
        out.candidates += web.candidates + sandbox.candidates
        return out
    }
}
