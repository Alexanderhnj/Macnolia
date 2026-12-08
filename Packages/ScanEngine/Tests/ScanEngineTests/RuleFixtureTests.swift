import CleanerCore
import Darwin
import Foundation
import RuleCatalog
import SafetyGuard
import Testing
@testable import ScanEngine

/// A fake home folder built in a temp directory. Every fixture is written by the test;
/// nothing outside the temp folder is touched.
final class FakeHome {
    let root: URL
    let home: URL
    let userCache: URL
    let fm = FileManager.default
    static let old = Date().addingTimeInterval(-90 * 86_400)

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("macnolia-fixture-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        userCache = root.appendingPathComponent("usercache/C")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: userCache, withIntermediateDirectories: true)
    }

    deinit { try? fm.removeItem(at: root) }

    /// A folder holding one file of `bytes`, dated `date`.
    @discardableResult
    func folder(_ rel: String, bytes: Int = 2_100_000, date: Date = FakeHome.old, base: URL? = nil) throws -> URL {
        let url = (base ?? home).appendingPathComponent(rel)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try file(url.appendingPathComponent("payload.bin"), bytes: bytes, date: date)
        try touch(url, date)
        return url
    }

    @discardableResult
    func file(_ url: URL, bytes: Int = 2_100_000, date: Date = FakeHome.old) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        try touch(url, date)
        return url
    }

    func touch(_ url: URL, _ date: Date) throws {
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    func context(running: [String: String] = [:], apps: [String: String] = [:], git: Bool = false,
                 roots: [String] = ["Developer"]) -> ScanContext {
        ScanContext(home: home, userCacheDir: userCache, runningApps: running, appName: { apps[$0] },
                    projectRoots: roots.map { home.appendingPathComponent($0) },
                    gitPath: git ? "/usr/bin/git" : nil)
    }
}

func scan(_ rules: [Rule], _ ctx: ScanContext) async throws -> ScanSummary {
    await ScanCoordinator(catalog: try RuleCatalog(rules: rules), context: ctx).scan()
}

/// Turns a rule pattern into one concrete path that matches it.
func materialize(_ pattern: String, rule: Rule, version: String = "1.0") -> String? {
    guard !pattern.hasPrefix("/") else { return nil }  // system paths are not faked
    var rel = pattern
    if rel.hasPrefix("~/") { rel.removeFirst(2) }
    if rel.hasPrefix(PathExpander.userCacheToken + "/") { return nil }
    let comps = rel.split(separator: "/")
    let parts = comps.enumerated().map { index, part -> String in
        let s = String(part)
        guard PathExpander.hasGlob(s) else { return s }
        if s == "*" { return index == comps.count - 1 ? "fixture-\(version)" : "fixture" }
        if rule.nameRegex != nil { return s.replacingOccurrences(of: "*", with: "123.abc") }
        return s.replacingOccurrences(of: "*", with: "fixture")
    }
    return parts.joined(separator: "/")
}

@Suite("Rules against fixtures")
struct RuleFixtureTests {
    static let catalog = try! RuleCatalog.bundled()
    /// Path rules with at least one path in the home or user cache folder (system paths
    /// such as /Library/Developer cannot be faked and are covered by the live dry run).
    static let pathRules = catalog.rules.filter { $0.provider == nil && $0.paths.contains { !$0.hasPrefix("/") } }

    /// Every plain path rule finds its own fixture, and it is selectable when nothing blocks it.
    @Test(arguments: pathRules.map(\.id))
    func positive(ruleID: String) async throws {
        let rule = try #require(Self.catalog.rule(id: ruleID))
        let home = try FakeHome()
        var made = 0
        for pattern in rule.paths {
            if let rel = materialize(pattern, rule: rule) {
                try home.folder(rel)
                if rule.keepNewest != nil, let newer = materialize(pattern, rule: rule, version: "2.0"), newer != rel {
                    try home.folder(newer, date: Date().addingTimeInterval(-86_400))
                }
                for marker in rule.conditions.markerFiles {
                    try home.file(home.home.appendingPathComponent(rel).deletingLastPathComponent().appendingPathComponent(marker), bytes: 10)
                }
                made += 1
            } else if pattern.hasPrefix(PathExpander.userCacheToken + "/") {
                let rel = String(pattern.dropFirst(PathExpander.userCacheToken.count + 1)).replacingOccurrences(of: "*", with: "fixture")
                try home.folder(rel, base: home.userCache)
                made += 1
            }
        }
        try #require(made > 0, "rule \(ruleID) has only system paths; it is covered by the live dry run")
        let summary = try await scan([rule], home.context())
        let items = summary.items.filter { $0.ruleID == ruleID }
        #expect(!items.isEmpty, "\(ruleID) found nothing; protected: \(summary.diagnostics.protectedHits)")
        #expect(items.allSatisfy { $0.blocked == nil && $0.isSelectable })
        #expect(items.allSatisfy { $0.size.bytes >= 2_000_000 })
    }

