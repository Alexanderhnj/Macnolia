import CleanerCore
import Foundation
import Testing
@testable import RemovalService

/// Uninstalling takes the app's own folders whole (27 November 2026): its databases, web storage
/// and documents go with it. Credentials and keys still keep a folder, a folder must be named
/// after the app's bundle id, and another app's database is still refused.
@Suite("Uninstall: the app's own data")
struct AppDataTests {
    let id = "com.liuliu.draw-things"

    func run(_ f: Fixture, _ rel: String, owner: String?, scope: ChoiceScope = .appData, running: Set<String> = [],
             permanent: Bool = true) -> RemovalService.RunResult {
        let plan = ChoicePlan.build([ChosenPath(id: rel, title: rel, url: f.url(rel), scope: scope, ownerBundleID: owner)],
                                    sizes: [:], permanent: permanent)
        return RemovalService.run(plan, checker: ChoiceChecker(home: f.home, runningBundleIDs: running, appFolders: []),
                                  trasher: FixtureTrash(folder: f.trash), receipts: f.receipts)
    }

    func deleted(_ r: RemovalService.RunResult) -> Bool { r.results.allSatisfy { if case .deleted = $0.outcome { true } else { false } } }
    func skipReason(_ r: RemovalService.RunResult) -> String? {
        if case .skipped(let why) = r.results.first?.outcome { why } else { nil }
    }

    /// The case from his screenshot: a 14 GB container held back by one app database.
    @Test func theContainerGoesWholeWithItsDatabase() throws {
        let f = try Fixture()
        let c = "Library/Containers/\(id)"
        try f.file(c + "/Data/Documents/Models/untitled-86810.sqlite3", bytes: 4000)
        try f.file(c + "/Data/Library/Application Support/models/sd.ckpt", bytes: 9000)
        try f.file(c + "/Data/Library/WebKit/WebsiteData/IndexedDB/x/IndexedDB.sqlite3", bytes: 100)
        let r = run(f, c, owner: id)
        #expect(deleted(r), "\(r.results)")
        #expect(!f.exists(c))
        #expect(f.exists("Library/Containers"))
    }

    @Test func groupContainerAndOtherPlacesNamedAfterTheIdGo() throws {
        let f = try Fixture()
        for rel in ["Library/Group Containers/group.\(id)", "Library/Application Support/\(id)",
                    "Library/Saved Application State/\(id).savedState", "Library/HTTPStorages/\(id)"] {
            try f.file(rel + "/store.db", bytes: 100)
            #expect(deleted(run(f, rel, owner: id)), "\(rel)")
            #expect(!f.exists(rel))
        }
    }

    @Test func aNonMatchingAppsDatabaseIsStillRefused() throws {
        let f = try Fixture()
        // Named after another app: the scope does not apply, so the database keeps it.
        let other = "Library/Containers/com.example.notes"
        try f.file(other + "/Data/Library/notes.sqlite", bytes: 100)
        let r = run(f, other, owner: id)
        #expect(skipReason(r)?.contains("bundle id") == true)
        #expect(f.exists(other + "/Data/Library/notes.sqlite"))
        // A loose name match in Application Support is not enough either.
        let named = "Library/Application Support/Draw Things"
        try f.file(named + "/library.sqlite3", bytes: 100)
        #expect(skipReason(run(f, named, owner: id)) != nil)
        #expect(f.exists(named + "/library.sqlite3"))
        // Without the app-data scope (Old & Large, Space Map...) a database still keeps a folder.
        let mine = "Library/Containers/\(id)"
        try f.file(mine + "/Data/x.sqlite3", bytes: 100)
        #expect(skipReason(run(f, mine, owner: id, scope: .personal))?.contains("database") == true)
        #expect(f.exists(mine + "/Data/x.sqlite3"))
    }

    /// Credentials inside an uninstalled app's folder are still refused: they stay where they
    /// are (with the folders above them) while the rest of the app's data goes.
    @Test func credentialsInsideAnUninstalledAppAreStillRefused() throws {
        let f = try Fixture()
        let c = "Library/Containers/\(id)"
        for secret in ["Data/.ssh/id_ed25519", "Data/Library/Keychains/login.keychain-db", "Data/vault.kdbx",
                       "Data/certs/server.pem", "Data/.env", "Data/wallet.dat"] {
            try? f.fm.removeItem(at: f.url(c))
            try f.file(c + "/Data/app.sqlite", bytes: 100)
            try f.file(c + "/" + secret, bytes: 10)
            let r = run(f, c, owner: id)
            if case .partly(_, let reason) = r.results.first?.outcome {
                #expect(reason.contains("protected"), "\(secret)")
            } else { Issue.record("\(secret): expected partly, got \(r.results)") }
            #expect(f.exists(c + "/" + secret), "\(secret)")
            #expect(!f.exists(c + "/Data/app.sqlite"), "\(secret)")
        }
    }

    @Test func aRunningAppsDataStays() throws {
        let f = try Fixture()
        let c = "Library/Containers/\(id)"
        try f.file(c + "/Data/a.sqlite", bytes: 100)
        #expect(skipReason(run(f, c, owner: id, running: [id]))?.contains("Quit") == true)
        #expect(f.exists(c))
    }

    @Test func linksInsideAreRemovedAsLinksAndTheirTargetsStay() throws {
        let f = try Fixture()
        let c = "Library/Containers/\(id)"
        try f.file("Downloads/keep.txt", bytes: 100)
        try f.file(c + "/Data/a.sqlite", bytes: 100)
        try f.fm.createSymbolicLink(at: f.url(c + "/Data/Downloads"), withDestinationURL: f.url("Downloads"))
        #expect(deleted(run(f, c, owner: id)))
        #expect(!f.exists(c))
        #expect(f.exists("Downloads/keep.txt"))
    }

    @Test func appleAppsAndOddIdsAreNeverMatched() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(!ChoiceChecker.isAppOwnFolder("/Users/someone/Library/Containers/com.apple.Notes", bundleID: "com.apple.Notes", home: home))
        #expect(!ChoiceChecker.isAppOwnFolder("/Users/someone/Library/Containers/com.x", bundleID: "com.x", home: home))
        #expect(!ChoiceChecker.isAppOwnFolder("/Users/someone/Library/Containers/com.example.app/Data", bundleID: "com.example.app", home: home))
        #expect(!ChoiceChecker.isAppOwnFolder("/Users/someone/Documents/com.example.app", bundleID: "com.example.app", home: home))
        #expect(!ChoiceChecker.isAppOwnFolder("/Users/someone/Library/Preferences/com.example.app.plist", bundleID: "com.example.app", home: home))
        #expect(ChoiceChecker.isAppOwnFolder("/Users/someone/Library/Containers/COM.Example.App", bundleID: "com.example.app", home: home))
        #expect(!ChoiceChecker.isAppOwnFolder("/Users/someone/Library/Containers/com.example.apple", bundleID: "com.example.app", home: home))
    }

    @Test func withMoveToTrashTheContainerGoesToTheTrashWhole() throws {
        let f = try Fixture()
        let c = "Library/Containers/\(id)"
        try f.file(c + "/Data/a.sqlite", bytes: 100)
        let r = run(f, c, owner: id, permanent: false)
        #expect(r.results.allSatisfy { if case .trashed = $0.outcome { true } else { false } })
        #expect(try f.fm.contentsOfDirectory(atPath: f.trash.path).count == 1)
    }
}
