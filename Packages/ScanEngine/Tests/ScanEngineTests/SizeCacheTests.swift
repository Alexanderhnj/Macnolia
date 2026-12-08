import Foundation
import Testing
@testable import ScanEngine

/// The size cache kept between launches, checked against what FSEvents logged since.
@Suite("Saved size cache")
struct SizeCacheTests {
    @Test func staleEntriesFollowTheirChanges() {
        let entries = ["/h/Library/Caches/a", "/h/Library/Caches/b", "/h/Library/Caches/c", "/h/Other/d"]
        let changes = [FSEventsHistory.Change(path: "/h/Library/Caches/a/x/y", recursive: false),   // inside a
                       FSEventsHistory.Change(path: "/h/Other", recursive: false)]                   // lists d
        #expect(Set(FSEventsHistory.stale(entries, after: changes)) == ["/h/Library/Caches/a", "/h/Other/d"])
        let coalesced = [FSEventsHistory.Change(path: "/h/Library", recursive: true)]
        #expect(Set(FSEventsHistory.stale(entries, after: coalesced)) == ["/h/Library/Caches/a", "/h/Library/Caches/b", "/h/Library/Caches/c"])
        #expect(FSEventsHistory.stale(entries, after: []).isEmpty)
    }

    func makeTree(_ root: URL) throws -> (URL, URL) {
        let fm = FileManager.default
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        for dir in [a, b] {
            try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try Data(count: 200_000).write(to: dir.appendingPathComponent("sub/file.bin"))
        }
        return (a, b)
    }

    @Test func savedSizesComeBackAndChangedOnesAreMeasuredAgain() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macnolia-sizecache-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let tree = root.appendingPathComponent("tree")
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        let (a, b) = try makeTree(tree)
        let file = root.appendingPathComponent("size-cache.json")
        // fseventsd numbers events as it reads them, a moment after the write; let those settle
        // so they are not counted as changes after the first scan (they would only make the
        // cache measure again, never trust an old size).
        try await Task.sleep(for: .seconds(1.5))

        let first = SizeCache(file: file, root: tree)
        await first.prepare()
        _ = await first.size(of: a)
        _ = await first.size(of: b)
        await first.save()
        #expect(fm.fileExists(atPath: file.path))

        // A new launch: nothing changed, so both come from the file, at any age.
        let second = SizeCache(maxAge: 0, file: file, root: tree)
        await second.prepare()
        #expect(await second.lastFullReset == false)
        _ = await second.size(of: a)
        _ = await second.size(of: b)
        let dropped = await second.lastDropped
        #expect(await second.hits == 2, "dropped \(dropped)")
        await second.save()

        // Something deep inside b changes; b's own date does not.
        try Data(count: 500_000).write(to: b.appendingPathComponent("sub/more.bin"))
        try await Task.sleep(for: .seconds(1.5))
        let third = SizeCache(maxAge: 0, file: file, root: tree)
        await third.prepare()
        #expect(await third.lastDropped >= 1)
        let aSize = await third.size(of: a)
        let bSize = await third.size(of: b)
        #expect(await third.hits == 1)  // a only
        #expect(bSize.allocated.bytes > aSize.allocated.bytes + 400_000)
    }

    @Test func anUnknownLogMeansMeasuringEverythingAgain() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macnolia-sizecache-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let tree = root.appendingPathComponent("tree")
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        let (a, _) = try makeTree(tree)
        let file = root.appendingPathComponent("size-cache.json")
        let first = SizeCache(file: file, root: tree)
        await first.prepare()
        _ = await first.size(of: a)
        await first.save()
        // As if the disk's event log had been reset since.
        var saved = try JSONDecoder().decode(SizeCache.Saved.self, from: Data(contentsOf: file))
        saved.logID = "00000000-0000-0000-0000-000000000000"
        try JSONEncoder().encode(saved).write(to: file)

        let second = SizeCache(maxAge: 0, file: file, root: tree)
        await second.prepare()
        #expect(await second.lastFullReset)
        _ = await second.size(of: a)
        #expect(await second.hits == 0)
    }
}
