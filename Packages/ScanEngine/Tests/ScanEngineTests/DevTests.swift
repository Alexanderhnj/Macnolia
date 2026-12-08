import CleanerCore
import Darwin
import Foundation
import Testing
@testable import ScanEngine

@Suite("Git state for the Dev modules")
struct GitDetailTests {
    @Test func parsesPorcelainV2() {
        let out = """
        # branch.oid 1234567890abcdef
        # branch.head feature/login
        # branch.upstream origin/feature/login
        # branch.ab +2 -5
        1 .M N... 100644 100644 100644 abc abc App/Login.swift
        ? notes.txt
        ! ignored.log
        """
        let p = GitDetail.parseStatusV2(out)
        #expect(p.branch == "feature/login")
        #expect(p.upstream == "origin/feature/login")
        #expect(p.ahead == 2 && p.behind == 5)
        #expect(p.changed == 2)
    }

    @Test func detachedAndNoUpstream() {
        let p = GitDetail.parseStatusV2("# branch.oid abc\n# branch.head (detached)\n")
        #expect(p.branch == "detached")
        #expect(p.upstream == nil && p.ahead == nil)
        #expect(p.changed == 0)
    }

    @Test func parsesWorktreeList() {
        let out = """
        worktree /Users/a/Developer/hem
        HEAD aaaa
        branch refs/heads/main

        worktree /Users/a/.codex/worktrees/x1/hem
        HEAD bbbb
        detached

        worktree /Users/a/Developer/shop-worktrees/fix-sync
        HEAD cccc
        branch refs/heads/fix-sync
        locked reason here

        worktree /Users/a/old
        HEAD dddd
        branch refs/heads/old
        prunable gitdir file points to non-existent location

        """
        let e = WorktreeEntry.parseList(out)
        #expect(e.count == 4)
        #expect(e[0].isMain && e[0].branch == "main")
        #expect(!e[1].isMain && e[1].isDetached)
        #expect(e[2].branch == "fix-sync" && e[2].isLocked)
        #expect(e[3].isPrunable)
    }

    @Test func readsRepositoryFromGitFile() {
        #expect(WorktreeEntry.repository(fromGitFile: "gitdir: /Users/a/Developer/shop/.git/worktrees/fix-sync\n")?.path
                == "/Users/a/Developer/shop")
        #expect(WorktreeEntry.repository(fromGitFile: "gitdir: /somewhere/else") == nil)
        #expect(WorktreeEntry.repository(fromGitFile: "") == nil)
    }

    @Test func summaryNamesWhatMatters() {
        let g = GitDetail(branch: "fix", changedFiles: 0, unpushedCommits: 0, hasRemote: true, mergedInto: "main")
        #expect(g.summary == "fix · clean · merged into main")
        let u = GitDetail(branch: "wip", changedFiles: 3, unpushedCommits: 2, hasRemote: true)
        #expect(u.summary == "wip · 3 uncommitted · 2 unpushed")
    }
}

@Suite("Worktree safety rules")
struct WorktreePolicyTests {
    func worktree(_ git: GitDetail?, build: Int64 = 500_000_000, locked: Bool = false,
                  lastActivity: Date? = Date().addingTimeInterval(-60 * 86_400)) -> WorktreeInfo {
        let url = URL(fileURLWithPath: "/tmp/wt/feature")
        let folders = build > 0 ? [RegenerableFolder(url: url.appendingPathComponent("node_modules"), kind: .nodeModules,
                                                     size: build, wake: "npm install", downloadEstimate: 0)] : []
        return WorktreeInfo(url: url, repository: URL(fileURLWithPath: "/tmp/repo"), origin: .codex, git: git,
                            lastActivity: lastActivity, totalSize: build + 10_000_000, buildFolders: folders,
                            isLocked: locked, isMissing: false)
    }

    @Test func mergedAndCleanIsOffered() {
        let w = worktree(GitDetail(branch: "f", changedFiles: 0, unpushedCommits: 0, hasRemote: true, mergedInto: "main"))
        #expect(WorktreePolicy.clearBuildData(w).isAllowed)
        #expect(WorktreePolicy.archive(w).isAllowed)
    }

    /// Build data goes however recent the worktree; the whole checkout only once it is idle.
    @Test func removalNeedsIdleTimeButBuildDataDoesNot() {
        let git = GitDetail(branch: "f", changedFiles: 0, unpushedCommits: 0, hasRemote: true, mergedInto: "main")
        let now = Date()
        let recent = worktree(git, lastActivity: now.addingTimeInterval(-3 * 86_400))
        #expect(WorktreePolicy.clearBuildData(recent).isAllowed)
        #expect(WorktreePolicy.archive(recent, idleDays: 30, now: now).reason == "Used 3 days ago")
        #expect(WorktreePolicy.archive(worktree(git, lastActivity: now), now: now).reason == "Used today")
        #expect(WorktreePolicy.archive(worktree(git, lastActivity: nil)).reason == "Last use unknown")
        #expect(WorktreePolicy.archive(worktree(git, lastActivity: now.addingTimeInterval(-31 * 86_400)), idleDays: 30, now: now).isAllowed)
    }

    @Test func ignoredLocalFilesProtectRemoval() {
        var git = GitDetail(branch: "f", changedFiles: 0, unpushedCommits: 0, hasRemote: true, mergedInto: "main",
                            ignoredLocalFiles: 2, ignoredExamples: [".env", "dev.sqlite"])
        #expect(WorktreePolicy.archive(worktree(git)).reason == "2 ignored local files (e.g. .env, dev.sqlite)")
        #expect(WorktreePolicy.clearBuildData(worktree(git)).isAllowed)
        git.ignoredLocalFiles = nil
        #expect(WorktreePolicy.archive(worktree(git)).reason == "Ignored local files could not be checked")
    }

    @Test func pushedAndCleanIsOffered() {
        let w = worktree(GitDetail(branch: "f", upstream: "origin/f", ahead: 0, behind: 0, changedFiles: 0, unpushedCommits: 0, hasRemote: true))
        #expect(WorktreePolicy.archive(w).isAllowed)
    }

    @Test func unpushedWorkIsProtected() {
        let w = worktree(GitDetail(branch: "f", changedFiles: 0, unpushedCommits: 3, hasRemote: true))
        #expect(WorktreePolicy.archive(w).reason == "3 commits only on this Mac")
        #expect(!WorktreePolicy.clearBuildData(w).isAllowed)
    }

    @Test func uncommittedWorkIsProtected() {
        let w = worktree(GitDetail(branch: "f", changedFiles: 1, unpushedCommits: 0, hasRemote: true, mergedInto: "main"))
        #expect(WorktreePolicy.archive(w).reason == "1 uncommitted change")
        #expect(!WorktreePolicy.clearBuildData(w).isAllowed)
    }

    @Test func unknownStateIsProtected() {
        #expect(!WorktreePolicy.archive(worktree(nil)).isAllowed)
        let unchecked = worktree(GitDetail(changedFiles: 0, unpushedCommits: Int.max, hasRemote: true))
        #expect(WorktreePolicy.archive(unchecked).reason == "Commits could not be checked")
    }

    @Test func noRemoteNotMergedIsProtected() {
        let w = worktree(GitDetail(changedFiles: 0, unpushedCommits: 0, hasRemote: false))
        #expect(!WorktreePolicy.archive(w).isAllowed)
    }

