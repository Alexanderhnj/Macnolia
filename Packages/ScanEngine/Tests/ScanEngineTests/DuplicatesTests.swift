import Foundation
import Testing
@testable import ScanEngine

/// A scratch folder with files of chosen content.
private final class DupFixture {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(_ rel: String, _ data: Data) throws -> String {
        let url = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url.path
    }

    func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
    }

    static func random(_ n: Int, seed: UInt8) -> Data {
        var g = SystemRandomNumberGenerator()
        var d = Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
        d[0] = seed
        return d
    }
}

@Suite("Duplicates")
struct DuplicatesTests {
    let mb = 1_000_000

    @Test func stagesNarrowDownToIdenticalContent() throws {
        let f = try DupFixture()
        let base = DupFixture.random(3 * mb, seed: 1)
        let a = try f.write("Documents/a.bin", base)
        let b = try f.write("Downloads/b.bin", base)
        // Same size, different first bytes: dropped at the edge stage.
        var edge = base; edge[10] ^= 0xFF
        try f.write("x/edge.bin", edge)
        // Same size and same edges, different middle: dropped at the full-hash stage.
        var middle = base; middle[base.count / 2] ^= 0xFF
        try f.write("x/middle.bin", middle)
        // A different size: never hashed.
        try f.write("x/other.bin", DupFixture.random(2 * mb, seed: 2))
        // Below the minimum size: ignored.
        let tiny = DupFixture.random(1000, seed: 3)
        try f.write("x/t1.bin", tiny); try f.write("x/t2.bin", tiny)

        let paths = try FileManager.default.subpathsOfDirectory(atPath: f.root.path).map { f.root.appendingPathComponent($0).path }
        let r = DuplicateFinder.find(paths: paths)
        #expect(r.sameSize == 4)
        #expect(r.sameEdges == 3)
        #expect(r.groups.count == 1)
        let g = try #require(r.groups.first)
        #expect(Set(g.copies.map(\.path)) == [a, b])
        #expect(g.size == Int64(3 * mb))
    }

    @Test func hardLinksAreOneFile() throws {
        let f = try DupFixture()
        let a = try f.write("a.bin", DupFixture.random(2 * mb, seed: 4))
        let link = f.root.appendingPathComponent("link.bin").path
        try FileManager.default.linkItem(atPath: a, toPath: link)
        let r = DuplicateFinder.find(paths: [a, link])
        #expect(r.groups.isEmpty)
        #expect(r.hardLinksSkipped == 1)
    }

