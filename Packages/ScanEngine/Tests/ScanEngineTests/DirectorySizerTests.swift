import CleanerCore
import Foundation
import Testing
@testable import ScanEngine

@Suite("DirectorySizer")
struct DirectorySizerTests {
    private func makeTree() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macnolia-sizer-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        try Data(count: 100_000).write(to: root.appendingPathComponent("a/one.bin"))
        try Data(count: 50_000).write(to: root.appendingPathComponent("a/b/two.bin"))
        return root
    }

    private func du(_ url: URL) throws -> Int64 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (Int64(out.split(separator: "\t").first ?? "0") ?? 0) * 1024
    }

    @Test func matchesDu() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let r = DirectorySizer().measure(root)
        #expect(r.files == 2)
        #expect(r.folders == 3)
        #expect(r.allocated.bytes == (try du(root)))
        #expect(r.allocated.bytes >= 150_000)
    }

    @Test func hardLinksCountOnce() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = DirectorySizer().measure(root)
        try FileManager.default.linkItem(at: root.appendingPathComponent("a/one.bin"),
                                         to: root.appendingPathComponent("a/b/one-link.bin"))
        let after = DirectorySizer().measure(root)
        #expect(after.allocated == before.allocated)
        #expect(after.files == before.files)
    }

    @Test func doesNotFollowSymlinks() throws {
        let root = try makeTree()
        let outside = try makeTree()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let before = DirectorySizer().measure(root)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        let after = DirectorySizer().measure(root)
        // Only the link itself (tiny) is added, never the 150 KB behind it.
        #expect(after.allocated.bytes - before.allocated.bytes < 16_384)
    }

    @Test func missingFolderIsHarmless() {
        let r = DirectorySizer().measure(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        #expect(r.files == 0)
        #expect(r.allocated == .zero)
    }

    @Test func reportsProgress() async throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let counter = Counter()
        _ = await DirectorySizer(progressEvery: 1).measure(root) { _ in counter.bump() }
        #expect(counter.value >= 2)
    }

    @Test func walkerNeverWrites() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a/one.bin")
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        _ = DirectorySizer().measure(root)
        let after = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(before == after)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

@Suite("DirectorySizer cancellation")
struct DirectorySizerCancellationTests {
    @Test func cancellingTheCallerStopsTheWalk() async {
        // /System is large; a cancelled walk must come back quickly and say so.
        let task = Task { await DirectorySizer(progressEvery: 1).measure(URL(fileURLWithPath: "/System/Library")) }
        try? await Task.sleep(for: .milliseconds(30))
        task.cancel()
        let result = await task.value
        #expect(result.wasCancelled)
    }
}

/// APFS clones share blocks: the size promises what removing the folder gives back.
@Suite("DirectorySizer and clones")
struct DirectorySizerCloneTests {
    func clone(_ from: URL, _ to: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/cp")
        p.arguments = ["-c", from.path, to.path]
        try p.run()
        p.waitUntilExit()
    }

    @Test func aCloneFamilyInsideCountsOnceAndOneWithAMemberOutsideNotAtAll() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macnolia-clone-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        try Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: a.appendingPathComponent("orig"))
        let plain = DirectorySizer().measure(a).allocated.bytes
        #expect(plain >= 2_000_000)
        try clone(a.appendingPathComponent("orig"), a.appendingPathComponent("copy"))
        // Two names, one copy of the data: removing the folder frees it once.
        #expect(DirectorySizer().measure(a).allocated.bytes == plain)
        try clone(a.appendingPathComponent("orig"), b.appendingPathComponent("elsewhere"))
        // A member outside keeps the blocks: removing the folder frees almost nothing.
        #expect(DirectorySizer().measure(a).allocated.bytes < 100_000)
        // Measured from above, the whole family is inside again.
        #expect(DirectorySizer().measure(root).allocated.bytes < plain + 100_000)
    }
}