    @Test func lockedKeepsTheCheckoutButAllowsBuildData() {
        let w = worktree(GitDetail(changedFiles: 0, unpushedCommits: 0, hasRemote: true, mergedInto: "main"), locked: true)
        #expect(WorktreePolicy.archive(w).reason == "Locked by git")
        #expect(WorktreePolicy.clearBuildData(w).isAllowed)
    }

    @Test func origins() {
        #expect(WorktreeInfo.origin(of: URL(fileURLWithPath: "/u/.codex/worktrees/a1/shop")) == .codex)
        #expect(WorktreeInfo.origin(of: URL(fileURLWithPath: "/u/.codex-workspaces/worktrees/x")) == .codex)
        #expect(WorktreeInfo.origin(of: URL(fileURLWithPath: "/u/Codex projects/Flowbook/.claude/worktrees/x")) == .claude)
        #expect(WorktreeInfo.origin(of: URL(fileURLWithPath: "/u/Developer/shop-worktrees/x")) == .folder)
    }
}

@Suite("Simulators")
struct SimulatorTests {
    static let devices = """
    {"devices":{
      "com.apple.CoreSimulator.SimRuntime.iOS-26-2":[
        {"udid":"A14B4F02-E76F-4D9A-9114-2C7C34B9BCD1","name":"iPhone 17 Pro","state":"Booted","isAvailable":true,
         "dataPath":"/u/Library/Developer/CoreSimulator/Devices/A14B4F02-E76F-4D9A-9114-2C7C34B9BCD1/data","dataPathSize":4000000000,
         "deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro","lastUsedAt":"2026-11-16T10:00:00Z"},
        {"udid":"3B600F6E-F273-4704-B761-0239A2FAF545","name":"iPhone Air","state":"Shutdown","isAvailable":true,
         "dataPath":"/u/Library/Developer/CoreSimulator/Devices/3B600F6E-F273-4704-B761-0239A2FAF545/data","dataPathSize":2000000000,
         "deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-Air","lastUsedAt":"2026-08-01T10:00:00Z"}
      ],
      "com.apple.CoreSimulator.SimRuntime.iOS-26-4":[]
    }}
    """
    static let runtimes = """
    {"R1":{"identifier":"R1","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-2","build":"23C","deletable":true,
           "mountPath":"/Library/Developer/CoreSimulator/Volumes/iOS_23C","sizeBytes":9000000000},
     "R2":{"identifier":"R2","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-4","build":"23E","deletable":true,
           "mountPath":"/Library/Developer/CoreSimulator/Volumes/iOS_23E","sizeBytes":8000000000}}
    """

    @Test func memoryComesFromEachLaunchdSimFamily() {
        let table = ProcessTable(rows: [
            ProcessRow(pid: 100, ppid: 1, name: "launchd_sim", started: 0, footprint: 10_000_000),
            ProcessRow(pid: 101, ppid: 100, name: "SpringBoard", started: 0, footprint: 200_000_000),
            ProcessRow(pid: 102, ppid: 101, name: "MyApp", started: 0, footprint: 300_000_000),
            ProcessRow(pid: 200, ppid: 1, name: "launchd_sim", started: 0, footprint: 5_000_000),
            ProcessRow(pid: 300, ppid: 1, name: "Finder", started: 0, footprint: 900_000_000),
        ])
        let args: [Int32: [String]] = [
            100: ["launchd_sim", "/u/Library/Developer/CoreSimulator/Devices/A14B4F02-E76F-4D9A-9114-2C7C34B9BCD1/data/var/run/launchd_bootstrap.plist"],
            200: ["launchd_sim", "--no-device"],
        ]
        let report = SimulatorReport.make(devicesJSON: Self.devices, runtimesJSON: Self.runtimes, table: table, launchdSimArgs: args)
        let booted = report.devices.first { $0.isBooted }
        #expect(booted?.memory == 510_000_000)
        #expect(report.devices.first { !$0.isBooted }?.memory == 0)
        #expect(report.bootedMemory == 510_000_000)
    }

    @Test func runtimesListTheDevicesThatNeedThem() {
        let report = SimulatorReport.make(devicesJSON: Self.devices, runtimesJSON: Self.runtimes, table: ProcessTable(rows: []), launchdSimArgs: [:])
        let r262 = report.runtimes.first { $0.name == "iOS 26.2" }
        #expect(r262?.dependents == ["iPhone 17 Pro", "iPhone Air"])
        #expect(report.runtimes.first { $0.name == "iOS 26.4" }?.dependents.isEmpty == true)
        #expect(SimulatorPlan.removeRuntime(r262!).breaks.count == 2)
    }

    @Test func plansReportWhatTheyReturn() {
        let report = SimulatorReport.make(devicesJSON: Self.devices, runtimesJSON: Self.runtimes, table: ProcessTable(rows: []), launchdSimArgs: [:])
        let air = report.devices.first { $0.name == "iPhone Air" }!
        #expect(SimulatorPlan.removeDevice(air).disk == 2_000_000_000)
        #expect(SimulatorPlan.erase(air).disk == 2_000_000_000 - SimulatorPlan.emptyDeviceSize)
        #expect(SimulatorPlan.shutDown(air).disk == 0)
        #expect(SimulatorPlan.removeDevice(air).command == "xcrun simctl delete 3B600F6E-F273-4704-B761-0239A2FAF545")
    }

    @Test func onlyShutdownIsAStopCommand() {
        #expect(CommandRunner.isAllowedStop(executable: "/usr/bin/xcrun", arguments: ["simctl", "shutdown", "all"]))
        #expect(CommandRunner.isAllowedStop(executable: "/usr/bin/xcrun", arguments: ["simctl", "shutdown", "A14B4F02-E76F-4D9A-9114-2C7C34B9BCD1"]))
        #expect(!CommandRunner.isAllowedStop(executable: "/usr/bin/xcrun", arguments: ["simctl", "shutdown", "booted; rm -rf"]))
        #expect(!CommandRunner.isAllowedStop(executable: "/usr/bin/xcrun", arguments: ["simctl", "erase", "all"]))
        #expect(!CommandRunner.isAllowedStop(executable: "/usr/bin/xcrun", arguments: ["simctl", "delete", "unavailable"]))
        // Scans can never shut anything down.
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/xcrun", arguments: ["simctl", "shutdown", "all"]))
    }

    @Test func readOnlyGitAllowlist() {
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "worktree", "list", "--porcelain"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "worktree", "remove", "/x"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "worktree", "prune"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "log", "-1", "--format=%ct"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "log", "--output=/tmp/x"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "merge-base", "--is-ancestor", "HEAD", "main"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: ["-C", "/r", "merge-base", "HEAD", "main"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pn"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/sbin/lsof", arguments: ["-p", "1"]))
    }
}

