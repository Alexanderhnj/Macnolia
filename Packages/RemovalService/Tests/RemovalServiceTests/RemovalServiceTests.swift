import CleanerCore
import Foundation
import RuleCatalog
import SafetyGuard
import Testing
@testable import RemovalService

/// A home folder in a temporary directory and a Trash beside it. Nothing here touches the real
/// home or the real Trash: the trasher used in tests only renames inside the fixture.
final class Fixture: @unchecked Sendable {
    let root: URL
    let home: URL
    let trash: URL
    let fm = FileManager.default
    let catalog: RuleCatalog
    static let old = Date().addingTimeInterval(-60 * 86_400)

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("macnolia-removal-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        trash = root.appendingPathComponent("trash")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        catalog = try RuleCatalog.bundled()
    }

    deinit { try? fm.removeItem(at: root) }

    func url(_ rel: String) -> URL { home.appendingPathComponent(rel) }

    @discardableResult
    func file(_ rel: String, bytes: Int = 50_000, date: Date = Fixture.old) throws -> URL {
        let u = url(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: u)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: u.path)
        return u
    }

    @discardableResult
    func folder(_ rel: String, bytes: Int = 50_000) throws -> URL {
        try file(rel + "/payload.bin", bytes: bytes)
        try fm.setAttributes([.modificationDate: Fixture.old], ofItemAtPath: url(rel).path)
        return url(rel)
    }

    /// Makes every folder in `rel` (and `rel` itself) old, so age rules see only the old files.
    func settle(_ rel: String) {
        let top = url(rel)
        let dirs = (fm.enumerator(at: top, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        for d in dirs + [top] { try? fm.setAttributes([.modificationDate: Fixture.old], ofItemAtPath: d.path) }
    }

    /// What a scan would have produced for these paths, with identities read now.
    func item(_ ruleID: String, _ rels: [String], size: Int64 = 50_000, tier: SafetyTier? = nil) -> ScanItem {
        let urls = rels.map(url)
        let rule = catalog.rule(id: ruleID)
        return ScanItem(url: urls.count == 1 ? urls[0] : home, memberCount: urls.count, members: urls, title: ruleID,
                        size: ByteCount(size), tier: tier ?? rule?.tier ?? .safe, ruleID: ruleID, group: rule?.group ?? .appCaches,
                        owner: "Test", memberIdentities: urls.map(FileIdentity.of))
    }

    func checker(running: Set<String> = []) -> Revalidator {
        Revalidator(home: home, catalog: catalog, policy: .stageA, runningBundleIDs: running,
                    userCacheDir: root.appendingPathComponent("usercache"))
    }

    var receipts: ReceiptStore { ReceiptStore(folder: root.appendingPathComponent("receipts")) }

    func run(_ items: [ScanItem], running: Set<String> = []) throws -> RemovalService.RunResult {
        let (plan, _) = try RemovalPlan.build(from: items, catalog: catalog, policy: .stageA)
        return RemovalService.run(plan, checker: checker(running: running), trasher: FixtureTrash(folder: trash), receipts: receipts)
    }

    func exists(_ rel: String) -> Bool { FileIdentity.of(url(rel)) != nil }
}

/// Renames into the fixture's own trash folder, like the Trash does on one disk.
struct FixtureTrash: Trasher {
    let folder: URL
    func moveToTrash(_ url: URL) throws -> URL? {
        let dest = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }
    func moveBack(from trashed: URL, to original: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: original)
    }
}