    /// The owner app running blocks the item instead of offering it.
    @Test(arguments: pathRules.filter { !$0.conditions.ownerNotRunning.isEmpty }.map(\.id))
    func blockedWhileOwnerRuns(ruleID: String) async throws {
        let rule = try #require(Self.catalog.rule(id: ruleID))
        let home = try FakeHome()
        for pattern in rule.paths { if let rel = materialize(pattern, rule: rule) { try home.folder(rel) } }
        for marker in rule.conditions.markerFiles {
            for pattern in rule.paths {
                if let rel = materialize(pattern, rule: rule) {
                    try home.file(home.home.appendingPathComponent(rel).deletingLastPathComponent().appendingPathComponent(marker), bytes: 10)
                }
            }
        }
        let running = Dictionary(uniqueKeysWithValues: rule.conditions.ownerNotRunning.map { ($0, "Owner") })
        let summary = try await scan([rule], home.context(running: running))
        let items = summary.items.filter { $0.ruleID == ruleID }
        #expect(items.allSatisfy { $0.blocked == .appRunning("Owner") && !$0.isSelectable })
    }

    /// Names a rule excludes are never found, and recent files wait for the minimum age.
    @Test(arguments: pathRules.filter { !$0.exclude.isEmpty || $0.conditions.minimumAgeDays != nil }.map(\.id))
    func negative(ruleID: String) async throws {
        let rule = try #require(Self.catalog.rule(id: ruleID))
        let home = try FakeHome()
        var excluded: [URL] = []
        for pattern in rule.paths where pattern.hasSuffix("/*") && !pattern.hasPrefix("/") {
            let parent = String(pattern.dropFirst(2).dropLast(2))
            for name in rule.exclude where !PathExpander.hasGlob(name) {
                excluded.append(try home.folder(parent + "/" + name))
            }
        }
        if rule.conditions.minimumAgeDays != nil {
            for pattern in rule.paths { if let rel = materialize(pattern, rule: rule) { try home.folder(rel, date: Date()) } }
        }
        let summary = try await scan([rule], home.context())
        let paths = summary.items.flatMap(\.members).map(\.path)
        for e in excluded { #expect(!paths.contains(e.path), "\(ruleID) found excluded \(e.lastPathComponent)") }
        if rule.conditions.minimumAgeDays != nil {
            #expect(summary.items.allSatisfy { !$0.isSelectable }, "\(ruleID) offered something too new")
        }
    }

    @Test func claudeTempNeedsExactName() async throws {
        let rule = try #require(Self.catalog.rule(id: "leftovers.claude-json-temp"))
        let home = try FakeHome()
        try home.file(home.home.appendingPathComponent(".claude.json.tmp.12345.abcdef"))
        try home.file(home.home.appendingPathComponent(".claude.json.tmp.notes"))
        try home.file(home.home.appendingPathComponent(".claude.json"))
        let summary = try await scan([rule], home.context())
        let names = summary.items.flatMap(\.members).map(\.lastPathComponent)
        #expect(names == [".claude.json.tmp.12345.abcdef"])
        #expect(summary.items.first?.detail == "1 temp file in your home folder")
    }

    @Test func keepNewestLeavesLatestVersion() async throws {
        let rule = try #require(Self.catalog.rule(id: "playwright.browsers"))
        let home = try FakeHome()
        try home.folder("Library/Caches/ms-playwright/chromium-1100", date: Date().addingTimeInterval(-50 * 86_400))
        try home.folder("Library/Caches/ms-playwright/chromium-1140", date: Date().addingTimeInterval(-1 * 86_400))
        let summary = try await scan([rule], home.context())
        let names = summary.items.map(\.url.lastPathComponent)
        #expect(names.contains("chromium-1100"))
        #expect(!names.contains("chromium-1140"))
    }

    // MARK: Providers

    @Test func appCachesOnlyForInstalledApps() async throws {
        let rule = try #require(Self.catalog.rule(id: "system.app-caches"))
        let home = try FakeHome()
        try home.folder("Library/Caches/com.example.notes")
        try home.folder("Library/Caches/com.example.unknown")
        try home.folder("Library/Caches/com.example.busy")
        let ctx = home.context(running: ["com.example.busy": "Busy"],
                               apps: ["com.example.notes": "Notes", "com.example.busy": "Busy"])
        let summary = try await scan([rule], ctx)
        let byName = Dictionary(uniqueKeysWithValues: summary.items.map { ($0.url.lastPathComponent, $0) })
        #expect(byName["com.example.notes"]?.isSelectable == true)
        #expect(byName["com.example.unknown"] == nil)
        #expect(byName["com.example.busy"]?.blocked == .appRunning("Busy"))
    }

    @Test func derivedDataDefaultAndDiscovered() async throws {
        let rule = try #require(Self.catalog.rule(id: "xcode.derived-data"))
        let home = try FakeHome()
        try home.folder("Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwx")
        let custom = try home.folder("Library/Caches/my.build/derived")
        try home.file(custom.appendingPathComponent("info.plist"), bytes: 10)
        try home.folder("Library/Caches/my.build/derived/Build")
        try home.folder("Library/Caches/my.build/derived/Logs")
        let lookalike = try home.folder("Library/Caches/other/derived")  // no layout
        let summary = try await scan([rule], home.context())
        let paths = summary.items.map(\.url.path)
        #expect(summary.items.contains { $0.title == "Build files: App" })
        #expect(paths.contains(custom.path))
        #expect(!paths.contains(lookalike.path))
    }

    @Test func projectBuildsNeedMarkerAndIdleTime() async throws {
        let rule = try #require(Self.catalog.rule(id: "projects.build-folders"))
        let home = try FakeHome()
        try home.file(home.home.appendingPathComponent("Developer/old-site/package.json"), bytes: 10)
        let idle = try home.folder("Developer/old-site/node_modules")
        let noMarker = try home.folder("Developer/loose/node_modules")
        try home.file(home.home.appendingPathComponent("Developer/busy/package.json"), bytes: 10, date: Date())
        let busy = try home.folder("Developer/busy/node_modules")
        let summary = try await scan([rule], home.context())
        let byPath = Dictionary(uniqueKeysWithValues: summary.items.map { ($0.url.path, $0) })
        #expect(byPath[idle.path]?.isSelectable == true)
        #expect(byPath[noMarker.path] == nil)
        if case .activeProject = byPath[busy.path]?.blocked {} else { Issue.record("busy project should be blocked") }
        #expect(byPath.values.allSatisfy { $0.tier == .review })
    }

    /// A week idle is enough, and a package inside a repository is named with the repository.
    @Test func projectBuildsUnlockAfterAWeekAndNameTheRepo() async throws {
        let rule = try #require(Self.catalog.rule(id: "projects.build-folders"))
        let home = try FakeHome()
        let day: TimeInterval = 86_400
        try home.folder("Developer/drag-timer/.git")
        try home.file(home.home.appendingPathComponent("Developer/drag-timer/apps/mac/Package.swift"), bytes: 10,
                      date: Date().addingTimeInterval(-8 * day))
        let week = try home.folder("Developer/drag-timer/apps/mac/.build")
        try home.file(home.home.appendingPathComponent("Developer/fresh/package.json"), bytes: 10,
                      date: Date().addingTimeInterval(-3 * day))
        let fresh = try home.folder("Developer/fresh/node_modules")
        let summary = try await scan([rule], home.context())
        let byPath = Dictionary(uniqueKeysWithValues: summary.items.map { ($0.url.path, $0) })
        #expect(byPath[week.path]?.isSelectable == true, "\(summary.items.map(\.title))")
        #expect(byPath[week.path]?.title == ".build · drag-timer › mac")
        if case .activeProject = byPath[fresh.path]?.blocked {} else { Issue.record("a 3-day-old project stays locked") }
        #expect(byPath[fresh.path]?.title == "node_modules · fresh")
    }

    @Test func worktreesNeedCleanAndPushed() async throws {
        let rule = try #require(Self.catalog.rule(id: "worktrees.agents"))
        let home = try FakeHome()
        let remote = home.root.appendingPathComponent("remote.git")
        try git(["init", "--bare", "-q", remote.path], in: home.root)
        let pushed = home.home.appendingPathComponent(".codex/worktrees/a1/Pushed")
        let unpushed = home.home.appendingPathComponent(".codex/worktrees/b2/Unpushed")
        for dir in [pushed, unpushed] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try git(["init", "-q", "-b", "main"], in: dir)
            try git(["remote", "add", "origin", remote.path], in: dir)
            try home.file(dir.appendingPathComponent("README"), bytes: 2_100_000)
            try git(["add", "."], in: dir)
            try git(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "one"], in: dir)
        }
        try git(["push", "-q", "origin", "main"], in: pushed)
        // The second never pushed its commit.
        let summary = try await scan([rule], home.context(git: true))
        let byName = Dictionary(uniqueKeysWithValues: summary.items.map { ($0.url.lastPathComponent, $0) })
        #expect(byName["Pushed"]?.isSelectable == true, "\(summary.items) \(summary.diagnostics.warnings)")
        if case .unpushedWork = byName["Unpushed"]?.blocked {} else { Issue.record("unpushed worktree must be protected") }
    }

    private func git(_ args: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0, "git \(args.joined(separator: " ")) failed")
    }
}

