import CleanerCore
import Darwin
import Foundation
import RuleCatalog
import SafetyGuard
import Synchronization
import Testing
@testable import RemovalService

/// The clean must take what the scan ticked: package checkouts, test certificates and databases
/// inside package caches and build folders belong to the packages, so they do not keep the
/// folder. Personal places, and keys or `.env` files in anything else, still do.
@Suite("Re-check: package caches and build folders")
struct PackageCacheRecheckTests {
    /// Runs one item through the re-check only (nothing moves).
    func verdict(_ f: Fixture, _ ruleID: String, _ rel: String) -> Revalidator.Verdict {
        let item = f.item(ruleID, [rel])
        let (plan, refused) = try! RemovalPlan.build(from: [item], catalog: f.catalog, policy: .stageB(catalog: f.catalog))
        #expect(refused.isEmpty, "\(refused.map(\.reason))")
        guard let planned = plan.items.first, let member = planned.members.first else { return .skip("not planned") }
        let checker = Revalidator(home: f.home, catalog: f.catalog, policy: .stageB(catalog: f.catalog), runningBundleIDs: [],
                                  userCacheDir: f.root.appendingPathComponent("usercache"))
        return checker.check(member, of: planned)
    }

    func isOK(_ v: Revalidator.Verdict) -> Bool { if case .ok = v { true } else { false } }

    @Test func derivedDataWithPackageCheckoutsGoes() throws {
        let f = try Fixture()
        let dd = "Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuv"
        try f.folder(dd + "/Build")
        try f.file(dd + "/SourcePackages/checkouts/swift-nio/.git/config", bytes: 100)
        try f.file(dd + "/SourcePackages/checkouts/swift-nio/.git/objects/pack/p.pack", bytes: 1000)
        try f.file(dd + "/SourcePackages/checkouts/swift-crypto/Tests/test.key", bytes: 100)
        try f.file(dd + "/Index.noindex/DataStore/v5/units.db", bytes: 100)
        let v = verdict(f, "xcode.derived-data", dd)
        #expect(isOK(v), "\(v)")
    }

    @Test func uvCacheWithCertifiGoes() throws {
        let f = try Fixture()
        try f.file(".cache/uv/archive-v0/abc/certifi/cacert.pem", bytes: 1000)
        try f.file(".cache/uv/archive-v0/abc/pkg/.env.example", bytes: 10)
        let v = verdict(f, "uv.cache", ".cache/uv")
        #expect(isOK(v), "\(v)")
    }

    @Test func cargoSourcesAndNpxGo() throws {
        let f = try Fixture()
        try f.file(".cargo/registry/src/index.crates.io-x/ring-0.17/.git/HEAD", bytes: 10)
        try f.file(".cargo/registry/src/index.crates.io-x/rustls-0.23/tests/data/server.key", bytes: 10)
        #expect(isOK(verdict(f, "cargo.registry-cache", ".cargo/registry/src")))
        try f.file(".npm/_npx/1a2b/node_modules/cookies/index.js", bytes: 10)
        try f.file(".npm/_npx/1a2b/node_modules/pkg/credentials.json", bytes: 10)
        #expect(isOK(verdict(f, "npm.cache", ".npm/_npx")))
    }

    @Test func cocoaPodsAndGradleGo() throws {
        let f = try Fixture()
        try f.file("Library/Caches/CocoaPods/Pods/Release/Alamofire/.git/config", bytes: 10)
        #expect(isOK(verdict(f, "cocoapods.cache", "Library/Caches/CocoaPods")))
        try f.file(".gradle/caches/8.10/fileHashes/fileHashes.db", bytes: 10)
        try f.file(".gradle/caches/modules-2/files-2.1/x/keystore.jks", bytes: 10)
        #expect(isOK(verdict(f, "gradle.caches", ".gradle/caches")))
    }

    /// The exception covers only package names: a personal or system place inside still keeps
    /// the whole folder, and counts as a real never-touch hit.
    @Test func personalPlacesInsideStillKeepThePackageFolder() throws {
        let f = try Fixture()
        let top = f.url("Library/Application Support/Google")
        try f.file("Library/Application Support/Google/Chrome/Default/Bookmarks", bytes: 10)
        let rule = Rule(id: "test.pkg", title: "t", owner: "t", group: .packageCaches, tier: .safe, paths: ["~/x/y"],
                        why: "w", recreates: "r", packageContents: true)
        let checker = Revalidator(home: f.home, catalog: f.catalog, policy: .stageA, runningBundleIDs: [])
        let walk = checker.walk(top.path, device: FileIdentity.of(top)!.device, rule: rule)
        #expect(walk.problem?.isGuard == true)
        #expect(walk.problem?.message.contains("Chrome") == true)
    }

    /// In a cache that is not a package cache, a real secret stays where it is (the rest goes).
    @Test func aRealSecretInANonPackageCacheStaysInPlace() throws {
        let f = try Fixture()
        try f.folder("Library/Application Support/Claude/Cache")
        try f.file("Library/Application Support/Claude/Cache/sub/.env", bytes: 10)
        f.settle("Library/Application Support/Claude/Cache")
        let v = verdict(f, "claude.web-caches", "Library/Application Support/Claude/Cache")
        if case .okKeeping(_, let keep, _) = v {
            #expect(keep == ["sub/.env"])
        } else { Issue.record("expected .env kept in place, got \(v)") }

        try f.folder("Library/Caches/com.example.tool")
        try f.file("Library/Caches/com.example.tool/keys/deploy.pem", bytes: 10)
        try f.file("Library/Caches/com.example.tool/repo/.git/HEAD", bytes: 10)
        f.settle("Library/Caches/com.example.tool")
        if case .okKeeping(_, let keep, _) = verdict(f, "system.app-caches", "Library/Caches/com.example.tool") {
            #expect(Set(keep) == ["keys/deploy.pem", "repo/.git"])
        } else { Issue.record("expected the key and the repository kept in place") }
    }