@Suite("Dev processes: orphans with evidence")
struct DevProcessTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func input(_ rows: [ProcessRow], listeners: [Int32: [Int]] = [:], jobs: Set<Int32> = [], open: Set<String> = [],
               cwd: [Int32: String] = [:]) -> DevProcessClassifier.Inputs {
        DevProcessClassifier.Inputs(table: ProcessTable(rows: rows), listeners: listeners, launchdJobs: jobs, openApps: open,
                                    projectRoots: ["/u/Developer"], now: now,
                                    arguments: { _ in ["/usr/local/bin/node", "server.js", "--token", "abc123", "API_KEY=zzz"] },
                                    workingDirectory: { cwd[$0] })
    }

    var hourAgo: TimeInterval { now.timeIntervalSince1970 - 3600 }

    @Test func orphanNeedsEverySign() {
        let orphan = ProcessRow(pid: 50, ppid: 1, name: "node", started: hourAgo, footprint: 300_000_000)
        let result = DevProcessClassifier.classify(input([orphan]))
        #expect(result.count == 1)
        #expect(result[0].kind == .orphan)
        #expect(result[0].evidence.contains("Not a job launchd manages"))
        #expect(result[0].evidence.contains { $0.hasPrefix("Running for 1 h") })
        #expect(result[0].command == "node server.js")
    }

    @Test func notAnOrphanWhenAnySignDisagrees() {
        let withTerminal = ProcessRow(pid: 51, ppid: 1, name: "node", started: hourAgo, hasTerminal: true)
        let young = ProcessRow(pid: 52, ppid: 1, name: "node", started: now.timeIntervalSince1970 - 60)
        let job = ProcessRow(pid: 53, ppid: 1, name: "python3", started: hourAgo)
        let hasParent = ProcessRow(pid: 54, ppid: 900, name: "bun", started: hourAgo)
        let notATool = ProcessRow(pid: 55, ppid: 1, name: "Dropbox", path: "/Applications/Dropbox.app/Contents/MacOS/Dropbox", started: hourAgo)
        let parent = ProcessRow(pid: 900, ppid: 1, name: "zsh", started: hourAgo, hasTerminal: true)
        let result = DevProcessClassifier.classify(input([withTerminal, young, job, hasParent, notATool, parent], jobs: [53]))
        #expect(result.filter { $0.kind == .orphan }.isEmpty)
    }

    @Test func helperOfAnOpenAppIsNeverAnOrphan() {
        let helper = ProcessRow(pid: 60, ppid: 1, name: "node", path: "/Applications/Claude.app/Contents/Resources/node",
                                started: hourAgo)
        let result = DevProcessClassifier.classify(input([helper], open: ["/Applications/Claude.app"]))
        #expect(result.filter { $0.kind == .orphan }.isEmpty)
    }

    @Test func serversShowPortsProjectAndFamilyMemory() {
        let server = ProcessRow(pid: 70, ppid: 900, name: "node", started: hourAgo, footprint: 100_000_000)
        let child = ProcessRow(pid: 71, ppid: 70, name: "esbuild", started: hourAgo, footprint: 50_000_000)
        let shell = ProcessRow(pid: 900, ppid: 1, name: "zsh", started: hourAgo, hasTerminal: true)
        let result = DevProcessClassifier.classify(input([server, child, shell], listeners: [70: [5173, 3000]],
                                                         cwd: [70: "/u/Developer/shop/apps/web"]))
        #expect(result.count == 1)   // the child is counted in its parent
        #expect(result[0].kind == .server)
        #expect(result[0].ports == [3000, 5173])
        #expect(result[0].project == "shop")
        #expect(result[0].memory == 150_000_000)
        #expect(result[0].evidence.first == "Listening on :3000, :5173")
    }

    @Test func longIdle() {
        let idle = ProcessRow(pid: 80, ppid: 900, name: "python3", started: now.timeIntervalSince1970 - 3 * 86_400, cpuSeconds: 4)
        let busy = ProcessRow(pid: 81, ppid: 900, name: "python3", started: now.timeIntervalSince1970 - 3 * 86_400, cpuSeconds: 5000)
        let shell = ProcessRow(pid: 900, ppid: 1, name: "zsh", started: hourAgo, hasTerminal: true)
        let result = DevProcessClassifier.classify(input([idle, busy, shell]))
        #expect(result.map(\.row.pid) == [80])
        #expect(result[0].kind == .idle)
    }

    @Test func parsesLsofAndLaunchctl() {
        let lsof = "p123\nn*:3000\nn127.0.0.1:5173\np456\nn[::1]:8080\n"
        let l = DevProcessClassifier.parseListeners(lsof)
        #expect(l[123] == [3000, 5173])
        #expect(l[456] == [8080])
        let launchctl = "PID\tStatus\tLabel\n412\t0\tcom.apple.x\n-\t0\tcom.example.y\n77\t0\tcom.ollama\n"
        #expect(DevProcessClassifier.parseLaunchctl(launchctl) == [412, 77])
    }

    @Test func commandLinesNeverShowSecrets() {
        let s = CommandSummary.make(["/opt/homebrew/bin/node", "/Users/a/Developer/app/node_modules/.bin/next", "dev", "--token",
                                     "s3cr3t", "PASSWORD=hunter2", "sk-ABCDEFGHIJKLMNOPQRSTUVWX1234", "https://user:pw@host"])
        #expect(s == "node …/.bin/next dev")
        #expect(!s.contains("s3cr3t") && !s.contains("hunter2") && !s.contains("sk-") && !s.contains("pw@"))
    }

    @Test func rewrittenArgvZeroIsFilteredToo() {
        let s = CommandSummary.make(["fake-mcp-server --fake_client_q7Rt2LmNx8Vb4KpW9sZd3Hf --verbose stdio"])
        #expect(s == "fake-mcp-server --verbose stdio")
        #expect(!s.contains("q7Rt2"))
    }

    @Test func procArgsParse() {
        var buf = [UInt8]()
        var argc = Int32(2)
        withUnsafeBytes(of: &argc) { buf += $0 }
        buf += Array("/usr/bin/node".utf8) + [0, 0, 0] + Array("node".utf8) + [0] + Array("a.js".utf8) + [0] + Array("ENV=1".utf8) + [0]
        #expect(ProcessTable.parseProcArgs(buf) == ["node", "a.js"])
    }
}

/// A fake that records signals, for testing quitting without touching a real process.
final class FakeSignaller: ProcessSignalling, @unchecked Sendable {
    var starts: [Int32: TimeInterval]
    var sent: [(Int32, Int32)] = []
    init(_ starts: [Int32: TimeInterval]) { self.starts = starts }
    func startTime(of pid: Int32) -> TimeInterval? { starts[pid] }
    func send(_ signal: Int32, to pid: Int32) -> Bool { sent.append((signal, pid)); return true }
}

@Suite("Quitting processes")
struct StopperTests {
    @Test func termThenKillOnlyTheSameProcess() {
        let fake = FakeSignaller([10: 1000, 11: 5000])
        let stopper = ProcessStopper(signaller: fake)
        let row = ProcessRow(pid: 10, ppid: 1, name: "node", started: 1000)
        #expect(stopper.quit(row) == .signalled)
        #expect(stopper.quit(row, force: true) == .signalled)
        #expect(fake.sent.map(\.0) == [SIGTERM, SIGKILL])
        // pid 11 was reused by another process since the list was read.
        #expect(stopper.quit(ProcessRow(pid: 11, ppid: 1, name: "node", started: 1000)) == .changed)
        #expect(stopper.quit(ProcessRow(pid: 12, ppid: 1, name: "node", started: 1000)) == .gone)
        #expect(stopper.quit(ProcessRow(pid: 1, ppid: 0, name: "launchd", started: 0)) == .refused)
        #expect(fake.sent.count == 2)
    }
}

