import CleanerCore
import Foundation
import Testing
@testable import RemovalService

/// "Delete right away" (27 November 2026): Your call items and hand-picked items are deleted
/// after the same re-check instead of going to the Trash. Nothing lands in the Trash, the
/// receipt says it cannot be put back, and the rest of the Trash is never touched.
@Suite("Delete right away")
struct DeleteRightAwayTests {
    @Test func yourCallItemsAreDeletedWithTheSetting() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let other = f.trash.appendingPathComponent("someone-elses-file.txt")
        try Data(repeating: 1, count: 100).write(to: other)
        let item = f.item("system.app-caches", ["Library/Caches/com.example.editor"], tier: .review)
        let (plan, refused) = try RemovalPlan.build(from: [item], catalog: f.catalog, policy: .stageB(catalog: f.catalog),
                                                    deleteSafe: true, deleteYourCall: true)
        #expect(refused.isEmpty)
        #expect(plan.items.allSatisfy { $0.permanent })
        let result = RemovalService.run(plan, checker: f.checker(), trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(result.results.allSatisfy { if case .deleted = $0.outcome { true } else { false } })
        #expect(!f.exists("Library/Caches/com.example.editor"))
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path) == ["someone-elses-file.txt"])
        let saved = try #require(f.receipts.all().first)
        #expect(!saved.canPutBack)
        #expect(saved.entries.allSatisfy { $0.outcome == .deleted && $0.note == Receipt.deletedNote })
    }

    @Test func withoutTheSettingYourCallStillGoesToTheTrash() throws {
        let f = try Fixture()
        try f.folder("Library/Caches/com.example.editor")
        let item = f.item("system.app-caches", ["Library/Caches/com.example.editor"], tier: .review)
        let (plan, _) = try RemovalPlan.build(from: [item], catalog: f.catalog, policy: .stageB(catalog: f.catalog), deleteSafe: true)
        #expect(plan.items.allSatisfy { !$0.permanent })
    }

    @Test func handPickedItemsAreDeletedAfterTheSameChecks() throws {
        let f = try Fixture()
        try f.file("Downloads/a.zip", bytes: 1000)
        try f.file("Downloads/keys/id_ed25519", bytes: 10)
        let picked = [ChosenPath(id: "a", title: "a.zip", url: f.url("Downloads/a.zip")),
                      ChosenPath(id: "k", title: "keys", url: f.url("Downloads/keys"))]
        let plan = ChoicePlan.build(picked, sizes: [:], permanent: true)
        #expect(plan.items.allSatisfy { $0.permanent })
        let result = RemovalService.run(plan, checker: ChoiceChecker(home: f.home, runningBundleIDs: [], appFolders: []),
                                        trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(!f.exists("Downloads/a.zip"))
        // A key inside still keeps its folder, deleted or not.
        #expect(f.exists("Downloads/keys/id_ed25519"))
        #expect(result.results.contains { if case .skipped = $0.outcome { $0.id == "k" } else { false } })
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func aChangedHandPickedFileIsNotDeleted() throws {
        let f = try Fixture()
        try f.file("Downloads/a.zip", bytes: 1000)
        let plan = ChoicePlan.build([ChosenPath(id: "a", title: "a.zip", url: f.url("Downloads/a.zip"))], sizes: [:], permanent: true)
        try f.fm.removeItem(at: f.url("Downloads/a.zip"))
        try f.file("Downloads/a.zip", bytes: 1000)
        let result = RemovalService.run(plan, checker: ChoiceChecker(home: f.home, runningBundleIDs: [], appFolders: []),
                                        trasher: FixtureTrash(folder: f.trash), receipts: nil)
        #expect(result.bytesDeleted == 0)
        #expect(f.exists("Downloads/a.zip"))
    }
}