    /// The rules that may hold package files, decided once and on purpose.
    @Test func thePackageRuleListIsExplicit() throws {
        let catalog = try RuleCatalog.bundled()
        let ids = Set(catalog.rules.filter(\.packageContents).map(\.id))
        #expect(ids == ["xcode.derived-data", "xcode.module-cache", "swiftpm.cache", "cocoapods.cache", "npm.cache",
                        "yarn.cache", "bun.cache", "pip.cache", "uv.cache", "poetry.cache", "go.build-cache",
                        "cargo.registry-cache", "gradle.caches", "homebrew.cache", "tools.caches", "caches.tagged",
                        "xcode.test-devices", "xcode.documentation-cache", "projects.idle-output", "projects.build-folders"])
        for rule in catalog.rules where rule.packageContents { #expect(Revalidator.allowsPackageContents(rule), "\(rule.id)") }
    }

    /// Far beyond the old 400,000-entry limit, checked well inside the time budget.
    @Test func aHugeCacheIsCheckedInTime() throws {
        let f = try Fixture()
        let top = f.url("Library/Caches/org.swift.swiftpm")
        let count = ProcessInfo.processInfo.environment["MACNOLIA_BIG"] == "1" ? 1_000_000 : 450_000
        let made = try Self.makeTree(top, files: count)
        let checker = Revalidator(home: f.home, catalog: f.catalog, policy: .stageA, runningBundleIDs: [])
        let rule = try #require(f.catalog.rule(id: "swiftpm.cache"))
        let clock = ContinuousClock()
        let start = clock.now
        let walk = checker.walk(top.path, device: FileIdentity.of(top)!.device, rule: rule)
        let took = clock.now - start
        print("Re-check of \(made) entries took \(took)")
        #expect(walk.problem == nil, "\(walk.problem?.message ?? "")")
        #expect(walk.entries == made)
        #expect(took < .seconds(count > 500_000 ? 8 : 5))
    }

    /// Folders of 500 empty files each, made with plain open(2) calls on several threads.
    static func makeTree(_ top: URL, files: Int) throws -> Int {
        var jobs: [(dir: String, files: Int)] = []
        var planned = 0
        while planned < files {
            let folder = jobs.count
            if folder % 40 == 0 { planned += 1 }  // the p folder
            planned += 1  // the d folder
            let here = min(500, max(0, files - planned))
            jobs.append((top.path + "/p\(folder / 40)/d\(folder)", here))
            planned += here
        }
        let all = jobs
        let made = Mutex(Set(all.map { ($0.dir as NSString).deletingLastPathComponent }).count)
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            guard (try? FileManager.default.createDirectory(atPath: all[i].dir, withIntermediateDirectories: true)) != nil else { return }
            var here = 1
            for n in 0..<all[i].files {
                let fd = open(all[i].dir + "/f\(n)", O_CREAT | O_WRONLY | O_CLOEXEC, 0o644)
                if fd >= 0 { close(fd); here += 1 }
            }
            made.withLock { $0 += here }
        }
        return made.withLock { $0 }
    }
}

/// The check after the scan locks what a clean would refuse and trims what it would only partly take.
@Suite("Re-check right after the scan")
struct PrecheckTests {
    @Test func refusedItemsAreLockedWithTheirReasonAndPartlyOnesTrimmed() async throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.fine")
        try f.folder("Library/Caches/com.example.secret")
        try f.file("Library/Caches/com.example.secret/a/.git/HEAD", bytes: 10)
        f.settle("Library/Caches/com.example.secret")
        try f.folder("Library/Logs/Old")
        try f.folder("Library/Logs/Fresh")
        try f.file("Library/Logs/Fresh/now.log", bytes: 10, date: .now)
        let items = [f.item("system.app-caches", ["Library/Caches/com.example.fine"]),
                     f.item("system.app-caches", ["Library/Caches/com.example.secret"]),
                     f.item("system.user-logs", ["Library/Logs/Old", "Library/Logs/Fresh"], size: 100_000)]
        let policy = StagePolicy.stageB(catalog: f.catalog)
        let outcomes = await Precheck.run(items, catalog: f.catalog, policy: policy, checker: f.checker())
        #expect(outcomes[items[0].id] == .fine)
        // The repository inside stays in place; the rest of the folder counts.
        if case .partly(let members, _) = outcomes[items[1].id] { #expect(members == [0]) } else { Issue.record("expected partly") }
        if case .partly(let members, let bytes) = outcomes[items[2].id] {
            #expect(members == [0])
            #expect(bytes > 0)
        } else { Issue.record("expected partly") }

        let applied = Precheck.apply(outcomes, to: items)
        #expect(applied[0].isSelectable)
        #expect(applied[1].isSelectable)
        #expect(applied[2].members == [f.url("Library/Logs/Old")])
        #expect(applied[2].memberIdentities?.count == 1)
        // Nothing was changed.
        #expect(f.exists("Library/Caches/com.example.secret") && f.exists("Library/Logs/Fresh"))
    }
}