@Suite("Projects and hibernate")
struct ProjectTests {
    @Test func wakeCommandsFollowTheLockfile() throws {
        let home = try FakeHome()
        let p = home.home.appendingPathComponent("Developer/shop")
        try FileManager.default.createDirectory(at: p, withIntermediateDirectories: true)
        _ = try home.file(p.appendingPathComponent("package.json"), bytes: 10)
        _ = try home.file(p.appendingPathComponent("pnpm-lock.yaml"), bytes: 10)
        try home.folder("Developer/shop/node_modules", bytes: 3_000_000)
        try home.folder("Developer/shop/.next", bytes: 1_000_000)
        try home.folder("Developer/shop/src", bytes: 200_000)
        _ = try home.file(p.appendingPathComponent(".env"), bytes: 100)
        let regen = WorkspaceScanner.regenerable(in: p, derived: [])
        #expect(Set(regen.map(\.kind)) == [.nodeModules, .nextBuild])
        #expect(regen.first { $0.kind == .nodeModules }?.wake == "pnpm install")
        let project = ProjectInfo(url: p, name: "shop", toolchains: Toolchain.detect(in: p), totalSize: 4_300_000,
                                  regenerable: regen, lastActivity: nil, git: nil, isRepository: false)
        #expect(project.toolchains == [.node])
        let plan = HibernatePlan(project: project)
        #expect(plan.wakeSteps == ["pnpm install", "npm run build"])
        #expect(plan.frees == regen.reduce(0) { $0 + $1.size })
        #expect(project.sourceSize > 0)
        // Source, settings and secrets are never in the plan.
        #expect(!plan.folders.contains { $0.url.lastPathComponent == "src" || $0.url.lastPathComponent == ".env" })
    }

    @Test func findsRepositoriesCheckoutsAndPlainProjects() throws {
        let home = try FakeHome()
        let root = home.home.appendingPathComponent("Developer")
        try home.folder("Developer/shop/.git/objects", bytes: 10)
        try home.folder("Developer/tool", bytes: 10)
        _ = try home.file(root.appendingPathComponent("tool/Cargo.toml"), bytes: 10)
        try home.folder("Developer/shop-worktrees/fix", bytes: 10)
        _ = try home.file(root.appendingPathComponent("shop-worktrees/fix/.git"), bytes: 10)
        try home.folder("Developer/notes", bytes: 10)
        let found = WorkspaceScanner.find(under: root)
        #expect(found.repositories.map(\.lastPathComponent) == ["shop"])
        #expect(found.checkouts.map(\.lastPathComponent) == ["fix"])
        #expect(found.plainProjects.map(\.lastPathComponent) == ["tool"])
    }

    @Test func consentFoldersAreNeverEntered() async throws {
        let home = try FakeHome()
        try home.folder("Desktop/app/.git/objects", bytes: 10)
        try home.folder("Developer/shop/.git/objects", bytes: 10)
        let blocked = DevRoots.consentFolders(home: home.home)
        let roots = DevRoots(home: home.home, projectRoots: [home.home.appendingPathComponent("Desktop"),
                                                             home.home.appendingPathComponent("Developer")],
                             agentRoots: [], blocked: blocked)
        #expect(roots.isBlocked(home.home.appendingPathComponent("Desktop/app")))
        #expect(!roots.isBlocked(home.home.appendingPathComponent("DesktopNotes")))
        #expect(roots.searchableRoots.map(\.lastPathComponent) == ["Developer"])
        let found = await WorkspaceScanner(roots: roots, gitPath: nil,
                                           derivedData: home.home.appendingPathComponent("none")).projects()
        #expect(found.map(\.name) == ["shop"])
    }
}

@Suite("Models")
struct ModelTests {
    @Test func familyKeysMatchAcrossTools() {
        #expect(ModelEntry.familyKey("llama3.2:3b") == ModelEntry.familyKey("lmstudio-community/Llama-3.2-3B-Instruct-GGUF"))
        #expect(ModelEntry.familyKey("qwen2.5-coder:7b") == ModelEntry.familyKey("Qwen/Qwen2.5-Coder-7B-Instruct"))
        #expect(ModelEntry.familyKey("llama3.2:3b") != ModelEntry.familyKey("llama3.2:1b"))
    }

    @Test func readsOllamaManifests() {
        let json = """
        {"schemaVersion":2,"layers":[
          {"mediaType":"application/vnd.ollama.image.model","digest":"sha256:abc","size":2000000000},
          {"mediaType":"application/vnd.ollama.image.template","digest":"sha256:def","size":1000}]}
        """
        let m = ModelLibrary.parseOllamaManifest(Data(json.utf8))
        #expect(m?.size == 2_000_001_000)
        #expect(m?.weightDigest == "sha256:abc")
    }

    @Test func scansAFakeHomeAndFindsDuplicates() throws {
        let home = try FakeHome()
        let h = home.home
        try home.folder(".cache/lm-studio/models/lmstudio-community/Llama-3.2-3B-Instruct-GGUF", bytes: 3_000_000)
        try home.folder(".cache/huggingface/hub/models--meta-llama--Llama-3.2-3B-Instruct/blobs", bytes: 3_000_000)
        try home.folder(".cache/whisper", bytes: 10)
        _ = try home.file(h.appendingPathComponent(".cache/whisper/base.pt"), bytes: 1_000_000)
        // Conversations and credentials next to model folders are never listed.
        _ = try home.file(h.appendingPathComponent(".cache/huggingface/token"), bytes: 40)
        try home.folder(".claude/projects/app", bytes: 1000)
        let models = ModelLibrary(home: h).scan()
        #expect(Set(models.map(\.source)) == [.lmStudio, .huggingFace, .whisper])
        #expect(!models.contains { $0.path.path.contains(".claude") || $0.path.lastPathComponent == "token" })
        let dups = ModelLibrary.duplicates(models, minimumSize: 1_000_000, fingerprint: { _ in "same" })
        #expect(dups.count == 1)
        #expect(dups[0].kind == .identical)
        #expect(dups[0].reclaimable > 2_000_000)
    }
}

@Suite("Disk history")
struct SnapshotTests {
    let day: TimeInterval = 86_400

    func snap(_ d: Double, used: Int64, _ folders: [String: Int64]) -> DiskSnapshot {
        DiskSnapshot(date: Date(timeIntervalSince1970: 1_800_000_000 + d * day), root: "/u", used: used, total: 500_000_000_000,
                     folders: folders)
    }

    @Test func makeKeepsShallowLargeFolders() {
        let s = DiskSnapshot.make(date: Date(), root: "/u", used: 1, total: 2, entries: [
            ("/u/Library", 40_000_000_000), ("/u/Library/Developer", 30_000_000_000),
            ("/u/a/b/c/d/e", 90_000_000_000), ("/u/tiny", 1_000), ("/elsewhere", 80_000_000_000),
        ], depth: 4, minimum: 20_000_000)
        #expect(Set(s.folders.keys) == ["/u/Library", "/u/Library/Developer"])
    }

