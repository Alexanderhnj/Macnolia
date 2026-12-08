import CleanerCore
import Foundation
import Testing
@testable import RemovalService

extension FixtureTrash {
    func deletePermanently(_ url: URL) throws { try FileManager.default.removeItem(at: url) }
    func holds(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") }
}

/// Split by tier (21 November 2026): Safe items are removed for good, everything else still goes
/// to the Trash, and "free it now" removes only what a clean moved to the Trash.
@Suite("Removing for good")
struct PermanentRemovalTests {
    private func run(_ f: Fixture, _ items: [ScanItem], deleteSafe: Bool) throws -> RemovalService.RunResult {
        let (plan, _) = try RemovalPlan.build(from: items, catalog: f.catalog, policy: .stageA, deleteSafe: deleteSafe)
        return RemovalService.run(plan, checker: f.checker(), trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
    }

    @Test func aSafeItemIsRemovedForGoodNotTrashed() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let result = try run(f, [f.item("system.app-caches", ["Library/Caches/com.example.editor"])], deleteSafe: true)
        #expect(result.results.allSatisfy { if case .deleted = $0.outcome { true } else { false } })
        #expect(!f.exists("Library/Caches/com.example.editor"))
        #expect(f.exists("Library/Caches"))
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).isEmpty)
        #expect(result.bytesDeleted > 0 && result.bytesDeleted == result.bytesMoved)
        #expect(f.receipts.all().first?.deletedCount == 1)
        #expect(f.receipts.all().first?.canPutBack == false)
    }

    @Test func withoutTheSwitchSafeItemsStillGoToTheTrash() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let result = try run(f, [f.item("system.app-caches", ["Library/Caches/com.example.editor"])], deleteSafe: false)
        #expect(result.results.allSatisfy { if case .trashed = $0.outcome { true } else { false } })
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).count == 1)
    }

    @Test func onlySafeOnBothRuleAndItemIsPermanent() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        try f.folder("Library/Caches/com.example.other")
        let items = [f.item("system.app-caches", ["Library/Caches/com.example.editor"]),
                     f.item("system.app-caches", ["Library/Caches/com.example.other"], tier: .review)]
        let (plan, _) = try RemovalPlan.build(from: items, catalog: f.catalog, policy: .stageB(catalog: f.catalog), deleteSafe: true)
        #expect(plan.items.count == 2)
        #expect(plan.items.filter(\.permanent).count == 1)
        #expect(plan.items.first { $0.tier == .review }?.permanent == false)
    }

    @Test func aChangedSafeItemIsLeftAloneNotDeleted() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let item = f.item("system.app-caches", ["Library/Caches/com.example.editor"])
        // Replaced after the scan: same path, different file.
        try f.fm.removeItem(at: f.url("Library/Caches/com.example.editor"))
        try f.folder("Library/Caches/com.example.editor")
        let result = try run(f, [item], deleteSafe: true)
        #expect(result.bytesDeleted == 0)
        #expect(f.exists("Library/Caches/com.example.editor"))
    }

    @Test func freeItNowRemovesOnlyWhatThisCleanTrashed() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let other = f.trash.appendingPathComponent("someone-elses-file.txt")
        try Data(repeating: 1, count: 100).write(to: other)
        let result = try run(f, [f.item("system.app-caches", ["Library/Caches/com.example.editor"])], deleteSafe: false)
        var receipt = result.receipt
        let freed = RemovalService.deleteTrashed(&receipt, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(freed.count == 1 && freed.freed > 0 && freed.notes.isEmpty)
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path) == ["someone-elses-file.txt"])
        #expect(receipt.entries.allSatisfy { $0.outcome == .deleted && $0.trashPath == nil })
        #expect(f.receipts.all().first?.deletedCount == 1)
    }

    @Test func freeItNowLeavesAReplacedFileInTheTrash() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let result = try run(f, [f.item("system.app-caches", ["Library/Caches/com.example.editor"])], deleteSafe: false)
        var receipt = result.receipt
        let trashed = URL(fileURLWithPath: try #require(receipt.entries.first?.trashPath))
        try f.fm.removeItem(at: trashed)
        try Data(repeating: 2, count: 10).write(to: trashed)
        let freed = RemovalService.deleteTrashed(&receipt, trasher: FixtureTrash(folder: f.trash), receipts: nil)
        #expect(freed.count == 0 && freed.notes.count == 1)
        #expect(FileIdentity.of(trashed) != nil)
        #expect(receipt.entries.first?.outcome == .trashed)
    }

    @Test func freeItNowNeverReachesOutsideTheTrash() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let result = try run(f, [f.item("system.app-caches", ["Library/Caches/com.example.editor"])], deleteSafe: false)
        var receipt = result.receipt
        // Put back by hand, but the receipt still points at the old place: same file, now in the home folder.
        let trashed = URL(fileURLWithPath: try #require(receipt.entries.first?.trashPath))
        let original = f.url("Library/Caches/com.example.editor")
        try f.fm.moveItem(at: trashed, to: original)
        receipt.entries[0].trashPath = original.path
        let freed = RemovalService.deleteTrashed(&receipt, trasher: FixtureTrash(folder: f.trash), receipts: nil)
        #expect(freed.count == 0)
        #expect(f.exists("Library/Caches/com.example.editor"))
    }

    @Test func aTrashWithoutPermanentRemovalRefuses() throws {
        struct OnlyTrash: Trasher {
            func moveToTrash(_ url: URL) throws -> URL? { nil }
            func moveBack(from trashed: URL, to original: URL) throws {}
        }
        #expect(throws: PermanentRemovalUnavailable.self) { try OnlyTrash().deletePermanently(URL(fileURLWithPath: "/tmp/x")) }
        #expect(OnlyTrash().holds(URL(fileURLWithPath: "/tmp/x")) == false)
    }
}