@Suite("Cleaning, stage A")
struct RemovalServiceTests {
    @Test func movesTickedSafeItemsToTheTrashAndWritesAReceipt() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        try f.folder("Library/Logs/ExampleApp")
        try f.folder("Library/Logs/OtherApp")
        let result = try f.run([f.item("system.app-caches", ["Library/Caches/com.example.editor"]),
                                f.item("system.user-logs", ["Library/Logs/ExampleApp", "Library/Logs/OtherApp"], size: 100_000)])
        #expect(result.results.allSatisfy { if case .trashed = $0.outcome { true } else { false } })
        #expect(!f.exists("Library/Caches/com.example.editor"))
        #expect(!f.exists("Library/Logs/ExampleApp"))
        #expect(f.exists("Library/Caches"))  // only what was ticked
        #expect(result.bytesMoved > 100_000)
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).count == 3)
        let saved = f.receipts.all()
        #expect(saved.count == 1)
        #expect(saved.first?.trashedCount == 3)
        #expect(saved.first?.entries.allSatisfy { $0.trashPath != nil } == true)
    }

    @Test func stageATakesOnlySafeItemsOnItsList() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        try f.folder(".npm/_cacache")
        try f.folder("Library/pnpm/store")
        try f.folder("Library/Developer/CoreSimulator/Devices/ABC")
        let items = [f.item("system.app-caches", ["Library/Caches/com.example.editor"]),
                     f.item("npm.cache", [".npm/_cacache"]),                                   // Safe, by path since 22 Nov 2026
                     f.item("pnpm.store", ["Library/pnpm/store"]),                             // Safe, but pnpm's own command
                     f.item("simulators.devices", ["Library/Developer/CoreSimulator/Devices/ABC"])]  // Review
        let (plan, refused) = try RemovalPlan.build(from: items, catalog: f.catalog, policy: .stageA)
        #expect(plan.items.map(\.ruleID) == ["system.app-caches", "npm.cache"])
        #expect(Set(refused.map(\.item.ruleID)) == ["pnpm.store", "simulators.devices"])
    }

    /// A Your call item never moves in stage A, even when its rule is on the list and it was
    /// ticked by hand.
    @Test func aTickedYourCallItemStays() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let review = f.item("system.app-caches", ["Library/Caches/com.example.editor"], tier: .review)
        let (plan, refused) = try RemovalPlan.build(from: [review], catalog: f.catalog, policy: .stageA)
        #expect(plan.items.isEmpty)
        #expect(refused.count == 1)
        _ = try f.run([review])
        #expect(f.exists("Library/Caches/com.example.editor"))
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    /// Stage B: a Your call item on a plain-path rule moves when ticked; one a tool's own
    /// command removes, and anything Protected, still stays.
    @Test func stageBTakesTickedYourCallItemsByPathOnly() throws {
        let f = try Fixture()
        let stageB = StagePolicy.stageB(catalog: f.catalog)
        let reviewByPath = f.catalog.rules.first { $0.tier == .review && $0.method.kind == .trash && $0.provider == nil
            && $0.paths.allSatisfy { $0.hasPrefix("~/") && !PathExpander.hasGlob($0) } }
        let rule = try #require(reviewByPath)
        let rel = String(rule.paths[0].dropFirst(2))
        try f.folder(rel)
        let item = f.item(rule.id, [rel])
        #expect(item.tier == .review)
        #expect(stageB.refusal(for: item, rule: rule) == nil)
        #expect(StagePolicy.stageA.refusal(for: item, rule: rule) != nil)
        let (plan, _) = try RemovalPlan.build(from: [item], catalog: f.catalog, policy: stageB)
        let checker = Revalidator(home: f.home, catalog: f.catalog, policy: stageB, runningBundleIDs: [],
                                  userCacheDir: f.root.appendingPathComponent("usercache"))
        var result = RemovalService.run(plan, checker: checker, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(!f.exists(rel), "\(rule.id) at \(rel) did not move: \(result.results.map(\.outcome))")
        var receipt = result.receipt
        _ = RemovalService.putBack(&receipt, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(f.exists(rel))

        try f.folder("Library/pnpm/store")
        #expect(stageB.refusal(for: f.item("pnpm.store", ["Library/pnpm/store"]), rule: f.catalog.rule(id: "pnpm.store")) != nil)
        let personal = f.item(rule.id, [rel], tier: .personal)
        #expect(stageB.refusal(for: personal, rule: rule) != nil)
        result = RemovalService.run(try RemovalPlan.build(from: [f.item("system.app-caches", ["Documents"])], catalog: f.catalog,
                                                          policy: stageB).plan,
                                    checker: checker, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(result.bytesMoved == 0)
    }

    @Test func aPersonalItemStopsTheWholePlan() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let personal = f.item("system.app-caches", ["Documents"], tier: .personal)
        #expect(throws: PlanError.self) {
            _ = try RemovalPlan.build(from: [f.item("system.app-caches", ["Library/Caches/com.example.editor"]), personal],
                                      catalog: f.catalog, policy: .stageA)
        }
    }

    @Test func somethingReplacedSinceTheScanIsLeftAlone() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let item = f.item("system.app-caches", ["Library/Caches/com.example.editor"])
        try f.fm.removeItem(at: f.url("Library/Caches/com.example.editor"))
        try f.file("Library/Caches/com.example.editor/new.bin")  // same path, new folder
        let result = try f.run([item])
        #expect(result.results.first?.outcome == .skipped("Changed since the scan"))
        #expect(f.exists("Library/Caches/com.example.editor/new.bin"))
    }

    @Test func somethingAlreadyGoneIsNotAnError() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let item = f.item("system.app-caches", ["Library/Caches/com.example.editor"])
        try f.fm.removeItem(at: f.url("Library/Caches/com.example.editor"))
        #expect(try f.run([item]).results.first?.outcome == .alreadyGone)
    }

    @Test func aLinkSwappedInIsNeverFollowed() throws {
        let f = try Fixture()
        try f.file("Documents/Taxes/2026.pdf")
        try f.folder("Library/Caches/com.example.editor")
        let item = f.item("system.app-caches", ["Library/Caches/com.example.editor"])
        try f.fm.removeItem(at: f.url("Library/Caches/com.example.editor"))
        try f.fm.createSymbolicLink(at: f.url("Library/Caches/com.example.editor"), withDestinationURL: f.url("Documents"))
        let result = try f.run([item])
        if case .skipped = result.results.first?.outcome {} else { Issue.record("expected a skip, got \(String(describing: result.results.first?.outcome))") }
        #expect(f.exists("Documents/Taxes/2026.pdf"))
        #expect(f.exists("Library/Caches/com.example.editor"))
    }

    @Test func aPathThroughALinkedFolderIsLeftAlone() throws {
        let f = try Fixture()
        try f.folder("Projects/real-cache/cache")
        try f.fm.createSymbolicLink(at: f.url(".swiftpm"), withDestinationURL: f.url("Projects/real-cache"))
        let result = try f.run([f.item("swiftpm.cache", [".swiftpm/cache"])])
        if case .skipped = result.results.first?.outcome {} else { Issue.record("expected a skip") }
        #expect(f.exists("Projects/real-cache/cache/payload.bin"))
    }

    /// One protected thing inside stays where it is, with the folders that lead to it; the rest
    /// goes (27 November 2026, "fewer blocks").
    @Test func oneProtectedThingInsideStaysAndTheRestGoes() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        try f.file("Library/Caches/com.example.editor/keys/credentials.json", bytes: 100)
        try f.file("Library/Caches/com.example.editor/keys/other.bin", bytes: 100)
        try f.file("Library/Caches/com.example.editor/blobs/a.bin", bytes: 100)
        f.settle("Library/Caches/com.example.editor")
        var result = try f.run([f.item("system.app-caches", ["Library/Caches/com.example.editor"])])
        if case .partly(let bytes, let reason) = result.results.first?.outcome {
            #expect(reason.contains("kept credentials.json"))
            #expect(bytes > 0)
        } else { Issue.record("expected partly, got \(String(describing: result.results.first?.outcome))") }
        #expect(f.exists("Library/Caches/com.example.editor/keys/credentials.json"))
        #expect(!f.exists("Library/Caches/com.example.editor/keys/other.bin"))
        #expect(!f.exists("Library/Caches/com.example.editor/blobs"))
        #expect(!f.exists("Library/Caches/com.example.editor/payload.bin"))
        // What went to the Trash comes back.
        let back = RemovalService.putBack(&result.receipt, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(back.restored == 3)
        #expect(f.exists("Library/Caches/com.example.editor/payload.bin") && f.exists("Library/Caches/com.example.editor/keys/other.bin"))
    }

    /// A folder that holds nothing but protected files stays, with a plain reason.
    @Test func onlyProtectedFilesInsideKeepsTheItem() throws {
        let f = try Fixture()
        try f.file("Library/Caches/com.example.only/Cache.db.key", bytes: 100)
        f.settle("Library/Caches/com.example.only")
        let item = f.item("system.app-caches", ["Library/Caches/com.example.only"])
        let result = try f.run([item])
        if case .skipped(let reason) = result.results.first?.outcome {
            #expect(reason.contains("only protected"))
        } else { Issue.record("expected a skip") }
        #expect(f.exists("Library/Caches/com.example.only/Cache.db.key"))
    }

    @Test func aRunningOwnerKeepsItsCache() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let result = try f.run([f.item("system.app-caches", ["Library/Caches/com.example.editor"])], running: ["com.example.editor"])
        if case .skipped(let reason) = result.results.first?.outcome { #expect(reason.hasPrefix("Quit")) } else { Issue.record("expected a skip") }
        #expect(f.exists("Library/Caches/com.example.editor"))
    }

    @Test func aPathTheRuleDoesNotOfferIsLeftAlone() throws {
        let f = try Fixture()
        try f.folder("Library/Logs/DiagnosticReports")       // excluded from system.user-logs
        try f.folder("Library/Application Support/Editor")   // not a cache folder at all
        let result = try f.run([f.item("system.user-logs", ["Library/Logs/DiagnosticReports"]),
                                f.item("system.app-caches", ["Library/Application Support/Editor"])])
        #expect(result.results.allSatisfy { if case .skipped = $0.outcome { true } else { false } })
        #expect(f.exists("Library/Logs/DiagnosticReports/payload.bin"))
        #expect(f.exists("Library/Application Support/Editor/payload.bin"))
    }

    @Test func recentChangesWaitWhenTheRuleAsksForAge() throws {
        let f = try Fixture()
        try f.folder("Library/Logs/DiagnosticReports/Old.ips")
        try f.file("Library/Logs/DiagnosticReports/New.ips", date: .now)
        let result = try f.run([f.item("system.crash-reports", ["Library/Logs/DiagnosticReports/Old.ips", "Library/Logs/DiagnosticReports/New.ips"])])
        if case .partly(_, let reason) = result.results.first?.outcome { #expect(reason.contains("last 14 days")) }
        else { Issue.record("expected partly, got \(String(describing: result.results.first?.outcome))") }
        #expect(f.exists("Library/Logs/DiagnosticReports/New.ips"))
        #expect(!f.exists("Library/Logs/DiagnosticReports/Old.ips"))
    }

    @Test func withoutAScanRecordNothingMoves() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        var item = f.item("system.app-caches", ["Library/Caches/com.example.editor"])
        item.memberIdentities = [nil]
        #expect(try f.run([item]).results.first?.outcome == .skipped("Scan again first: no record of this from the scan"))
        #expect(f.exists("Library/Caches/com.example.editor"))
    }

    /// Exactly two places outside the home folder may be reached, each only by the rule that names
    /// it: the cache folder macOS gives this person, and their own left-over temporary files.
    @Test func outsideTheHomeFolderOnlyNamedPlacesAreReached() throws {
        let f = try Fixture()
        func make(_ rel: String) throws -> URL {
            let url = f.root.appendingPathComponent(rel)
            try f.fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(count: 10_000).write(to: url.appendingPathComponent("a.bin"))
            return url
        }
        func item(_ url: URL, _ rule: String) -> ScanItem {
            ScanItem(url: url, title: rule, size: ByteCount(10_000), tier: .safe, ruleID: rule, group: .xcode, owner: "T",
                     memberIdentities: [FileIdentity.of(url)])
        }
        let modules = try make("usercache/clang/ModuleCache")
        let otherCache = try make("usercache/com.example.app")
        let elsewhere = try make("elsewhere/thing")
        // Let through: the folder the rule names.
        #expect(try f.run([item(modules, "xcode.module-cache")]).bytesMoved > 0)
        #expect(FileIdentity.of(modules) == nil)
        // Refused: anything else there, by any rule, and any other place.
        for (url, rule) in [(otherCache, "xcode.module-cache"), (otherCache, "system.app-caches"), (elsewhere, "xcode.module-cache"),
                            (elsewhere, "system.temp-files"), (otherCache, "system.temp-files")] {
            let outcome = try f.run([item(url, rule)]).results.first?.outcome
            if case .skipped = outcome {} else { Issue.record("\(rule) reached \(url.path): \(String(describing: outcome))") }
            #expect(FileIdentity.of(url) != nil)
        }
        let checker = f.checker()
        let reason = checker.check(PlannedMember(url: elsewhere, identity: FileIdentity.of(elsewhere)),
                                   of: PlannedItem(id: "x", title: "x", ruleID: "system.app-caches", tier: .safe, size: .zero, members: []))
        #expect(reason == .skip("Needs admin rights, and Macnolia never removes with those"))
    }

    @Test func aBigJumpInSizeIsLeftAlone() {
        #expect(Revalidator.sizeJumped(planned: ByteCount(100_000_000), measured: 300_000_000))
        #expect(!Revalidator.sizeJumped(planned: ByteCount(100_000_000), measured: 120_000_000))
        #expect(!Revalidator.sizeJumped(planned: ByteCount(1_000), measured: 90_000_000))
    }

    /// Never-touch hits on the items themselves mean the plan no longer matches the disk.
    @Test func repeatedProtectedHitsStopTheRun() throws {
        let f = try Fixture()
        var items: [ScanItem] = []
        for n in 1...5 {
            try f.folder("Library/Caches/com.example.app\(n).key")
            items.append(f.item("system.app-caches", ["Library/Caches/com.example.app\(n).key"]))
        }
        let result = try f.run(items)
        #expect(result.results.count == 3)
        #expect(result.stoppedEarly != nil)
        #expect(f.receipts.all().first?.entries.contains { $0.outcome == .planned } == false)
    }

    /// A key or a repository inside a cache stays where it is, and it is not a sign the plan is
    /// out of date, so the run goes on.
    @Test func packageNamesInsideDoNotStopTheRun() throws {
        let f = try Fixture()
        var items: [ScanItem] = []
        for n in 1...5 {
            try f.folder("Library/Caches/com.example.app\(n)")
            try f.file("Library/Caches/com.example.app\(n)/id_rsa", bytes: 10)
            f.settle("Library/Caches/com.example.app\(n)")
            items.append(f.item("system.app-caches", ["Library/Caches/com.example.app\(n)"]))
        }
        let result = try f.run(items)
        #expect(result.results.count == 5)
        #expect(result.stoppedEarly == nil)
        #expect(result.results.allSatisfy { if case .partly(_, let r) = $0.outcome { r.contains("id_rsa") } else { false } })
        for n in 1...5 { #expect(f.exists("Library/Caches/com.example.app\(n)/id_rsa")) }
    }

    @Test func putBackRestoresWhatWasMoved() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let before = FileIdentity.of(f.url("Library/Caches/com.example.editor"))
        var receipt = try f.run([f.item("system.app-caches", ["Library/Caches/com.example.editor"])]).receipt
        #expect(!f.exists("Library/Caches/com.example.editor"))
        let back = RemovalService.putBack(&receipt, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(back.restored == 1)
        #expect(FileIdentity.of(f.url("Library/Caches/com.example.editor"))?.isSameFile(as: before!) == true)
        #expect(f.receipts.all().first?.entries.first?.outcome == .putBack)
        // Nothing is put back over something new in its place.
        var again = receipt
        again.entries[0].outcome = .trashed
        #expect(RemovalService.putBack(&again, trasher: FixtureTrash(folder: f.trash), receipts: nil).restored == 0)
    }

    /// A fake home full of protected look-alikes. Every item claims a rule stage A allows, and
    /// every path is one the never-touch list or the rules must refuse. Nothing may move.
    @Test func canaryNothingProtectedOrPersonalEverMoves() throws {
        let f = try Fixture()
        let canaries = [
            "Documents/Report.pages", "Desktop/Notes.txt", "Pictures/Photos Library.photoslibrary/db.sqlite",
            ".ssh/id_ed25519", ".aws/credentials", ".zshrc", ".claude.json", ".gitconfig",
            "Library/Keychains/login.keychain-db", "Library/Mail/V10/msg.emlx", "Library/Messages/chat.db",
            "Library/Mobile Documents/com~apple~CloudDocs/file.txt", "Library/Application Support/Macnolia/Receipts/r.json",
            "Library/Preferences/com.example.plist", "Developer/shop/.env", "Developer/shop/src/index.ts",
            "Library/Caches/com.example.notes/notes.sqlite", "Library/Logs/Claude/conversation.log",
        ]
        for c in canaries { try f.file(c, bytes: 2_000) }
        // Each canary is claimed by an allowed rule, as a bug or a tampered scan might.
        var items = canaries.map { f.item("system.app-caches", [$0]) }
        items += canaries.map { f.item("system.user-logs", [$0]) }
        items += [f.item("system.app-caches", ["Documents"]), f.item("system.app-caches", [""]),
                  f.item("leftovers.claude-json-temp", [".claude.json"]), f.item("xcode.derived-data", ["Developer/shop"])]
        // Fresh runs so the three-refusal stop does not hide later items.
        for item in items { _ = try f.run([item]) }
        for c in canaries { #expect(f.exists(c), "\(c) was moved") }
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }
}