    @Test func diffNamesTheMostSpecificFolder() {
        let a = snap(0, used: 100, ["/u/Library": 40_000_000_000, "/u/Library/Developer": 30_000_000_000,
                                    "/u/Library/Developer/CoreSimulator": 20_000_000_000, "/u/Movies": 10_000_000_000])
        let b = snap(7, used: 118, ["/u/Library": 58_000_000_000, "/u/Library/Developer": 48_000_000_000,
                                    "/u/Library/Developer/CoreSimulator": 37_000_000_000, "/u/Movies": 4_000_000_000])
        let r = GrowthReport.diff(a, b)
        #expect(r.growers.map(\.path) == ["/u/Library/Developer/CoreSimulator"])
        #expect(r.growers[0].delta == 17_000_000_000)
        #expect(r.shrinkers.map(\.path) == ["/u/Movies"])
        #expect(r.shrinkers[0].delta == -6_000_000_000)
    }

    @Test func byProject() {
        let a = snap(0, used: 1, ["/u/Developer/shop": 5_000_000_000, "/u/Developer/shop/apps": 4_000_000_000])
        let b = snap(1, used: 1, ["/u/Developer/shop": 9_000_000_000, "/u/Developer/shop/apps": 8_000_000_000, "/u/Developer/new": 1_000_000_000])
        let p = GrowthReport.diff(a, b).byProject(roots: ["/u/Developer"])
        #expect(p.map(\.path) == ["/u/Developer/shop", "/u/Developer/new"])
    }

    @Test func thinningKeepsRecentAndOnePerDayThenWeek() {
        var all: [DiskSnapshot] = []
        for d in stride(from: 0.0, to: 90, by: 0.25) { all.append(snap(d, used: 1, [:])) }
        let now = Date(timeIntervalSince1970: 1_800_000_000 + 90 * day)
        let kept = SnapshotStore.thin(all, now: now)
        let recent = kept.filter { now.timeIntervalSince($0.date) < 2 * day }
        #expect(recent.count == 7)   // 88.25 to 89.75 days, every 6 h
        #expect(kept.count < 60)
        #expect(kept.first!.date < now.addingTimeInterval(-80 * day))
    }

    @Test func storeAppendsAndStaysBounded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)")
        let store = SnapshotStore(url: dir.appendingPathComponent("h.json"))
        let big = Dictionary(uniqueKeysWithValues: (0..<3000).map { ("/u/folder/number/\($0)", Int64($0) * 1_000_000) })
        for i in 0..<5 { try store.append(snap(Double(i) * 10, used: 1, big)) }
        let loaded = store.load()
        #expect(!loaded.isEmpty)
        let bytes = try Data(contentsOf: store.url).count
        #expect(bytes <= SnapshotStore.maxBytes)
    }

    @Test func forecastNeedsHistoryAndATrend() {
        #expect(DiskForecast.daysUntilFull([snap(0, used: 100, [:])]) == nil)
        let rising = (0..<5).map { snap(Double($0), used: 400_000_000_000 + Int64($0) * 2_000_000_000, [:]) }
        let days = DiskForecast.daysUntilFull(rising)
        // 92 GB free at 2 GB a day.
        #expect(days.map { abs($0 - 46) < 0.5 } == true)
        let flat = (0..<5).map { snap(Double($0), used: 400_000_000_000, [:]) }
        #expect(DiskForecast.daysUntilFull(flat) == nil)
    }
}

@Suite("Smart Dev Clean plan")
struct DevPlanTests {
    @Test func protectedWorkNeverAppearsAndNothingCountsTwice() {
        let merged = WorktreeInfo(url: URL(fileURLWithPath: "/u/.codex/worktrees/a/shop"), repository: URL(fileURLWithPath: "/u/Developer/shop"),
                                  origin: .codex, git: GitDetail(changedFiles: 0, unpushedCommits: 0, hasRemote: true, mergedInto: "main"),
                                  lastActivity: FakeHome.old, totalSize: 900, buildFolders: [
                                    RegenerableFolder(url: URL(fileURLWithPath: "/u/.codex/worktrees/a/shop/node_modules"), kind: .nodeModules,
                                                      size: 600, wake: "npm install", downloadEstimate: 0)],
                                  isLocked: false, isMissing: false)
        var unpushed = merged
        unpushed.url = URL(fileURLWithPath: "/u/.codex/worktrees/b/shop")
        unpushed.git = GitDetail(changedFiles: 0, unpushedCommits: 4, hasRemote: true)
        let orphanOpen = DevProcess(row: ProcessRow(pid: 9, ppid: 1, name: "node", started: 0), kind: .orphan, tool: "node", command: "",
                                    ports: [], workingDirectory: nil, project: nil, app: "Claude", appIsOpen: true, memory: 100, evidence: [])
        let plan = DevPlan.make(.init(worktrees: [merged, unpushed], processes: [orphanOpen]))
        #expect(plan.lines.contains { $0.id == "wt-build:\(merged.id)" && $0.tier == .safe && $0.disk == 600 })
        #expect(plan.lines.contains { $0.id == "wt-archive:\(merged.id)" && $0.disk == 300 })
        #expect(!plan.lines.contains { $0.id.contains(unpushed.id) })
        #expect(!plan.lines.contains { $0.origin == .processes })
        #expect(plan.disk() == 900)
    }
}

@Suite("Smart Dev Clean plan: counting and tiers")
struct DevPlanCountingTests {
    func cache(_ path: String, group: RuleGroup, tier: SafetyTier = .safe, bytes: Int64 = 1_000) -> ScanItem {
        ScanItem(url: URL(fileURLWithPath: path), title: (path as NSString).lastPathComponent, size: ByteCount(bytes), tier: tier,
                 ruleID: "rule.\(group.rawValue)", group: group, owner: "Tool", why: "Rebuilds itself")
    }

    @Test func groupsWithTheirOwnModuleStayOutOfTheCacheLines() {
        let items = [cache("/u/Library/Developer/CoreSimulator/Volumes/iOS_23C", group: .simulators),
                     cache("/u/.codex/worktrees/a", group: .worktrees, tier: .review),
                     cache("/u/Developer/shop/node_modules", group: .projectBuilds, tier: .review),
                     cache("/u/.ollama/models", group: .aiModels, tier: .review),
                     cache("/u/Library/Caches/org.swift.swiftpm", group: .packageCaches)]
        let plan = DevPlan.make(.init(cacheItems: items))
        #expect(plan.lines.map(\.title) == ["org.swift.swiftpm"])
        #expect(plan.lines[0].why == "Rebuilds itself")
    }

    @Test func linesFromOneRuleSayWhichFolderTheyAre() {
        var first = cache("/u/.npm/_cacache", group: .packageCaches)
        var second = cache("/u/.npm/_npx", group: .packageCaches)
        first.title = "npm cache"
        second.title = "npm cache"
        let alone = cache("/u/Library/Caches/Homebrew", group: .packageCaches)
        let plan = DevPlan.make(.init(cacheItems: [first, second, alone]))
        #expect(plan.lines.map(\.title) == ["npm cache: _cacache", "npm cache: _npx", "Homebrew"])
    }

    @Test func aFolderAroundOneAlreadyCountedIsNotCountedAgain() {
        let inner = cache("/u/Library/Developer/Xcode/DerivedData/App-abc", group: .xcode, bytes: 400)
        let outer = cache("/u/Library/Developer/Xcode/DerivedData", group: .xcode, bytes: 1_000)
        let plan = DevPlan.make(.init(cacheItems: [inner, outer]))
        #expect(plan.lines.count == 1)
        #expect(plan.disk() == 400)
    }

