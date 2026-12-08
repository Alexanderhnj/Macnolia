import CleanerCore
import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

/// Runs the real catalog against this Mac (read-only) when LIVE_SCAN_REPORT names an output file.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_SCAN_REPORT"] != nil))
func liveDryRun() async throws {
    let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIVE_SCAN_REPORT"]!)
    let coordinator = ScanCoordinator(catalog: try RuleCatalog.bundled(), context: .live())
    let cold = await coordinator.scan()
    let warm = await coordinator.scan()
    // A relaunch: sizes saved by the first run (to a temp file), checked against FSEvents.
    let saved = FileManager.default.temporaryDirectory.appendingPathComponent("macnolia-live-size-cache-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: saved) }
    let catalog = try RuleCatalog.bundled()
    _ = await ScanCoordinator(catalog: catalog, context: .live(), cache: SizeCache(file: saved)).scan()
    let relaunchCache = SizeCache(file: saved)
    let relaunch = await ScanCoordinator(catalog: catalog, context: .live(), cache: relaunchCache).scan()
    let dropped = await relaunchCache.lastDropped
    var md = MarkdownReport.make(cold, home: coordinator.context.home)
    md += "\n\nCold \(String(format: "%.2f", cold.duration)) s, warm \(String(format: "%.2f", warm.duration)) s, "
        + "relaunch with saved sizes \(String(format: "%.2f", relaunch.duration)) s (\(dropped) sizes measured again), \(cold.items.count) items.\n"
    md += cold.diagnostics.groupDurations.sorted { $0.value > $1.value }
        .map { "\($0.key) \(String(format: "%.2f", $0.value)) s" }.joined(separator: ", ") + "\n"
    md += "Warm: " + warm.diagnostics.groupDurations.sorted { $0.value > $1.value }.prefix(6)
        .map { "\($0.key) \(String(format: "%.2f", $0.value)) s" }.joined(separator: ", ") + "\n"
    try md.write(to: out, atomically: true, encoding: .utf8)
}
