import Darwin
import Foundation
import Testing
@testable import ScanEngine

/// A temporary folder tree for index tests, removed afterwards.
final class FixtureTree {
    let root: URL
    let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("macnolia-index-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? fm.removeItem(at: root) }

    @discardableResult
    func file(_ rel: String, bytes: Int, date: Date? = nil) throws -> URL {
        let url = root.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Random bytes so APFS stores every block (no sparse or compressed shortcuts).
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
        try data.write(to: url)
        if let date { try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        return url
    }

    func folder(_ rel: String) throws {
        try fm.createDirectory(at: root.appendingPathComponent(rel), withIntermediateDirectories: true)
    }

    /// Allocated bytes according to du, which counts hard links once and never follows links.
    func du(_ rel: String = "") throws -> Int64 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk", rel.isEmpty ? root.path : root.appendingPathComponent(rel).path]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Int64(text.split(separator: "\t").first.map(String.init) ?? "0").map { $0 * 1024 } ?? -1
    }
}

@Suite("Disk index")
struct DiskIndexTests {
    @Test func totalsMatchDu() async throws {
        let t = try FixtureTree()
        try t.file("a/one.bin", bytes: 3_000_000)
        try t.file("a/b/two.bin", bytes: 150_000)
        try t.file("a/b/c/three.mov", bytes: 5_500_000)
        for i in 0..<60 { try t.file("small/f\(i).txt", bytes: 1000 + i * 37) }
        try t.file("App.app/Contents/MacOS/App", bytes: 2_200_000)
        try t.folder("empty")
        let (tree, report) = await DiskIndexer.index(root: t.root)
        #expect(tree.totalSize == (try t.du()))
        for rel in ["a", "a/b", "small", "App.app"] {
            let node = try #require(tree.find(path: t.root.path + "/" + rel))
            #expect(tree.node(node)?.size == (try t.du(rel)), "\(rel)")
        }
        #expect(report.files == 64)
        #expect(!report.wasCancelled)
        #expect(report.unreadable.isEmpty)
        let app = try #require(tree.find(path: t.root.path + "/App.app").flatMap { tree.node($0) })
        #expect(app.flags.contains(.package))
    }

    @Test func smallFilesAreFoldedPerFolder() async throws {
        let t = try FixtureTree()
        for i in 0..<40 { try t.file("docs/n\(i).md", bytes: 2000) }
        try t.file("docs/big.pdf", bytes: 2_000_000)
        let (tree, _) = await DiskIndexer.index(root: t.root)
        let docs = try #require(tree.find(path: t.root.path + "/docs"))
        let kids = tree.children(of: docs)
        #expect(kids.count == 2)
        let small = try #require(kids.first { $0.kind == .smallFiles })
        #expect(small.fileCount == 40)
        #expect(small.name == DiskTree.smallFilesName)
        #expect(kids.contains { $0.name == "big.pdf" && $0.kind == .document })
    }

    @Test func hardLinksCountOnce() async throws {
        let t = try FixtureTree()
        let original = try t.file("x/original.bin", bytes: 4_000_000)
        try t.folder("y")
        try t.fm.linkItem(at: original, to: t.root.appendingPathComponent("y/second-name.bin"))
        let (tree, report) = await DiskIndexer.index(root: t.root)
        #expect(tree.totalSize == (try t.du()))
        #expect(report.hardLinkRepeats == 1)
        #expect(report.files == 1)
    }

    @Test func symlinksAreNeverFollowed() async throws {
        let outside = try FixtureTree()
        try outside.file("huge/data.bin", bytes: 6_000_000)
        let t = try FixtureTree()
        try t.file("inside.bin", bytes: 1_500_000)
        try t.fm.createSymbolicLink(at: t.root.appendingPathComponent("link-to-folder"), withDestinationURL: outside.root)
        try t.fm.createSymbolicLink(at: t.root.appendingPathComponent("link-to-file"),
                                    withDestinationURL: outside.root.appendingPathComponent("huge/data.bin"))
        let (tree, report) = await DiskIndexer.index(root: t.root)
        #expect(tree.totalSize == (try t.du()))
        #expect(tree.totalSize < 3_000_000)
        #expect(report.symlinksSkipped == 2)
    }