    @Test func safeTotalOnlyCountsWhatTheCleanerTakes() {
        let taken = cache("/u/Library/Caches/a", group: .packageCaches, bytes: 300)
        let later = cache("/u/Library/Caches/b", group: .packageCaches, bytes: 700)
        let plan = DevPlan.make(.init(cacheItems: [taken, later], recommendedCacheIDs: [taken.id]))
        #expect(plan.disk(.safe) == 300)
        #expect(plan.lines.map(\.id) == ["cache:\(taken.id)"])
    }

    @Test func hibernateNeedsIdleKnownCleanGit() {
        let url = URL(fileURLWithPath: "/u/Developer/shop")
        func project(git: GitDetail?, last: Date?) -> ProjectInfo {
            ProjectInfo(url: url, name: "shop", toolchains: [.node], totalSize: 900_000_000,
                        regenerable: [RegenerableFolder(url: url.appendingPathComponent("node_modules"), kind: .nodeModules,
                                                        size: 500_000_000, wake: "npm install", downloadEstimate: 0),
                                      RegenerableFolder(url: url.appendingPathComponent(".next"), kind: .nextBuild,
                                                        size: 200_000_000, wake: "npm run build", downloadEstimate: 0)],
                        lastActivity: last, git: git, isRepository: true)
        }
        let clean = GitDetail(changedFiles: 0)
        let ok = DevPlan.make(.init(projects: [project(git: clean, last: FakeHome.old)]))
        let line = ok.lines.first
        #expect(line?.disk == 700_000_000)
        // One folder each, at its own path, never the project root.
        #expect(line?.folders.map(\.path) == [url.appendingPathComponent("node_modules").path, url.appendingPathComponent(".next").path])
        #expect(DevPlan.make(.init(projects: [project(git: clean, last: nil)])).lines.isEmpty)
        #expect(DevPlan.make(.init(projects: [project(git: GitDetail(changedFiles: 2), last: FakeHome.old)])).lines.isEmpty)
        #expect(DevPlan.make(.init(projects: [project(git: nil, last: FakeHome.old)])).lines.isEmpty)
        #expect(HibernatePolicy.protection(project(git: GitDetail(changedFiles: 2), last: nil)) == "2 uncommitted changes")
        #expect(HibernatePolicy.protection(project(git: nil, last: nil)) == "Git state could not be read")
        #expect(HibernatePolicy.protection(project(git: clean, last: nil)) == nil)
    }

    @Test func runtimesStillNeededAreProtected() {
        let runtimes = """
        {"R1":{"identifier":"R1","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-2","build":"23C","deletable":true,
               "mountPath":"/V/iOS_23C","sizeBytes":9000000000},
         "R2":{"identifier":"R2","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-4","build":"23E","deletable":true,
               "mountPath":"/V/iOS_23E","sizeBytes":8000000000},
         "R3":{"identifier":"R3","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-25-0","build":"22A","deletable":true,
               "mountPath":"/V/iOS_22A","sizeBytes":7000000000}}
        """
        let report = SimulatorReport.make(devicesJSON: SimulatorTests.devices, runtimesJSON: runtimes, table: ProcessTable(rows: []),
                                          launchdSimArgs: [:], sdkVersion: "26.4\n")
        let byID = Dictionary(uniqueKeysWithValues: report.runtimes.map { ($0.identifier, $0) })
        #expect(byID["R1"]?.protectedReason == "Needed by 2 simulators")
        #expect(byID["R2"]?.protectedReason == "The installed Xcode builds for this runtime")
        #expect(byID["R3"]?.protectedReason == nil)
        let plan = DevPlan.make(.init(simulators: report))
        #expect(plan.lines.filter { $0.id.hasPrefix("runtime:") }.map(\.id) == ["runtime:R3"])
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/xcrun", arguments: ["--sdk", "iphonesimulator", "--show-sdk-version"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/xcrun", arguments: ["--sdk", "iphonesimulator", "clang"]))
    }

    @Test func processesOfOpenAppsAreProtected() {
        let row = ProcessRow(pid: 9, ppid: 1, name: "node", started: 0)
        let open = DevProcess(row: row, kind: .orphan, tool: "node", command: "", ports: [], workingDirectory: nil, project: nil,
                              app: "Cursor", appIsOpen: true, memory: 100, evidence: [])
        #expect(open.protectedReason == "Belongs to Cursor, which is open")
        var closed = open
        closed.appIsOpen = false
        #expect(closed.protectedReason == nil)
    }
}

@Suite("One idle rule")
struct IdleRuleTests {
    @Test func unknownActivityIsNeverIdle() {
        let now = Date()
        #expect(!ProjectInfo.isIdle(lastActivity: nil, days: 30, now: now))
        #expect(ProjectInfo.isIdle(lastActivity: now.addingTimeInterval(-30 * 86_400), days: 30, now: now))
        #expect(!ProjectInfo.isIdle(lastActivity: now.addingTimeInterval(-29 * 86_400), days: 30, now: now))
        let p = ProjectInfo(url: URL(fileURLWithPath: "/u/p"), name: "p", toolchains: [], totalSize: 1, regenerable: [],
                            lastActivity: nil, git: nil, isRepository: false)
        #expect(!p.isIdle(days: 1, now: now))
    }
}

/// A fake whose processes lead their own group, so the whole group is signalled.
final class GroupSignaller: ProcessSignalling, @unchecked Sendable {
    var sent: [String] = []
    func startTime(of pid: Int32) -> TimeInterval? { 1000 }
    func send(_ signal: Int32, to pid: Int32) -> Bool { sent.append("pid \(pid)"); return true }
    func leadsOwnGroup(_ pid: Int32) -> Bool { pid == 20 }
    func sendToGroup(_ signal: Int32, leader pid: Int32) -> Bool { sent.append("group \(pid)"); return true }
}

@Suite("Quitting process groups")
struct GroupStopperTests {
    @Test func groupLeadersStopWithTheirChildren() {
        let fake = GroupSignaller()
        let stopper = ProcessStopper(signaller: fake)
        #expect(stopper.quit(ProcessRow(pid: 20, ppid: 1, name: "node", started: 1000)) == .signalled)
        #expect(stopper.quit(ProcessRow(pid: 21, ppid: 20, name: "node", started: 1000)) == .signalled)
        // Still the same checks first: a different start time sends nothing.
        #expect(stopper.quit(ProcessRow(pid: 20, ppid: 1, name: "node", started: 5)) == .changed)
        #expect(fake.sent == ["group 20", "pid 21"])
    }

    @Test func liveSignallerNeverTargetsItsOwnGroup() {
        let live = LiveSignaller()
        #expect(!live.leadsOwnGroup(getpid()))
        #expect(!live.leadsOwnGroup(getpgrp()))
        #expect(!live.leadsOwnGroup(1))
    }
}

