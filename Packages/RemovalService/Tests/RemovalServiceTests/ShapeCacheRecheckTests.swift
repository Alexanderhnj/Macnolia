import CleanerCore
import Darwin
import Foundation
import RuleCatalog
import Testing
@testable import RemovalService

/// Right before a clean, caches found by their shape are matched again: the same shape, the
/// same app not running, and nothing of the person's taken along.
@Suite("Re-check: caches found by shape")
struct ShapeCacheRecheckTests {
    func verdict(_ f: Fixture, _ ruleID: String, _ rels: [String], owner: String? = nil, running: Set<String> = []) -> [Revalidator.Verdict] {
        var item = f.item(ruleID, rels)
        item.ownerBundleID = owner
        let policy = StagePolicy.stageB(catalog: f.catalog)
        let (plan, refused) = try! RemovalPlan.build(from: [item], catalog: f.catalog, policy: policy)
        #expect(refused.isEmpty, "\(refused.map(\.reason))")
        guard let planned = plan.items.first else { return [] }
        let checker = Revalidator(home: f.home, catalog: f.catalog, policy: policy, runningBundleIDs: running,
                                  userCacheDir: f.root.appendingPathComponent("usercache"))
        return planned.members.map { checker.check($0, of: planned) }
    }

    func ok(_ v: [Revalidator.Verdict]) -> Bool { !v.isEmpty && v.allSatisfy { if case .ok = $0 { true } else { false } } }
    func skipped(_ v: [Revalidator.Verdict], _ text: String) -> Bool {
        !v.isEmpty && v.allSatisfy { if case .skip(let r, _) = $0 { r.contains(text) } else { false } }
    }

    func chromium(_ f: Fixture, _ name: String) throws {
        try f.folder("Library/Application Support/\(name)/Cache")
        try f.folder("Library/Application Support/\(name)/Service Worker/CacheStorage")
        try f.folder("Library/Application Support/\(name)/Local Storage")
        try f.file("Library/Application Support/\(name)/Local State", bytes: 10)
        try f.file("Library/Application Support/\(name)/Preferences", bytes: 10)
    }

    @Test func removedAppCaches() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.gone.editor")
        try f.folder("Library/Caches/NotABundle")
        #expect(ok(verdict(f, "system.removed-app-caches", ["Library/Caches/com.gone.editor"], owner: "com.gone.editor")))
        #expect(skipped(verdict(f, "system.removed-app-caches", ["Library/Caches/NotABundle"]), "No longer matches"))
        // Installed again and opened since the scan: it waits.
        #expect(skipped(verdict(f, "system.removed-app-caches", ["Library/Caches/com.gone.editor"], owner: "com.gone.editor",
                                running: ["com.gone.editor"]), "Quit"))
    }

    @Test func webCachesKeepTheirShapeAndWaitForTheApp() throws {
        let f = try Fixture()
        try chromium(f, "Chatter")
        let base = "Library/Application Support/Chatter/"
        #expect(ok(verdict(f, "apps.web-caches", [base + "Cache", base + "Service Worker/CacheStorage"], owner: "com.example.chatter")))
        // Anything that is not one of Chromium's cache folders is never taken.
        #expect(!ok(verdict(f, "apps.web-caches", [base + "Local Storage"])))
        // Running, by its bundle id or by Chromium's own lock.
        #expect(skipped(verdict(f, "apps.web-caches", [base + "Cache"], owner: "com.example.chatter", running: ["com.example.chatter"]), "Quit"))
        try FileManager.default.createSymbolicLink(atPath: f.url(base + "SingletonLock").path, withDestinationPath: "mac-\(getpid())")
        #expect(skipped(verdict(f, "apps.web-caches", [base + "Cache"]), "Quit"))
    }

    @Test func webCachesNeedChromiumsLayout() throws {
        let f = try Fixture()
        try f.folder("Library/Application Support/Plain/Cache")
        #expect(skipped(verdict(f, "apps.web-caches", ["Library/Application Support/Plain/Cache"]), "No longer matches"))
    }

    @Test func sandboxCaches() throws {
        let f = try Fixture()
        let caches = "Library/Containers/com.example.box/Data/Library/Caches/"
        try f.folder(caches + "com.example.box")
        try f.folder("Library/Containers/com.apple.weather/Data/Library/Caches/w")
        try f.folder("Library/Containers/com.example.box/Data/Documents")
        #expect(ok(verdict(f, "apps.sandbox-caches", [caches + "com.example.box"], owner: "com.example.box")))
        #expect(skipped(verdict(f, "apps.sandbox-caches", ["Library/Containers/com.apple.weather/Data/Library/Caches/w"]), "No longer matches"))
        #expect(skipped(verdict(f, "apps.sandbox-caches", ["Library/Containers/com.example.box/Data/Documents"]), "No longer matches"))
        // The cache a sandboxed app keeps through the system (a database file inside) is cache:
        // only inside the container's own Library/Caches (27 November 2026).
        try f.file(caches + "com.example.box/Cache.db", bytes: 10)
        f.settle(caches + "com.example.box")
        #expect(ok(verdict(f, "apps.sandbox-caches", [caches + "com.example.box"])))
        // A database elsewhere in the same container, with the app installed, is still refused.
        try f.file("Library/Containers/com.example.box/Data/Library/Application Support/store.sqlite", bytes: 10)
        #expect(!ok(verdict(f, "apps.sandbox-caches", ["Library/Containers/com.example.box/Data/Library/Application Support"])))
    }

    @Test func yourCallCaches() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/node-gyp")
        try f.folder("Library/Caches/CloudKit")
        try chromium(f, "Stranger")
        #expect(ok(verdict(f, "apps.caches-your-call", ["Library/Caches/node-gyp"])))
        #expect(ok(verdict(f, "apps.caches-your-call", ["Library/Application Support/Stranger/Cache"])))
        #expect(skipped(verdict(f, "apps.caches-your-call", ["Library/Caches/CloudKit"]), "Not offered"))
        #expect(!ok(verdict(f, "apps.caches-your-call", ["Library/Application Support/Stranger/Local Storage"])))
    }

    @Test func slowCachesAreNeverTakenAsSafe() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.spotify.client")
        #expect(skipped(verdict(f, "system.app-caches", ["Library/Caches/com.spotify.client"]), "No longer matches"))
    }

    /// Every finder Stage B takes is one the re-check knows how to match again.
    @Test func everyFinderIsKnownToTheRecheck() throws {
        let f = try Fixture()
        let policy = StagePolicy.stageB(catalog: f.catalog)
        let checker = f.checker()
        for rule in f.catalog.rules where policy.allowedRuleIDs.contains(rule.id) && !StagePolicy.simctlRuleIDs.contains(rule.id) {
            let reason = checker.ruleMismatch(rule, path: f.home.path + "/nothing/here", homePath: f.home.path)
            #expect(reason != "Not moved by this stage", "\(rule.id) uses a finder the re-check does not know")
        }
    }
}