    /// /System/Volumes holds the other volumes of the system group (Data, Preboot, VM and so on).
    /// Each must be shown as a mount and none entered.
    @Test func mountPointsAreShownButNotEntered() async throws {
        let (tree, report) = await DiskIndexer.index(root: URL(fileURLWithPath: "/System/Volumes"))
        #expect(report.mounts.contains("/System/Volumes/Data"))
        let data = try #require(tree.find(path: "/System/Volumes/Data").flatMap { tree.node($0) })
        #expect(data.kind == .mount)
        #expect(data.flags.contains(.mountPoint))
        #expect(!data.hasChildren)
        #expect(data.size == 0)
        #expect(report.duration < .seconds(5))
    }

    @Test func mountAndCloudRules() {
        let dev: Int32 = 16_777_230
        func outcome(_ e: RawEntry) -> DiskIndexer.Outcome {
            DiskIndexer.outcome(for: e, rootDevice: dev, smallFileLimit: 1 << 20)
        }
        // Another device: a mount, never entered.
        #expect(outcome(RawEntry(name: "DeviceSupport", type: 2, device: dev + 7))
                == .folder(.mount, [.directory, .mountPoint], enter: false))
        // Same device but marked as a mount point or an automount trigger.
        #expect(outcome(RawEntry(name: "net", type: 2, device: dev, mountStatus: 0x2))
                == .folder(.mount, [.directory, .mountPoint], enter: false))
        // iCloud placeholder folder: not entered, so nothing is downloaded.
        #expect(outcome(RawEntry(name: "Old Projects", type: 2, device: dev, flags: Attr.datalessFlag))
                == .folder(.cloudFolder, [.directory, .cloudOnly], enter: false))
        // iCloud placeholder file: zero local bytes, even if the reported allocation is not zero.
        #expect(outcome(RawEntry(name: "Holiday.mov", type: 1, device: dev, flags: Attr.datalessFlag, allocSize: 4096))
                == .file(.video, bytes: 0, small: false, cloudOnly: true))
        // A normal folder and file.
        #expect(outcome(RawEntry(name: "Photos Library.photoslibrary", type: 2, device: dev))
                == .folder(.package, [.directory, .package], enter: true))
        #expect(outcome(RawEntry(name: "a.dmg", type: 1, device: dev, allocSize: 5 << 20))
                == .file(.diskImage, bytes: 5 << 20, small: false, cloudOnly: false))
        #expect(outcome(RawEntry(name: "note.txt", type: 1, device: dev, allocSize: 4096))
                == .file(.other, bytes: 4096, small: true, cloudOnly: false))
        #expect(outcome(RawEntry(name: "link", type: 5, device: dev)) == .symlink)
    }

    @Test func unreadableFoldersAreReported() async throws {
        let t = try FixtureTree()
        try t.file("open/a.bin", bytes: 10_000)
        try t.file("closed/secret.bin", bytes: 10_000)
        let closed = t.root.appendingPathComponent("closed")
        try t.fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        defer { try? t.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        let (tree, report) = await DiskIndexer.index(root: t.root)
        #expect(report.unreadable == [closed.path])
        let node = try #require(tree.find(path: closed.path).flatMap { tree.node($0) })
        #expect(node.flags.contains(.unreadable))
    }

    @Test func consentFoldersAreShownButNotEntered() async throws {
        let t = try FixtureTree()
        try t.file("Library/Mobile Documents/com~apple~CloudDocs/doc.bin", bytes: 3_000_000)
        try t.file("Library/Containers/com.example/Data/big.bin", bytes: 3_000_000)
        try t.file("Library/Caches/cache.bin", bytes: 3_000_000)
        let options = IndexOptions(doNotEnter: IndexOptions.consentFolders(home: t.root))
        let (tree, report) = await DiskIndexer.index(root: t.root, options: options)
        let skipped = Set(report.unreadable)
        #expect(skipped == [t.root.path + "/Library/Mobile Documents", t.root.path + "/Library/Containers"])
        #expect(tree.totalFiles == 1)
        let icloud = try #require(tree.find(path: t.root.path + "/Library/Mobile Documents").flatMap { tree.node($0) })
        #expect(icloud.flags.contains(.unreadable))
        #expect(!icloud.hasChildren)
    }

    @Test func streamsProgressAndCanBeCancelled() async throws {
        let t = try FixtureTree()
        for d in 0..<30 { for f in 0..<20 { try t.file("d\(d)/f\(f).bin", bytes: 600) } }
        // A full run streams progress, then finishes.
        let run = DiskIndexer.start(root: t.root, progressInterval: .milliseconds(5))
        var sawProgress = false
        var report: IndexReport?
        for await e in run.events {
            switch e {
            case .progress: sawProgress = true
            case .finished(let r): report = r
            }
        }
        #expect(sawProgress)
        #expect(report?.files == 600)
        #expect(run.tree.totalFiles == 600)

        // A cancelled run stops and says so. (A big folder that never asks for permission: the
        // home folder can end early on a pending macOS prompt instead.)
        let cancelled = DiskIndexer.start(root: URL(fileURLWithPath: "/System/Library"))
        cancelled.cancel()
        var last: IndexReport?
        for await e in cancelled.events { if case .finished(let r) = e { last = r } }
        #expect(last?.wasCancelled == true)
    }

    /// Two million nodes (the worst case: no small-file folding at all) must stay under 400 MB.
    @Test func memoryStaysBoundedForTwoMillionNodes() {
        let before = physicalFootprint()
        let tree = DiskTree(rootPath: "/Synthetic")
        var folders: [Int32] = []
        for a in 0..<200 {
            let top = tree.addSynthetic(name: "Folder number \(a)", parent: 0, kind: .folder)
            for b in 0..<50 { folders.append(tree.addSynthetic(name: "Subfolder \(a)-\(b)", parent: top, kind: .folder)) }
        }
        var n = tree.count
        var i = 0
        while n < 2_000_000 {
            tree.addSynthetic(name: "IMG_\(100_000 + i)_export.jpeg", parent: folders[i % folders.count], kind: .image,
                              size: 2_500_000, files: 1)
            n += 1
            i += 1
        }
        let after = physicalFootprint()
        #expect(tree.count == 2_000_000)
        #expect(tree.approximateBytes < 400_000_000, "estimate \(tree.approximateBytes / 1_000_000) MB")
        #expect(after - before < 400_000_000, "measured \((after - before) / 1_000_000) MB")
        #expect(tree.totalFiles == i)
        print("memory-test estimate \(tree.approximateBytes / 1_000_000) MB measured \((after - before) / 1_000_000) MB")
    }
}

