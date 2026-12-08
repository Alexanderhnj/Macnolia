import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

@Suite("Tool cleanup commands")
struct ToolCleanupTests {
    @Test func everyCommandBelongsToARuleThatNamesTheSameTool() throws {
        let catalog = try RuleCatalog.bundled()
        for cleanup in ToolCleanup.all {
            let rule = try #require(catalog.rule(id: cleanup.id), "no rule \(cleanup.id)")
            #expect(rule.method.kind == .command)
            // The rule shows the command without the "do not ask" flag; the rest is word for word.
            let shown = rule.method.command ?? ""
            #expect(cleanup.display.replacingOccurrences(of: " -f", with: "") == shown, "\(cleanup.id): \(cleanup.display) vs \(shown)")
        }
    }

    @Test func onlyTheTableRuns() {
        #expect(CommandRunner.isAllowedCleanup(executable: "/opt/homebrew/bin/pnpm", arguments: ["store", "prune"]))
        #expect(CommandRunner.isAllowedCleanup(executable: "/usr/bin/qlmanage", arguments: ["-r", "cache"]))
        #expect(!CommandRunner.isAllowedCleanup(executable: "/opt/homebrew/bin/pnpm", arguments: ["store", "prune", "--force"]))
        #expect(!CommandRunner.isAllowedCleanup(executable: "/usr/local/bin/docker", arguments: ["system", "prune", "-a", "-f"]))
        #expect(!CommandRunner.isAllowedCleanup(executable: "/usr/local/bin/docker", arguments: ["volume", "prune", "-f"]))
        #expect(!CommandRunner.isAllowedCleanup(executable: "/bin/rm", arguments: ["-rf", "/tmp/x"]))
        #expect(!CommandRunner.isAllowedCleanup(executable: "/bin/sh", arguments: ["-c", "pnpm store prune"]))
        // A maintenance command only from its own absolute path.
        #expect(!CommandRunner.isAllowedCleanup(executable: "/tmp/qlmanage", arguments: ["-r", "cache"]))
    }

    @Test func commandsNeverTakePathsOrPlaceholders() {
        for cleanup in ToolCleanup.all {
            #expect(!cleanup.arguments.contains { $0.contains("/") || $0.contains("<") || $0.contains("~") || $0.contains("$") })
        }
        for task in MaintenanceTask.all {
            #expect((task.command == nil) != (task.adminScript == nil), "\(task.id) runs exactly one way")
            if let script = task.adminScript {
                #expect(!script.contains("rm ") && !script.contains("$") && !script.contains("`") && !script.contains("\""))
            }
        }
    }

    @Test func toolsAreFoundOnlyInKnownFolders() {
        let home = URL(fileURLWithPath: "/Users/tester")
        let pnpm = ToolCleanup.forRule("pnpm.store")!
        #expect(pnpm.locate(home: home) { $0 == "/Users/tester/Library/pnpm/pnpm" } == "/Users/tester/Library/pnpm/pnpm")
        #expect(pnpm.locate(home: home) { $0 == "/Users/tester/project/node_modules/.bin/pnpm" } == nil)
    }

    @Test func scheduleIsDueOnlyWhenOnAndTheIntervalPassed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!CleanSchedule.off.isDue(last: nil, now: now))
        #expect(CleanSchedule.weekly.isDue(last: nil, now: now))
        #expect(!CleanSchedule.weekly.isDue(last: now.addingTimeInterval(-6 * 86_400), now: now))
        #expect(CleanSchedule.weekly.isDue(last: now.addingTimeInterval(-7 * 86_400), now: now))
        #expect(CleanSchedule.daily.isDue(last: now.addingTimeInterval(3_600), now: now))
    }
}
