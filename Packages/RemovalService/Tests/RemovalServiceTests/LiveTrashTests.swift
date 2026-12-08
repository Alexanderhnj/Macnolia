import CleanerCore
import Foundation
import Testing
@testable import RemovalService

/// The same run as the app's Clean button, on scratch files only, through the real system
/// Trash (SystemTrash) and the real re-check. Off by default because it uses the real Trash:
/// run with MACNOLIA_LIVE_TRASH=1. It only ever touches the files it made.
@Suite("Live Trash", .enabled(if: ProcessInfo.processInfo.environment["MACNOLIA_LIVE_TRASH"] == "1"))
struct LiveTrashTests {
    @Test func splitByTierFreeNowAndPutBackOnTheRealTrash() throws {
        let f = try Fixture()
        let tag = "macnolia-live-\(UUID().uuidString.prefix(8))"
        try f.folder("Library/Caches/com.example.\(tag).safe", bytes: 3_000_000)
        try f.folder("Library/Caches/com.example.\(tag).yourcall", bytes: 2_000_000)
        try f.folder("Library/Caches/com.example.\(tag).putback", bytes: 1_000_000)
        let items = [
            f.item("system.app-caches", ["Library/Caches/com.example.\(tag).safe"], size: 3_000_000),
            f.item("system.app-caches", ["Library/Caches/com.example.\(tag).yourcall"], size: 2_000_000, tier: .review),
        ]
        let trasher = SystemTrash()

        // 1. Clean: the Safe item is removed for good, the Your call item goes to the real Trash.
        let (plan, _) = try RemovalPlan.build(from: items, catalog: f.catalog, policy: .stageB(catalog: f.catalog), deleteSafe: true)
        #expect(plan.items.filter(\.permanent).count == 1)
        let result = RemovalService.run(plan, checker: f.checker(), trasher: trasher, receipts: f.receipts)
        #expect(!f.exists("Library/Caches/com.example.\(tag).safe"))
        #expect(!f.exists("Library/Caches/com.example.\(tag).yourcall"))
        #expect(result.bytesDeleted > 0)
        var receipt = result.receipt
        let trashPath = try #require(receipt.entries.first { $0.outcome == .trashed }?.trashPath)
        let trashed = URL(fileURLWithPath: trashPath)
        print("LIVE trashed to:", trashed.path)
        #expect(trasher.holds(trashed))
        #expect(FileIdentity.of(trashed) != nil)

        // 2. Free Now: removes that one item from the real Trash, nothing else.
        let freed = RemovalService.deleteTrashed(&receipt, trasher: trasher, receipts: f.receipts)
        print("LIVE freed:", freed.freed, "count:", freed.count, "notes:", freed.notes)
        #expect(freed.count == 1 && freed.notes.isEmpty)
        #expect(FileIdentity.of(trashed) == nil)

        // 3. Put Back still works for a Your call item.
        let back = f.item("system.app-caches", ["Library/Caches/com.example.\(tag).putback"], size: 1_000_000, tier: .review)
        let (plan2, _) = try RemovalPlan.build(from: [back], catalog: f.catalog, policy: .stageB(catalog: f.catalog), deleteSafe: true)
        var receipt2 = RemovalService.run(plan2, checker: f.checker(), trasher: trasher, receipts: f.receipts).receipt
        #expect(!f.exists("Library/Caches/com.example.\(tag).putback"))
        _ = RemovalService.putBack(&receipt2, trasher: trasher, receipts: f.receipts)
        #expect(f.exists("Library/Caches/com.example.\(tag).putback"))
    }
}