/// 22 November 2026: package caches go by path like any other cache, and Smart Scan's Clean
/// takes simulators, which the app removes through simctl after the path items.
@Suite("Package caches and simulators")
struct ToolCacheAndSimulatorTests {
    @Test func packageCachesAreRemovedForGoodByPath() throws {
        let f = try Fixture()
        for rel in [".npm/_cacache", ".cache/uv", "Library/Caches/Homebrew", "Library/Caches/pip"] { try f.folder(rel) }
        let items = [f.item("npm.cache", [".npm/_cacache"]), f.item("uv.cache", [".cache/uv"]),
                     f.item("homebrew.cache", ["Library/Caches/Homebrew"]), f.item("pip.cache", ["Library/Caches/pip"])]
        let (plan, refused) = try RemovalPlan.build(from: items, catalog: f.catalog, policy: .stageA, deleteSafe: true)
        #expect(refused.isEmpty && plan.items.allSatisfy(\.permanent))
        let result = RemovalService.run(plan, checker: f.checker(), trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(result.results.allSatisfy { if case .deleted = $0.outcome { true } else { false } }, "\(result.results.map(\.outcome))")
        #expect(!f.exists(".npm/_cacache") && !f.exists(".cache/uv") && f.exists(".npm") && f.exists(".cache"))
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func toolsOnlyTheirOwnCommandClearsStayOut() throws {
        let f = try Fixture()
        let stageB = StagePolicy.stageB(catalog: f.catalog)
        for id in ["pnpm.store", "go.module-cache", "docker.images", "models.ollama", "system.trash"] {
            let rule = try #require(f.catalog.rule(id: id))
            #expect(rule.method.kind == .command, "\(id)")
            #expect(!stageB.allowedRuleIDs.contains(id), "\(id)")
        }
    }

    @Test func simulatorsComeLastAreForGoodAndAreNotTouchedByPath() throws {
        let f = try Fixture()
        let udid = "0D2C2A57-41E5-4F43-9C61-3B0D2E7B1A11"
        try f.folder("Library/Caches/com.example.editor")
        try f.folder("Library/Developer/CoreSimulator/Devices/\(udid)")
        var device = f.item("simulators.devices", ["Library/Developer/CoreSimulator/Devices/\(udid)"])
        device.id = "simulators.devices|\(udid)"
        device.memberIdentities = nil  // simctl reads it again itself
        var runtime = f.item("simulators.runtimes", ["Library/Developer/CoreSimulator/Volumes/iOS_99"])
        runtime.id = "simulators.runtimes|\(udid)"
        let cache = f.item("system.app-caches", ["Library/Caches/com.example.editor"])
        let stageB = StagePolicy.stageB(catalog: f.catalog)
        let (plan, refused) = try RemovalPlan.build(from: [runtime, device, cache], catalog: f.catalog, policy: stageB, deleteSafe: true)
        #expect(refused.isEmpty)
        #expect(plan.items.map(\.ruleID) == ["system.app-caches", "simulators.devices", "simulators.runtimes"])
        #expect(plan.simctlItems.count == 2 && plan.simctlItems.allSatisfy { $0.permanent && $0.viaSimctl })

        // The path run leaves them alone; the app records what simctl did.
        let result = RemovalService.run(plan, checker: f.checker(), trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(result.results.map(\.item.ruleID) == ["system.app-caches"])
        #expect(f.exists("Library/Developer/CoreSimulator/Devices/\(udid)"))
        var receipt = result.receipt
        let done = RemovalService.ItemResult(item: plan.simctlItems[0], outcome: .deleted(bytes: 50_000))
        RemovalService.record(&receipt, done, receipts: f.receipts)
        #expect(receipt.entries.first { $0.itemID == device.id }?.outcome == .deleted)
        #expect(receipt.entries.first { $0.itemID == runtime.id }?.outcome == .skipped)  // "Not reached" until simctl runs it
    }

    @Test func aBootedSimulatorIsRefused() throws {
        let f = try Fixture()
        var booted = f.item("simulators.devices", ["Library/Developer/CoreSimulator/Devices/X"])
        booted.blocked = .simulatorBooted
        let (plan, refused) = try RemovalPlan.build(from: [booted], catalog: f.catalog, policy: .stageB(catalog: f.catalog))
        #expect(plan.items.isEmpty && refused.count == 1)
    }
}
