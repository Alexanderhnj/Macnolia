import Foundation
import Testing
@testable import ScanEngine

@Suite("Removed apps")
struct RemovedAppsTests {
    @Test func onlyAppsThatWentAwayCount() {
        let before: RemovedApps.Known = ["com.acme.notes": "Notes Pro", "com.acme.paint": "Paint", "org.tool.cli": "Tool"]
        let now: RemovedApps.Known = ["com.acme.paint": "Paint", "com.new.thing": "Thing"]
        #expect(RemovedApps.removed(previous: before, current: now) == ["com.acme.notes": "Notes Pro", "org.tool.cli": "Tool"])
        #expect(RemovedApps.removed(previous: [:], current: now).isEmpty)
    }

    @Test func anAppOnlyInTheTrashIsNotKnown() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("removed-\(UUID().uuidString)")
        let trashed = dir.appendingPathComponent(".Trash/Notes Pro.app")
        let elsewhere = dir.appendingPathComponent("Applications/Notes Pro.app")
        try FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!RemovedApps.knownOutsideTrash("x", urls: { _ in [trashed] }))
        #expect(!RemovedApps.knownOutsideTrash("x", urls: { _ in [elsewhere] }))  // gone from disk
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        #expect(RemovedApps.knownOutsideTrash("x", urls: { _ in [trashed, elsewhere] }))
    }

    @Test func leftoversAreLimitedToTheRemovedAppsAndUseTheirNames() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("removed-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        for rel in ["Library/Saved Application State/com.acme.notes.savedState",
                    "Library/Saved Application State/com.other.gone.savedState",
                    "Library/Application Support/com.acme.notes"] {
            try fm.createDirectory(at: home.appendingPathComponent(rel), withIntermediateDirectories: true)
        }
        let options = FootprintOptions(home: home, systemLibrary: nil, measureContainers: false)
        let sets = RemovedApps.leftovers(of: ["com.acme.notes": "Notes Pro"], installed: [], options: options, isKnownApp: { _ in false })
        #expect(sets.map(\.bundleID) == ["com.acme.notes"])
        #expect(sets.first?.name == "Notes Pro")
        #expect(sets.first?.files.count == 2)
    }
}
