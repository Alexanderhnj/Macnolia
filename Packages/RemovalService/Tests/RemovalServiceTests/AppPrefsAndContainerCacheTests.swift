import CleanerCore
import Foundation
import Testing
@testable import RemovalService

/// The SafetyGuard openings of 27 November 2026, end to end on a fake home.
@Suite("Uninstall: preference files and container caches")
struct AppPrefsAndContainerCacheTests {
    let id = "com.example.paint"

    func run(_ f: Fixture, _ rel: String, owner: String?, running: Set<String> = []) -> RemovalService.RunResult {
        let plan = ChoicePlan.build([ChosenPath(id: rel, title: rel, url: f.url(rel), scope: .appData, ownerBundleID: owner)],
                                    sizes: [:], permanent: true)
        return RemovalService.run(plan, checker: ChoiceChecker(home: f.home, runningBundleIDs: running, appFolders: []),
                                  trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
    }
    func deleted(_ r: RemovalService.RunResult) -> Bool { r.results.allSatisfy { if case .deleted = $0.outcome { true } else { false } } }

    @Test func theAppsOwnPreferenceFilesGo() throws {
        let f = try Fixture()
        for rel in ["Library/Preferences/\(id).plist", "Library/Preferences/\(id).helper.plist",
                    "Library/Preferences/ByHost/\(id).ABCD.plist"] {
            try f.file(rel, bytes: 10)
            #expect(deleted(run(f, rel, owner: id)), "\(rel)")
            #expect(!f.exists(rel))
        }
        #expect(f.exists("Library/Preferences"))
    }

    @Test func anotherAppsOrApplesPlistIsRefused() throws {
        let f = try Fixture()
        for rel in ["Library/Preferences/com.example.painter.plist", "Library/Preferences/com.apple.finder.plist"] {
            try f.file(rel, bytes: 10)
            #expect(!deleted(run(f, rel, owner: id)), "\(rel)")
            #expect(f.exists(rel))
        }
        let apple = "Library/Preferences/com.apple.Safari.plist"
        try f.file(apple, bytes: 10)
        #expect(!deleted(run(f, apple, owner: "com.apple.Safari")))
        #expect(f.exists(apple))
    }

    @Test func aRunningAppsPlistStays() throws {
        let f = try Fixture()
        let rel = "Library/Preferences/\(id).plist"
        try f.file(rel, bytes: 10)
        #expect(!deleted(run(f, rel, owner: id, running: [id])))
        #expect(f.exists(rel))
    }
}