    @Test func clonesShareStorageAndFreeLittle() throws {
        let f = try DupFixture()
        let a = try f.write("Documents/a.bin", DupFixture.random(4 * mb, seed: 5))
        let clone = f.root.appendingPathComponent("Downloads/clone.bin").path
        try FileManager.default.createDirectory(atPath: (clone as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try f.run("/bin/cp", ["-c", a, clone])
        let real = try f.write("Downloads/real.bin", try Data(contentsOf: URL(fileURLWithPath: a)))

        let r = DuplicateFinder.find(paths: [a, clone, real])
        let g = try #require(r.groups.first)
        #expect(g.copies.count == 3)
        // The clone shares its blocks, so only the real copy frees its full size.
        let info = try #require(FileInfo.read(clone))
        if info.cloneID != nil, info.privateSize == 0 {
            #expect(g.sharesStorage)
            #expect(g.reclaimable < Int64(4 * mb) + 200_000)
            #expect(g.reclaimable >= Int64(4 * mb) - 200_000)
        }
    }

    @Test func keeperPrefersOrganisedFoldersOverDownloads() {
        let home = "/Users/x"
        let copies = [
            DuplicateCopy(path: "/Users/x/Downloads/report.pdf", size: 10, created: Date(timeIntervalSince1970: 100)),
            DuplicateCopy(path: "/Users/x/Documents/Work/report.pdf", size: 10, created: Date(timeIntervalSince1970: 200)),
        ]
        let g = DuplicateFinder.makeGroup(digest: "d", copies: copies, home: home)
        #expect(g.keeper == "/Users/x/Documents/Work/report.pdf")
        #expect(g.keeperReason.contains("organise"))
        #expect(g.reclaimable == 10)

        let same = [
            DuplicateCopy(path: "/Users/x/Documents/b/copy.mov", size: 10, created: Date(timeIntervalSince1970: 300)),
            DuplicateCopy(path: "/Users/x/Documents/a/clip.mov", size: 10, created: Date(timeIntervalSince1970: 100)),
        ]
        let g2 = DuplicateFinder.makeGroup(digest: "e", copies: same, home: home)
        #expect(g2.keeper == "/Users/x/Documents/a/clip.mov")
        #expect(g2.keeperReason.contains("oldest"))
    }

    @Test func everyCopyOfAGroupCanNeverBeTicked() {
        let g = DuplicateFinder.makeGroup(digest: "d", copies: [
            DuplicateCopy(path: "/a", size: 5), DuplicateCopy(path: "/b", size: 5), DuplicateCopy(path: "/c", size: 5),
        ], home: "/")
        var sel = DuplicateSelection()
        #expect(sel.ticked.isEmpty)
        let okA = sel.toggle("/a", in: g)
        let okB = sel.toggle("/b", in: g)
        let okC = sel.toggle("/c", in: g)
        #expect(okA && okB)
        #expect(!okC)
        #expect(!sel.canTick("/c", in: g))
        #expect(sel.ticked == ["/a", "/b"])
        #expect(sel.freedBytes([g]) == 10)
        // Unticking one frees a slot again.
        sel.toggle("/a", in: g)
        #expect(sel.canTick("/c", in: g))
        // Paths from another group cannot be ticked through this one.
        #expect(!sel.canTick("/elsewhere", in: g))
    }

    @Test func candidatesSkipCloudOnlyPackagesAndToolFolders() {
        let tree = DiskTree(rootPath: "/Users/x")
        let docs = tree.addSynthetic(name: "Documents", parent: 0, kind: .folder, flags: [.directory, .listed])
        _ = tree.addSynthetic(name: "film.mov", parent: docs, kind: .video, size: 50_000_000, files: 1)
        _ = tree.addSynthetic(name: "cloud.mov", parent: docs, kind: .video, size: 0, files: 1, flags: .cloudOnly)
        let nm = tree.addSynthetic(name: "node_modules", parent: docs, kind: .folder, flags: [.directory, .listed])
        _ = tree.addSynthetic(name: "big.wasm", parent: nm, kind: .other, size: 50_000_000, files: 1)
        let app = tree.addSynthetic(name: "Tool.app", parent: docs, kind: .app, flags: [.directory, .package])
        _ = tree.addSynthetic(name: "binary", parent: app, kind: .other, size: 50_000_000, files: 1)
        let lib = tree.addSynthetic(name: "Library", parent: 0, kind: .folder, flags: [.directory, .listed])
        _ = tree.addSynthetic(name: "data.bin", parent: lib, kind: .other, size: 50_000_000, files: 1)

        let repo = tree.addSynthetic(name: "project", parent: docs, kind: .folder, flags: [.directory, .listed])
        let git = tree.addSynthetic(name: ".git", parent: repo, kind: .folder, flags: [.directory, .listed])
        _ = tree.addSynthetic(name: "pack.pack", parent: git, kind: .other, size: 50_000_000, files: 1)
        _ = tree.addSynthetic(name: "asset.png", parent: repo, kind: .image, size: 50_000_000, files: 1)
        let build = tree.addSynthetic(name: "Build", parent: docs, kind: .folder, flags: [.directory, .listed])
        let products = tree.addSynthetic(name: "Products", parent: build, kind: .folder, flags: [.directory, .listed])
        _ = tree.addSynthetic(name: "lib.a", parent: products, kind: .other, size: 50_000_000, files: 1)

        let c = tree.duplicateCandidates(minimumSize: 1_000_000, home: URL(fileURLWithPath: "/Users/x"))
        #expect(c.paths == ["/Users/x/Documents/film.mov"])
        #expect(c.cloudOnly == 1)
    }

    @Test func worktreeCheckoutsAreFoundByTheirGitFile() throws {
        let f = try DupFixture()
        try f.write("wt/.git", Data("gitdir: /elsewhere".utf8))
        let inside = try f.write("wt/assets/a.png", Data())
        let outside = try f.write("docs/a.png", Data())
        var cache: [String: Bool] = [:]
        #expect(DiskTree.isInGitWorkTree(inside, stopAt: f.root.path, cache: &cache))
        #expect(!DiskTree.isInGitWorkTree(outside, stopAt: f.root.path, cache: &cache))
    }

    @Test func cancellingStopsHashing() throws {
        let f = try DupFixture()
        let d = DupFixture.random(2 * mb, seed: 9)
        let paths = try (0..<6).map { try f.write("f\($0).bin", d) }
        let r = DuplicateFinder.find(paths: paths, isCancelled: { true })
        #expect(r.wasCancelled)
        #expect(r.groups.isEmpty)
    }
}