@Suite("Ollama tags that share weights")
struct SharedBlobTests {
    @Test func tagsOfOneBlobAreOneCopy() throws {
        let home = try FakeHome()
        let blob = try home.file(home.home.appendingPathComponent(".ollama/models/blobs/sha256-abc"), bytes: 2_000_000)
        let other = try home.file(home.home.appendingPathComponent(".lmstudio/models/pub/llama/llama.gguf"), bytes: 2_000_000)
        let manifests = home.home.appendingPathComponent(".ollama/models/manifests/registry.ollama.ai/library/llama3")
        func tag(_ t: String) -> ModelEntry {
            ModelEntry(name: "llama3:\(t)", source: .ollama, path: manifests.appendingPathComponent(t), size: 2_000_000,
                       lastUsed: nil, weightFile: blob, format: "GGUF")
        }
        let ollamaOnly = ModelLibrary.duplicates([tag("latest"), tag("8b")], minimumSize: 1_000_000, fingerprint: { _ in "same" })
        #expect(ollamaOnly.isEmpty)

        let lm = ModelEntry(name: "pub/llama", source: .lmStudio, path: other.deletingLastPathComponent(), size: 1_900_000,
                            lastUsed: nil, weightFile: other, format: "GGUF")
        let dups = ModelLibrary.duplicates([tag("latest"), tag("8b"), lm], minimumSize: 1_000_000, fingerprint: { _ in "same" })
        #expect(dups.count == 1)
        #expect(dups[0].members.count == 2)
        #expect(dups[0].reclaimable == 1_900_000)
        #expect(tag("latest").removalNote == "Remove with `ollama rm`")
        #expect(!tag("latest").isRemovableByPath && lm.isRemovableByPath)

        // Only copies that can go by path are planned: here the LM Studio copy, never a tag.
        let plan = DevPlan.make(.init(duplicateModels: dups))
        #expect(plan.lines.first?.paths == [lm.path.path])
        let reversed = ModelDuplicate(kind: .identical, members: [lm, tag("latest")])
        #expect(DevPlan.make(.init(duplicateModels: [reversed])).lines.isEmpty)
    }
}

@Suite("Git: ignored local files and committed build folders")
struct GitLocalFilesTests {
    func git(_ args: [String], in dir: URL) throws {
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

    @Test func parsesIgnoredLeavingOutBuildFolders() {
        let out = "node_modules/\n.env\npackages/web/.next/\nconfig/key.pem\n__pycache__/\napp.pyc\n.DS_Store\nlocal.sqlite\n"
        let r = GitDetail.parseIgnored(out)
        #expect(r.count == 3)
        #expect(r.examples == [".env", "key.pem", "local.sqlite"])
    }

    @Test func allowlistTakesOnlyTheTwoListings() {
        let base = ["-C", "/r", "-c", "core.quotePath=false"]
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: base + ["ls-files", "-o", "-i", "--exclude-standard", "--directory"]))
        #expect(CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: base + ["ls-files", "--", "dist", "target"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: base + ["ls-files"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: base + ["ls-files", "--"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/bin/git", arguments: base + ["ls-files", "-o", "dist"]))
    }

    @Test func realRepositoryCountsIgnoredAndDropsTrackedFolders() async throws {
        let home = try FakeHome()
        let repo = home.home.appendingPathComponent("Developer/site")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: repo)
        try Data("node_modules/\n.env\ndist/\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try home.file(repo.appendingPathComponent("package.json"), bytes: 10)
        try home.file(repo.appendingPathComponent(".env"), bytes: 10)
        try home.folder("Developer/site/node_modules", bytes: 1000)
        try home.folder("Developer/site/.next", bytes: 1000)
        let dist = try home.folder("Developer/site/dist", bytes: 1000)
        // A dist the project commits on purpose (force-added past .gitignore): it is work.
        try git(["add", "-f", "dist/payload.bin"], in: repo)

        let reader = GitDetailReader(gitPath: "/usr/bin/git")
        let detail = try #require(await reader.detail(of: repo))
        #expect(detail.ignoredLocalFiles == 1)
        #expect(detail.ignoredExamples == [".env"])

        let regen = WorkspaceScanner.regenerable(in: repo, derived: [])
        #expect(regen.contains { $0.url.path == dist.path })
        let kept = await WorkspaceScanner.withoutTracked(regen, in: repo, reader: reader)
        #expect(Set(kept.map(\.kind)) == [.nodeModules, .nextBuild])

        let state = await GitInspector(gitPath: "/usr/bin/git", runner: CommandRunner()).state(of: repo)
        #expect(state?.ignoredLocalFiles == 1)
        #expect(state?.isCleanAndPushed == false)
    }
}

@Suite("Dev removals: checked again right before")
struct DevRecheckTests {
    static let oldDate = "@\(Int(Date().addingTimeInterval(-60 * 86_400).timeIntervalSince1970)) +0000"

