import CleanerCore
import Foundation
import SafetyGuard
import Testing
@testable import RemovalService

/// Hand-picked items (Old & Large, Duplicates, Uninstaller, Space Map), end to end on a fixture
/// home and a fixture Trash: plan, re-check, move, receipt, Put Back.
@Suite("Cleaning, hand-picked items")
struct ChoiceTests {
    func run(_ f: Fixture, _ rels: [String], apps: URL? = nil, running: Set<String> = []) -> RemovalService.RunResult {
        let picked = rels.map { ChosenPath(id: $0, title: ($0 as NSString).lastPathComponent, url: f.url($0)) }
        let plan = ChoicePlan.build(picked, sizes: [:])
        let checker = ChoiceChecker(home: f.home, runningBundleIDs: running, appFolders: apps.map { [$0] } ?? [])
        return RemovalService.run(plan, checker: checker, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
    }

    @Test func pickedFilesInOwnFoldersGoToTheTrashAndComeBack() throws {
        let f = try Fixture()
        try f.file("Downloads/big-export.mov", bytes: 300_000)
        try f.file("Movies/old/clip.mp4", bytes: 200_000)
        var result = run(f, ["Downloads/big-export.mov", "Movies/old"])
        #expect(result.results.allSatisfy { if case .trashed = $0.outcome { true } else { false } })
        #expect(!f.exists("Downloads/big-export.mov"))
        #expect(!f.exists("Movies/old"))
        #expect(f.exists("Downloads") && f.exists("Movies"))
        #expect(result.bytesMoved >= 500_000)
        #expect(f.receipts.all().first?.trashedCount == 2)

        let back = RemovalService.putBack(&result.receipt, trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
        #expect(back.restored == 2)
        #expect(f.exists("Downloads/big-export.mov"))
        #expect(f.exists("Movies/old/clip.mp4"))
    }

    @Test func ownFoldersThemselvesAndSensitiveFilesStay() throws {
        let f = try Fixture()
        try f.file("Documents/notes.txt")
        try f.file("Downloads/id_rsa")
        try f.file("Downloads/app.sqlite")
        try f.file(".ssh/config")
        try f.file("Library/Keychains/login.keychain-db")
        let result = run(f, ["Documents", "Downloads/id_rsa", "Downloads/app.sqlite", ".ssh/config", "Library/Keychains/login.keychain-db"])
        #expect(result.results.allSatisfy { if case .skipped = $0.outcome { true } else { false } })
        for rel in ["Documents/notes.txt", "Downloads/id_rsa", "Downloads/app.sqlite", ".ssh/config", "Library/Keychains/login.keychain-db"] {
            #expect(f.exists(rel), "\(rel) must stay: \(result.results.map { "\($0.item.title) \($0.outcome)" })")
        }
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func aFolderHoldingSomethingProtectedStays() throws {
        let f = try Fixture()
        try f.file("Downloads/project/readme.txt")
        try f.file("Downloads/project/.git/HEAD")
        let result = run(f, ["Downloads/project"])
        #expect(f.exists("Downloads/project/.git/HEAD"))
        if case .skipped = result.results.first?.outcome {} else { Issue.record("expected skipped, got \(String(describing: result.results.first?.outcome))") }
    }

    @Test func somethingChangedAfterPickingStays() throws {
        let f = try Fixture()
        try f.file("Downloads/a.zip")
        let plan = ChoicePlan.build([ChosenPath(id: "a", title: "a.zip", url: f.url("Downloads/a.zip"))], sizes: [:])
        try f.fm.removeItem(at: f.url("Downloads/a.zip"))
        try f.file("Downloads/a.zip")  // a new file with the same name
        let result = RemovalService.run(plan, checker: ChoiceChecker(home: f.home, runningBundleIDs: [], appFolders: []),
                                        trasher: FixtureTrash(folder: f.trash), receipts: nil)
        #expect(result.results.first?.outcome == .skipped("Changed since you picked it"))
        #expect(f.exists("Downloads/a.zip"))
    }

    @Test func linksAreLeftAlone() throws {
        let f = try Fixture()
        try f.file("Downloads/real.bin")
        try f.fm.createSymbolicLink(at: f.url("Downloads/link.bin"), withDestinationURL: f.url("Downloads/real.bin"))
        let result = run(f, ["Downloads/link.bin"])
        #expect(result.results.first?.outcome == .skipped("Is a link, so it is left alone"))
        #expect(f.exists("Downloads/real.bin"))
    }

    @Test func appsGoOnlyWholeAndOnlyWhenQuit() throws {
        let f = try Fixture()
        let apps = f.root.appendingPathComponent("Applications")
        for name in ["Editor.app", "Running.app"] {
            let contents = apps.appendingPathComponent(name).appendingPathComponent("Contents")
            try f.fm.createDirectory(at: contents, withIntermediateDirectories: true)
            let id = name == "Editor.app" ? "com.example.editor" : "com.example.running"
            let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        let checker = ChoiceChecker(home: f.home, runningBundleIDs: ["com.example.running"], appFolders: [apps])
        #expect(checker.refusal(for: apps.appendingPathComponent("Editor.app")) == nil)
        #expect(checker.refusal(for: apps.appendingPathComponent("Running.app")) == "Quit the app first")
        #expect(checker.refusal(for: apps.appendingPathComponent("Editor.app/Contents")) == "Only whole apps go from Applications")
        #expect(checker.refusal(for: URL(fileURLWithPath: "/System/Applications/Mail.app")) != nil)
        #expect(checker.refusal(for: URL(fileURLWithPath: "/usr/bin/true")) != nil)
    }
}
