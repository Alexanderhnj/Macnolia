import Foundation
import Testing
@testable import ScanEngine

/// One `git status --porcelain=v2` answers for a tracked branch; a real git in a temp folder.
@Suite("Git state from one status call")
struct GitStatusTests {
    func sh(_ dir: URL, _ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
    }

    @Test func trackedBranchNeedsOnlyStatus() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macnolia-git-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let remote = root.appendingPathComponent("remote.git"), repo = root.appendingPathComponent("repo")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        try sh(root, "init", "-q", "--bare", remote.path)
        try sh(repo, "init", "-q", "-b", "main")
        try "node_modules\n.env\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try sh(repo, "add", ".")
        try sh(repo, "commit", "-q", "-m", "one")
        try sh(repo, "remote", "add", "origin", remote.path)
        try sh(repo, "push", "-q", "-u", "origin", "main")

        let git = GitInspector(gitPath: "/usr/bin/git", runner: CommandRunner())
        let clean = try #require(await git.state(of: repo))
        #expect(clean.isCleanAndPushed && clean.branch == "main")

        try fm.createDirectory(at: repo.appendingPathComponent("node_modules/x"), withIntermediateDirectories: true)
        try "k".write(to: repo.appendingPathComponent("node_modules/x/i.js"), atomically: true, encoding: .utf8)
        try "SECRET=1".write(to: repo.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try "b".write(to: repo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try sh(repo, "add", "b.txt")
        try sh(repo, "commit", "-q", "-m", "two")
        try "c".write(to: repo.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        let fresh = GitInspector(gitPath: "/usr/bin/git", runner: CommandRunner())
        let state = try #require(await fresh.state(of: repo))
        #expect(state.unpushedCommits == 1 && state.hasRemote)
        #expect(state.changedFiles == 1)        // c.txt
        #expect(state.ignoredLocalFiles == 1)   // .env, not node_modules
        #expect(!state.isCleanAndPushed)
    }

    @Test func parsesIgnoredLines() {
        let out = "# branch.oid abc\n# branch.head main\n# branch.upstream origin/main\n# branch.ab +2 -0\n? new.txt\n! .env\n! node_modules/\n"
        let p = GitInspector.parseStatusV2(out)
        #expect(p.branch == "main" && p.upstream == "origin/main" && p.ahead == 2 && p.changed == 1)
        #expect(p.ignored == [".env", "node_modules/"])
    }
}