    func git(_ args: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "HOME": dir.path,
                         "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t",
                         "GIT_AUTHOR_DATE": Self.oldDate, "GIT_COMMITTER_DATE": Self.oldDate]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0, "git \(args.joined(separator: " ")) failed")
    }

    /// A committed repository with an ignored node_modules, in a fake home.
    func repo(_ home: FakeHome) throws -> URL {
        let repo = home.home.appendingPathComponent("Developer/shop")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: repo)
        try Data("node_modules/\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try home.file(repo.appendingPathComponent("package.json"), bytes: 10)
        try git(["add", ".gitignore", "package.json"], in: repo)
        try git(["commit", "-q", "-m", "one"], in: repo)
        try home.folder("Developer/shop/node_modules", bytes: 1000)
        return repo
    }

    func project(_ url: URL) -> ProjectInfo {
        ProjectInfo(url: url, name: url.lastPathComponent, toolchains: [.node], totalSize: 2000,
                    regenerable: [RegenerableFolder(url: url.appendingPathComponent("node_modules"), kind: .nodeModules, size: 1000,
                                                    wake: "npm install", downloadEstimate: 0)],
                    lastActivity: FakeHome.old, git: GitDetail(changedFiles: 0), isRepository: true)
    }

    @Test func hibernateSkipsAProjectThatNowHasChangesOrAFolderGitNowTracks() async throws {
        let home = try FakeHome()
        let repo = try repo(home)
        let modules = repo.appendingPathComponent("node_modules")
        let check = DevRecheck(gitPath: "/usr/bin/git")
        #expect(await check.hibernate(modules, of: project(repo)) == nil)

        try Data("changed".utf8).write(to: repo.appendingPathComponent("package.json"))
        #expect(await check.hibernate(modules, of: project(repo)) == "Now has 1 uncommitted change")
        try git(["commit", "-q", "-am", "two"], in: repo)

        try git(["add", "-f", "node_modules/payload.bin"], in: repo)
        try git(["commit", "-q", "-m", "vendored"], in: repo)
        #expect(await check.hibernate(modules, of: project(repo)) == "Git now tracks files in it")
        #expect(check.gitPath != nil)
        #expect(await DevRecheck(gitPath: nil).hibernate(modules, of: project(repo)) == "Git is not available to check it again")
    }

    @Test func hibernateDecisionOnGitsAnswers() {
        let f = URL(fileURLWithPath: "/u/Developer/shop/dist")
        #expect(DevRecheck.hibernateRefusal(folder: f, git: GitDetail(changedFiles: 0), tracked: []) == nil)
        #expect(DevRecheck.hibernateRefusal(folder: f, git: nil, tracked: []) == "Git state could not be read again")
        #expect(DevRecheck.hibernateRefusal(folder: f, git: GitDetail(changedFiles: 3), tracked: []) == "Now has 3 uncommitted changes")
        #expect(DevRecheck.hibernateRefusal(folder: f, git: GitDetail(changedFiles: 0), tracked: nil) != nil)
        #expect(DevRecheck.hibernateRefusal(folder: f, git: GitDetail(changedFiles: 0), tracked: [f.path]) == "Git now tracks files in it")
    }

    @Test func worktreeSkipsOneThatNowHasChangesOrIgnoredLocalFiles() async throws {
        let home = try FakeHome()
        let repo = try repo(home)
        // Pushed to a remote (a bare repository beside it), so nothing exists only on this Mac.
        let origin = home.home.appendingPathComponent("remote/shop.git")
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        try git(["init", "-q", "--bare", "-b", "main"], in: origin)
        try git(["remote", "add", "origin", origin.path], in: repo)
        try git(["push", "-q", "origin", "main"], in: repo)
        let wt = home.home.appendingPathComponent(".codex/worktrees/a1/shop")
        try git(["worktree", "add", "-q", "-b", "feature", wt.path], in: repo)
        let info = WorktreeInfo(url: wt, repository: repo, origin: .codex,
                                git: GitDetail(changedFiles: 0, unpushedCommits: 0, hasRemote: true, mergedInto: "main"),
                                lastActivity: FakeHome.old, totalSize: 100, buildFolders: [], isLocked: false, isMissing: false)
        let check = DevRecheck(gitPath: "/usr/bin/git")
        let first = await check.worktree(info, idleDays: 30)
        #expect(first == nil, "\(first ?? "")")

        try Data("wip".utf8).write(to: wt.appendingPathComponent("package.json"))
        #expect(await check.worktree(info, idleDays: 30) == "Now: 1 uncommitted change")
        try git(["checkout", "-q", "--", "package.json"], in: wt)

        try Data("SECRET=1".utf8).write(to: wt.appendingPathComponent(".env"))
        try Data(".env\n".utf8).write(to: repo.appendingPathComponent(".git/info/exclude"))
        let reason = await check.worktree(info, idleDays: 30)
        #expect(reason?.contains("ignored local file") == true)
        #expect(reason?.contains(".env") == true)

        // The main checkout is never a worktree to remove.
        var main = info
        main.url = repo
        #expect(await check.worktree(main, idleDays: 30) == "No longer a worktree of shop")
    }

    @Test func simulatorsAreReadAgainBeforeEachStep() {
        let report = SimulatorReport.make(devicesJSON: SimulatorTests.devices, runtimesJSON: SimulatorTests.runtimes,
                                          table: ProcessTable(rows: []), launchdSimArgs: [:])
        let booted = report.devices.first { $0.isBooted }!
        let idle = report.devices.first { !$0.isBooted }!
        #expect(SimulatorPlan.removeDevice(idle).refusal(now: report) == nil)
        #expect(SimulatorPlan.erase(idle).refusal(now: report) == nil)
        #expect(SimulatorPlan.removeDevice(booted).refusal(now: report) == "It is running now; shut it down first")
        #expect(SimulatorPlan.erase(booted).refusal(now: report) == "It is running now; shut it down first")
        // Shut down at the scan, booted now.
        var stale = booted
        stale.state = "Shutdown"
        #expect(SimulatorPlan.removeDevice(stale).refusal(now: report) == "It is running now; shut it down first")
        let r1 = report.runtimes.first { $0.identifier == "R1" }!
        let r2 = report.runtimes.first { $0.identifier == "R2" }!
        #expect(SimulatorPlan.removeRuntime(r1).refusal(now: report) == "Needed by 2 simulators")
        #expect(SimulatorPlan.removeRuntime(r2).refusal(now: report) == nil)
        let withSDK = SimulatorReport.make(devicesJSON: SimulatorTests.devices, runtimesJSON: SimulatorTests.runtimes,
                                           table: ProcessTable(rows: []), launchdSimArgs: [:], sdkVersion: "26.4")
        #expect(SimulatorPlan.removeRuntime(r2).refusal(now: withSDK) == "The installed Xcode builds for this runtime")
        #expect(SimulatorPlan.removeRuntime(r2).refusal(now: nil) == "Simulators could not be read again")
        let gone = SimulatorReport(devices: [], runtimes: [])
        #expect(SimulatorPlan.removeDevice(idle).refusal(now: gone) == "It is no longer listed")
    }

    @Test func modelsNeverTakeWeightsAKeptModelUses() throws {
        let home = try FakeHome()
        let fm = FileManager.default
        let kept = try home.folder(".lmstudio/models/pub/llama-q8", bytes: 1000)
        let keptWeights = kept.appendingPathComponent("payload.bin")
        let copy = home.home.appendingPathComponent(".cache/lm-studio/models/pub/llama-link")
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        try fm.linkItem(at: keptWeights, to: copy.appendingPathComponent("model.gguf"))
        let own = try home.folder(".cache/huggingface/hub/models--pub--llama", bytes: 1000)
        func entry(_ url: URL, _ source: ModelEntry.Source, weights: URL?) -> ModelEntry {
            ModelEntry(name: url.lastPathComponent, source: source, path: url, size: 1000, lastUsed: nil, weightFile: weights, format: nil)
        }
        let k = entry(kept, .lmStudio, weights: keptWeights)
        let linked = entry(copy, .lmStudio, weights: copy.appendingPathComponent("model.gguf"))
        let separate = entry(own, .huggingFace, weights: own.appendingPathComponent("payload.bin"))
        let ollama = entry(home.home.appendingPathComponent(".ollama/models/manifests/registry.ollama.ai/library/llama/latest"), .ollama,
                           weights: home.home.appendingPathComponent(".ollama/models/blobs/sha256-1"))
        #expect(DevRecheck.modelRefusal(separate, keeping: [k]) == nil)
        #expect(DevRecheck.modelRefusal(linked, keeping: [k])?.contains("Shares its weights") == true)
        #expect(DevRecheck.modelRefusal(ollama, keeping: []) == "Remove with `ollama rm`")
        let parent = entry(kept.deletingLastPathComponent(), .lmStudio, weights: nil)
        #expect(DevRecheck.modelRefusal(parent, keeping: [k])?.contains("Holds or sits inside") == true)
    }

    @Test func onlySinglePathCacheItemsRunFromSmartDevClean() {
        let one = ScanItem(url: URL(fileURLWithPath: "/u/Library/Caches/a"), title: "a", size: ByteCount(10), tier: .safe,
                           ruleID: "r", group: .packageCaches, owner: "T")
        #expect(DevPlan.cacheFolders(one).map(\.path) == ["/u/Library/Caches/a"])
        var many = one
        many.url = URL(fileURLWithPath: "/u/Library/Caches")
        many.members = [URL(fileURLWithPath: "/u/Library/Caches/a"), URL(fileURLWithPath: "/u/Library/Caches/b")]
        #expect(DevPlan.cacheFolders(many).isEmpty)
        var byCommand = one
        byCommand.method = .command("npm cache clean --force")
        #expect(DevPlan.cacheFolders(byCommand).isEmpty)
        let plan = DevPlan.make(.init(cacheItems: [many]))
        #expect(plan.lines.count == 1 && plan.lines[0].folders.isEmpty)
    }
}
