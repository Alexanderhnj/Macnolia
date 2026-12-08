import CleanerCore
import Darwin
import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

/// A whole scan against a generated home folder, within a time budget.
@Suite("Scan speed")
struct ScanBenchmarkTests {
    /// `count` folders of `files` empty-ish files each under `base`, made with open(2).
    static func fill(_ base: URL, folders: Int, files: Int, bytes: Int = 4096) throws {
        let fm = FileManager.default
        let chunk = [UInt8](repeating: 1, count: bytes)
        for f in 0..<folders {
            let dir = base.appendingPathComponent("d\(f % 10)/p\(f)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for n in 0..<files {
                let fd = open(dir.path + "/f\(n)", O_CREAT | O_WRONLY | O_CLOEXEC, 0o644)
                guard fd >= 0 else { continue }
                _ = chunk.withUnsafeBytes { write(fd, $0.baseAddress, bytes) }
                close(fd)
            }
        }
    }

    @Test func aBusyHomeIsScannedInTime() async throws {
        let home = try FakeHome()
        var apps: [String: String] = [:]
        for i in 0..<120 {
            let id = "com.example.app\(i)"
            apps[id] = "App \(i)"
            try Self.fill(home.home.appendingPathComponent("Library/Caches/\(id)"), folders: 4, files: 100)
        }
        for i in 0..<30 {
            let project = home.home.appendingPathComponent("Developer/project\(i)")
            try home.file(project.appendingPathComponent("package.json"), bytes: 10)
            try Self.fill(project.appendingPathComponent("node_modules"), folders: 5, files: 100)
        }
        try Self.fill(home.home.appendingPathComponent("Library/Logs/Busy"), folders: 3, files: 100)
        try Self.fill(home.home.appendingPathComponent(".npm/_cacache"), folders: 20, files: 100)
        // Everything old enough to be offered.
        let old = FakeHome.old
        for dir in try FileManager.default.subpathsOfDirectory(atPath: home.home.path) {
            try? FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home.home.path + "/" + dir)
        }

        let catalog = try RuleCatalog.bundled()
        let ctx = home.context(apps: apps)
        let clock = ContinuousClock()

        let one = ScanCoordinator(catalog: catalog, context: ctx, measureLimit: 1, sizerThreads: 1)
        var t = clock.now
        let serial = await one.scan()
        let serialTime = clock.now - t

        let cache = SizeCache()
        let many = ScanCoordinator(catalog: catalog, context: ctx, cache: cache)
        t = clock.now
        let cold = await many.scan()
        let coldTime = clock.now - t
        t = clock.now
        let warm = await many.scan()
        let warmTime = clock.now - t

        print("Scan of \(cold.items.count) items: one at a time \(serialTime), at once \(coldTime), again \(warmTime)")
        #expect(cold.items.count == serial.items.count && warm.items.count == cold.items.count)
        #expect(cold.items.map(\.size) == serial.items.map(\.size))
        #expect(cold.items.count >= 150)
        #expect(coldTime < .seconds(3))
        #expect(warmTime < .seconds(1))
    }
}
