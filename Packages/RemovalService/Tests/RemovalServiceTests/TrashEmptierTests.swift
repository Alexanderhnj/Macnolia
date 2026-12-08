import Foundation
import Testing
@testable import RemovalService

@Suite("Emptying the Trash")
struct TrashEmptierTests {
    func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trash-emptier-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Trash"), withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    func write(_ url: URL, _ text: String = "data") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func removesWhatWasListedAndNothingElse() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let trash = root.appendingPathComponent("Trash")
        try write(trash.appendingPathComponent("old.txt"))
        try write(trash.appendingPathComponent("Folder/inner.txt"))
        let keep = root.appendingPathComponent("Documents/keep.txt"); try write(keep)
        let emptier = TrashEmptier(folder: trash, trasher: FolderTrash(folder: trash))

        let listing = emptier.list()
        #expect(listing.readable && listing.entries.map(\.name) == ["Folder", "old.txt"])
        #expect(listing.bytes > 0)
        try write(trash.appendingPathComponent("late.txt"))  // trashed after the confirmation

        let outcome = emptier.empty(listing.entries)
        #expect(outcome.removed.count == 2 && outcome.failed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["late.txt"])
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(FileManager.default.fileExists(atPath: trash.path))
    }

    @Test func aLinkInTheTrashGoesButItsTargetStays() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let trash = root.appendingPathComponent("Trash")
        let target = root.appendingPathComponent("Documents"); try write(target.appendingPathComponent("precious.txt"))
        try FileManager.default.createSymbolicLink(at: trash.appendingPathComponent("link"), withDestinationURL: target)
        let emptier = TrashEmptier(folder: trash, trasher: FolderTrash(folder: trash))

        let outcome = emptier.empty(emptier.list().entries)
        #expect(outcome.removed.map(\.name) == ["link"])
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("precious.txt").path))
    }

    @Test func refusesEntriesFromAnywhereElse() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let trash = root.appendingPathComponent("Trash")
        let outside = root.appendingPathComponent("Documents/keep.txt"); try write(outside)
        let nested = trash.appendingPathComponent("Folder/inner.txt"); try write(nested)
        let emptier = TrashEmptier(folder: trash, trasher: FolderTrash(folder: trash))

        let sneaky = [outside, nested, trash, trash.appendingPathComponent("../Documents"), root]
            .map { TrashEmptier.Entry(url: $0, bytes: 1) }
        let outcome = emptier.empty(sneaky)
        #expect(outcome.removed.isEmpty && outcome.failed.count == sneaky.count)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: nested.path))
    }

    @Test func aTrashThatIsALinkIsLeftAlone() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("Documents"); try write(real.appendingPathComponent("precious.txt"))
        let fake = root.appendingPathComponent("FakeTrash")
        try FileManager.default.createSymbolicLink(at: fake, withDestinationURL: real)
        let emptier = TrashEmptier(folder: fake, trasher: FolderTrash(folder: fake))

        #expect(emptier.list() == TrashEmptier.Listing(entries: [], readable: false))
        let outcome = emptier.empty([TrashEmptier.Entry(url: fake.appendingPathComponent("precious.txt"), bytes: 1)])
        #expect(outcome.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("precious.txt").path))
    }

    @Test func stopsWhenAsked() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let trash = root.appendingPathComponent("Trash")
        try write(trash.appendingPathComponent("a.txt")); try write(trash.appendingPathComponent("b.txt"))
        let emptier = TrashEmptier(folder: trash, trasher: FolderTrash(folder: trash))
        let outcome = emptier.empty(emptier.list().entries, shouldStop: { true })
        #expect(outcome.removed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 2)
    }
}