/// The process's physical footprint, as Activity Monitor shows it.
func physicalFootprint() -> Int64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
}

/// Indexes the real home folder (read-only) when LIVE_INDEX_REPORT names an output file.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_INDEX_REPORT"] != nil))
func liveHomeIndex() async throws {
    let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIVE_INDEX_REPORT"]!)
    let home = FileManager.default.homeDirectoryForCurrentUser
    var options = IndexOptions()
    if let w = ProcessInfo.processInfo.environment["LIVE_INDEX_WORKERS"].flatMap(Int.init) { options.workers = w }
    let before = physicalFootprint()
    let (tree, r) = await DiskIndexer.index(root: home, options: options)
    let after = physicalFootprint()
    let (_, warm) = await DiskIndexer.index(root: home, options: options)
    let volume = VolumeInfo.read(for: home)
    let snaps = await VolumeInfo.localSnapshots()
    let personal = PersonalFiles.collect(from: tree, home: home, minimumSize: 100_000_000)
    func gb(_ b: Int64) -> String { String(format: "%.2f GB", Double(b) / 1e9) }
    var md = "# Live home index\n\n"
    md += "- Workers \(options.workers). First run: \(r.duration), warm run: \(warm.duration)\n"
    md += "- Total \(gb(r.totalBytes)), \(r.files) files, \(r.folders) folders, \(r.nodes) nodes\n"
    md += "- Tree estimate \(r.approximateMemory / 1_000_000) MB, footprint growth \((after - before) / 1_000_000) MB\n"
    md += "- Unreadable folders: \(r.unreadable.count); mounts: \(r.mounts.count); cloud-only files: \(r.cloudOnlyFiles), cloud-only folders: \(r.cloudOnlyFolders); hard-link repeats: \(r.hardLinkRepeats); symlinks skipped: \(r.symlinksSkipped)\n"
    md += "- Old & Large (>= 100 MB): \(personal.files.count) files, \(personal.libraries.count) libraries, \(personal.protectedSkipped) left out as protected\n"
    if let v = volume {
        md += "- Volume \(v.name): total \(gb(v.total)), used \(gb(v.used)), free \(gb(v.available)), purgeable \(gb(v.purgeable))\n"
    }
    md += "- Local snapshots: \(snaps.count)\n\n## Mounts\n" + r.mounts.map { "- \($0)" }.joined(separator: "\n")
    md += "\n\n## Unreadable (first 40)\n" + r.unreadable.prefix(40).map { "- \($0)" }.joined(separator: "\n") + "\n"
    try md.write(to: out, atomically: true, encoding: .utf8)
}