@Suite("Tool output parsing")
struct ParsingTests {
    @Test func simctlDevices() {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-4":[
          {"udid":"A","name":"Phone A","state":"Booted","isAvailable":true,"dataPath":"/x/A/data","dataPathSize":1000,
           "lastUsedAt":"2026-11-01T10:00:00Z","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"},
          {"udid":"B","name":"Old","state":"Shutdown","isAvailable":false,"dataPath":"/x/B/data","dataPathSize":5000}]}}
        """
        let d = Providers.parseDevices(json)
        #expect(d.map(\.udid) == ["B", "A"])
        #expect(d[1].runtime == "iOS 26.4")
        #expect(d[1].deviceType == "iPhone 17 Pro")
        #expect(d[1].directory.path == "/x/A")
        #expect(d[1].lastUsed != nil)
        #expect(d[0].isAvailable == false)
    }

    @Test func simctlRuntimesSkipsUndeletable() {
        let json = """
        {"X":{"identifier":"X","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-2","build":"23C54",
              "deletable":true,"sizeBytes":8000,"mountPath":"/Library/Developer/CoreSimulator/Volumes/iOS_23C54"},
         "Y":{"identifier":"Y","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-4","deletable":false,"sizeBytes":1}}
        """
        let r = Providers.parseRuntimes(json)
        #expect(r.count == 1)
        #expect(r[0].name == "iOS 26.2")
        #expect(r[0].size == 8000)
    }

    @Test func dockerDF() {
        let out = """
        {"Type":"Images","Reclaimable":"1.5GB (40%)"}
        {"Type":"Build Cache","Reclaimable":"512MB"}
        {"Type":"Local Volumes","Reclaimable":"9GB (100%)"}
        """
        let e = Providers.parseDockerDF(out)
        #expect(e.first { $0.type == "Images" }?.reclaimable == 1_500_000_000)
        #expect(e.first { $0.type == "Build Cache" }?.reclaimable == 512_000_000)
        #expect(Providers.parseDockerSize("0B") == 0)
    }

    @Test func gitStatus() {
        let a = GitState.parseStatus("## main...origin/main [ahead 1]\n M a.swift\n?? b.txt\n")
        #expect(a.branch == "main")
        #expect(a.changed == 2)
        #expect(GitState.parseStatus("## HEAD (no branch)\n").branch == "detached")
        #expect(GitState.parseStatus("## No commits yet on main\n").branch == "main")
    }

    @Test func versionKeys() {
        #expect(Providers.versionKey("chromium-1140") == "chromium")
        #expect(Providers.versionKey("chromium-1100") == Providers.versionKey("chromium-1140"))
        #expect(Providers.versionKey("mac_arm-143.0.7499.192") == "mac_arm")
    }

    @Test func commandAllowlist() {
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/xcrun", arguments: ["simctl", "list", "-j", "devices"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/xcrun", arguments: ["simctl", "runtime", "list", "-j"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/xcrun", arguments: ["simctl", "delete", "unavailable"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/xcrun", arguments: ["simctl", "runtime", "delete", "X"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "-c", "a=b", "status", "--porcelain=v1"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "remote"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "remote", "remove", "origin"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["worktree", "remove", "/r"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["clean", "-fdx"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/local/bin/docker", arguments: ["system", "df", "--format", "x"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/local/bin/docker", arguments: ["system", "prune", "-af"]))
        #expect(!CommandRunner.isAllowed(executable: "/bin/rm", arguments: ["-rf", "/"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/find", arguments: [".", "-delete"]))
    }

    @Test func refusedCommandNeverRuns() async {
        await #expect(throws: CommandError.self) {
            try await CommandRunner().run("/usr/bin/git", ["clean", "-fdx"])
        }
    }
}
