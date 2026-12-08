import Foundation
import Testing
@testable import RemovalService

@Suite("App update swap")
struct AppSwapTests {
    func make() throws -> (root: URL, installed: URL, staged: URL, trash: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("macnolia-swap-\(UUID().uuidString)")
        let trash = root.appendingPathComponent("Trash")
        let installed = root.appendingPathComponent("Applications/Fixture.app")
        let staged = root.appendingPathComponent("staging/Fixture.app")
        for (app, v) in [(installed, "1.0"), (staged, "1.1")] {
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try Data(v.utf8).write(to: app.appendingPathComponent("Contents/version"))
        }
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return (root, installed, staged, trash)
    }

    func version(_ app: URL) -> String? { try? String(contentsOf: app.appendingPathComponent("Contents/version"), encoding: .utf8) }

    @Test func swapsKeepsTheOldCopyInTheTrashAndPutsItBack() throws {
        let f = try make()
        let trasher = FixtureTrash(folder: f.trash)
        let old = try AppSwap.install(f.staged, replacing: f.installed, trasher: trasher)
        #expect(version(f.installed) == "1.1")
        #expect(version(old) == "1.0")
        #expect(!FileManager.default.fileExists(atPath: f.staged.path))
        try AppSwap.putBack(trashedOld: old, installed: f.installed, trasher: trasher)
        #expect(version(f.installed) == "1.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).count == 1)  // the 1.1 copy, in the Trash
    }

    @Test func refusesAnythingButWholeApps() throws {
        let f = try make()
        let trasher = FixtureTrash(folder: f.trash)
        #expect(throws: AppSwap.Failure.self) {
            try AppSwap.install(f.staged.appendingPathComponent("Contents"), replacing: f.installed, trasher: trasher)
        }
        #expect(throws: AppSwap.Failure.self) {
            try AppSwap.install(f.staged, replacing: f.installed.deletingLastPathComponent(), trasher: trasher)
        }
        #expect(version(f.installed) == "1.0")
    }

    @Test func putsTheOldCopyBackWhenTheNewOneCannotMoveIn() throws {
        let f = try make()
        let trasher = FixtureTrash(folder: f.trash)
        let missing = f.root.appendingPathComponent("staging/Gone.app")
        #expect(throws: AppSwap.Failure.self) { try AppSwap.install(missing, replacing: f.installed, trasher: trasher) }
        #expect(version(f.installed) == "1.0")
    }
}
