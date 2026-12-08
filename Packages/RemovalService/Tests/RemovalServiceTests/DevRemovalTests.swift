import CleanerCore
import Foundation
import Testing
@testable import RemovalService

/// A home folder in a temporary directory with a Trash beside it, for the Dev modules. Nothing
/// here touches the real home, the real Trash, real repositories or real simulators.
private final class DevFixture: @unchecked Sendable {
    let root: URL
    let home: URL
    let trash: URL
    let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("macnolia-dev-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        trash = root.appendingPathComponent("trash")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    deinit { try? fm.removeItem(at: root) }

    func url(_ rel: String) -> URL { home.appendingPathComponent(rel) }
    func exists(_ rel: String) -> Bool { FileIdentity.of(url(rel)) != nil }

    @discardableResult
    func file(_ rel: String, bytes: Int = 20_000, text: String? = nil) throws -> URL {
        let u = url(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text.map { Data($0.utf8) } ?? Data(repeating: 7, count: bytes)).write(to: u)
        return u
    }

    var receipts: ReceiptStore { ReceiptStore(folder: root.appendingPathComponent("receipts")) }

    /// What the app's hand-picked run does with each line's path: freeze, re-check, move, receipt.
    func run(_ rels: [String], scope: ChoiceScope = .personal) -> RemovalService.RunResult {
        let picked = rels.map { ChosenPath(id: $0, title: ($0 as NSString).lastPathComponent, url: url($0), scope: scope) }
        let plan = ChoicePlan.build(picked, sizes: [:])
        let checker = ChoiceChecker(home: home, runningBundleIDs: [], appFolders: [])
        return RemovalService.run(plan, checker: checker, trasher: DevTrash(folder: trash), receipts: receipts)
    }

    func git(_ args: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "HOME": home.path,
                         "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0, "git \(args.joined(separator: " ")) failed")
    }
}

/// Renames into the fixture's own trash folder.
private struct DevTrash: Trasher {
    let folder: URL
    func moveToTrash(_ url: URL) throws -> URL? {
        let dest = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }
    func moveBack(from trashed: URL, to original: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: original)
    }
}

private func trashed(_ r: RemovalService.ItemResult) -> Bool { if case .trashed = r.outcome { true } else { false } }
private func reason(_ r: RemovalService.ItemResult) -> String? { if case .skipped(let s) = r.outcome { s } else { nil } }

@Suite("Dev removals: typical targets go to the Trash and come back")
struct DevRemovalTests {
    @Test func typicalDevTargetsMoveAndPutBackRestoresThem() throws {
        let f = try DevFixture()
        let targets = [
            "Developer/app/node_modules",                                   // Projects / Hibernate
            "Developer/tool/.build",                                        // Swift build folder
            "Developer/app/.next",
            "Library/Developer/Xcode/DerivedData/App-abcdefghijkl",         // DerivedData
            ".lmstudio/models/publisher/model-q4",                          // Models (by path)
            ".cache/huggingface/hub/models--org--name",
            // Accepted by path, though the Models plan never offers Ollama blobs (`ollama rm` only).
            ".ollama/models/blobs/sha256-0123abcd",
        ]
        try f.file("Developer/app/package.json", text: "{}")
        try f.file("Developer/app/node_modules/left-pad/index.js")
        try f.file("Developer/app/node_modules/left-pad/package.json", text: "{}")
        try f.file("Developer/app/.next/cache/webpack/x.pack")
        try f.file("Developer/app/src/index.ts")
        try f.file("Developer/tool/Package.swift", text: "// swift-tools-version: 6.2")
        try f.file("Developer/tool/.build/arm64-apple-macosx/debug/tool")
        try f.file("Library/Developer/Xcode/DerivedData/App-abcdefghijkl/Build/Products/Debug/App.app/Contents/MacOS/App")
        try f.file("Library/Developer/Xcode/DerivedData/App-abcdefghijkl/info.plist", text: "<plist/>")
        try f.file(".lmstudio/models/publisher/model-q4/model.gguf", bytes: 200_000)
        try f.file(".cache/huggingface/hub/models--org--name/blobs/abc123", bytes: 100_000)
        try f.file(".ollama/models/blobs/sha256-0123abcd", bytes: 100_000)

        var result = f.run(targets)
        for r in result.results { #expect(trashed(r), "\(r.item.title): \(r.outcome)") }
        for t in targets { #expect(!f.exists(t), "\(t) still there") }
        // The work around each folder stays.
        #expect(f.exists("Developer/app/src/index.ts") && f.exists("Developer/app/package.json"))
        #expect(f.exists("Developer/tool/Package.swift"))
        #expect(f.exists("Library/Developer/Xcode/DerivedData"))
        #expect(f.receipts.all().first?.trashedCount == targets.count)

        let back = RemovalService.putBack(&result.receipt, trasher: DevTrash(folder: f.trash), receipts: f.receipts)
        #expect(back.restored == targets.count)
        for t in targets { #expect(f.exists(t), "\(t) not put back") }
    }

    fileprivate func worktree(_ f: DevFixture) throws -> String {
        let repo = f.url("Developer/shop")
        try f.file("Developer/shop/README.md", text: "hi")
        try f.git(["init", "-q", "-b", "main"], in: repo)
        try f.git(["add", "README.md"], in: repo)
        try f.git(["commit", "-q", "-m", "one"], in: repo)
        try f.git(["worktree", "add", "-q", "-b", "feature", f.url(".codex/worktrees/a1/shop").path], in: repo)
        #expect(f.exists(".codex/worktrees/a1/shop/.git"))
        return ".codex/worktrees/a1/shop"
    }

    @Test func aWorktreeMovesInWorktreeScopeOnly() throws {
        let f = try DevFixture()
        let wt = try worktree(f)
        try f.file(wt + "/node_modules/pkg/.git/HEAD", text: "ref: refs/heads/main")
        // As a personal pick, its `.git` keeps it.
        let personal = f.run([wt])
        #expect(!trashed(personal.results[0]))
        #expect(reason(personal.results[0])?.contains(".git") == true)
        // As a worktree, the pointer file and package checkouts in its build folders are expected.
        let result = f.run([wt], scope: .worktree)
        #expect(trashed(result.results[0]), "\(result.results.map(\.outcome))")
        #expect(!f.exists(wt))
        #expect(f.exists("Developer/shop/README.md"))
        var receipt = result.receipt
        _ = RemovalService.putBack(&receipt, trasher: DevTrash(folder: f.trash), receipts: f.receipts)
        #expect(f.exists(wt + "/README.md"))
    }

    @Test func aWorktreeWithLocalSecretsOrANestedRepositoryStays() throws {
        let f = try DevFixture()
        let wt = try worktree(f)
        try f.file(wt + "/.env", text: "TOKEN=x")
        #expect(!trashed(f.run([wt], scope: .worktree).results[0]))
        try FileManager.default.removeItem(at: f.url(wt + "/.env"))
        try f.file(wt + "/vendor/lib/.git/HEAD", text: "ref: refs/heads/main")  // a nested repository, not in a build folder
        #expect(!trashed(f.run([wt], scope: .worktree).results[0]))
        // A real repository's `.git` folder is not a worktree pointer.
        #expect(!trashed(f.run(["Developer/shop"], scope: .worktree).results[0]))
        #expect(f.exists("Developer/shop/README.md") && f.exists(wt + "/README.md"))
    }

    @Test func buildFoldersHoldingPackageCheckoutsOrKeyFixturesMoveAsBuildFolders() throws {
        let f = try DevFixture()
        try f.file("Developer/tool/.build/checkouts/swift-argument-parser/.git/HEAD", text: "ref: refs/heads/main")
        try f.file("Library/Developer/Xcode/DerivedData/App-x/SourcePackages/checkouts/pkg/.git", text: "gitdir: ../../repositories/pkg")
        try f.file("Developer/py/.venv/lib/python3.13/site-packages/certifi/cacert.pem", text: "-----BEGIN CERTIFICATE-----")
        try f.file("Developer/app/node_modules/agent-base/test/ssl-cert-snakeoil.key", text: "-----BEGIN PRIVATE KEY-----")
        let rels = ["Developer/tool/.build", "Library/Developer/Xcode/DerivedData/App-x", "Developer/py/.venv", "Developer/app/node_modules"]
        // Picked as personal files they stay, as before.
        let personal = f.run([rels[2]])
        #expect(reason(personal.results[0])?.contains("cacert.pem") == true)
        let result = f.run(rels, scope: .buildFolder)
        #expect(result.results.allSatisfy(trashed), "\(result.results.map(\.outcome))")
        for r in rels { #expect(!f.exists(r)) }
    }

    @Test func buildScopeDoesNotWidenAnyOtherFolder() throws {
        let f = try DevFixture()
        try f.file("Developer/app/src/.git/HEAD", text: "x")
        try f.file("Developer/app/keys/server.pem", text: "-----BEGIN PRIVATE KEY-----")
        let result = f.run(["Developer/app/src", "Developer/app/keys"], scope: .buildFolder)
        #expect(!result.results.contains(where: trashed))
        #expect(f.exists("Developer/app/keys/server.pem"))
    }
}

@Suite("Dev removals: protected things never move")
struct DevProtectedTests {
    @Test func secretsKeysAndPersonalFoldersStayEvenWithAPath() throws {
        let f = try DevFixture()
        try f.file("Developer/app/.env", text: "KEY=1")
        try f.file(".ssh/id_ed25519", text: "key")
        try f.file("Documents/notes.txt", text: "mine")
        try f.file("Developer/app/node_modules/x/index.js")
        let rels = ["Developer/app/.env", ".ssh", "Documents", "Developer"]
        let result = f.run(rels)
        #expect(result.results.allSatisfy { !trashed($0) })
        for r in rels { #expect(f.exists(r)) }
        #expect(f.exists("Developer/app/node_modules/x/index.js"))
    }

    @Test func aRepositoryWithUncommittedWorkNeverMoves() throws {
        let f = try DevFixture()
        let repo = f.url("Developer/shop")
        try f.file("Developer/shop/app.js", text: "1")
        try f.git(["init", "-q", "-b", "main"], in: repo)
        try f.git(["add", "app.js"], in: repo)
        try f.git(["commit", "-q", "-m", "one"], in: repo)
        try f.file("Developer/shop/app.js", text: "2, not committed")
        let result = f.run(["Developer/shop"])
        #expect(!trashed(result.results[0]))
        #expect(reason(result.results[0])?.contains(".git") == true)
        #expect(f.exists("Developer/shop/app.js") && f.exists("Developer/shop/.git"))
    }

    @Test func aLinkToAProtectedFolderNeverMoves() throws {
        let f = try DevFixture()
        try f.file(".ssh/id_rsa", text: "key")
        try f.fm.createDirectory(at: f.url("Developer/app"), withIntermediateDirectories: true)
        try f.fm.createSymbolicLink(at: f.url("Developer/app/node_modules"), withDestinationURL: f.url(".ssh"))
        let result = f.run(["Developer/app/node_modules"])
        #expect(!trashed(result.results[0]))
        #expect(f.exists(".ssh/id_rsa"))
    }
}

@Suite("Simulator remover: arguments only, never run")
struct SimulatorRemoverTests {
    let udid = "6F1A2B3C-4D5E-4F60-8A7B-9C0D1E2F3A4B"

    @Test func buildsExactlyTheExpectedArguments() throws {
        #expect(try SimulatorRemover.arguments(for: .removeDevice(udid: udid)) == ["simctl", "delete", udid])
        #expect(try SimulatorRemover.arguments(for: .eraseDevice(udid: udid)) == ["simctl", "erase", udid])
        #expect(try SimulatorRemover.arguments(for: .removeRuntime(identifier: udid)) == ["simctl", "runtime", "delete", udid])
        #expect(try SimulatorRemover.arguments(for: .removeDevice(udid: udid.lowercased())) == ["simctl", "delete", udid.lowercased()])
        #expect(SimulatorRemover.xcrun == "/usr/bin/xcrun")
    }

    @Test func refusesMalformedIdentifiers() {
        let bad = ["", "all", "booted", "-h", "--help", udid + " ", " " + udid, udid + "\n", udid + ";rm", "\(udid) \(udid)",
                   "6F1A2B3C4D5E4F608A7B9C0D1E2F3A4B", "6F1A2B3C-4D5E-4F60-8A7B-9C0D1E2F3A4", "6F1A2B3C-4D5E-4F60-8A7B-9C0D1E2F3A4BX",
                   "GF1A2B3C-4D5E-4F60-8A7B-9C0D1E2F3A4B", "../6F1A2B3C-4D5E-4F60-8A7B-9C0D1E2F3A4B",
                   "com.apple.CoreSimulator.SimRuntime.iOS-26-1", "６F1A2B3C-4D5E-4F60-8A7B-9C0D1E2F3A4B"]
        for id in bad {
            #expect(throws: SimulatorRemover.Failure.malformed(id)) { try SimulatorRemover.arguments(for: .removeDevice(udid: id)) }
            #expect(throws: SimulatorRemover.Failure.malformed(id)) { try SimulatorRemover.arguments(for: .eraseDevice(udid: id)) }
            #expect(throws: SimulatorRemover.Failure.malformed(id)) { try SimulatorRemover.arguments(for: .removeRuntime(identifier: id)) }
        }
    }

    @Test func aMalformedIdentifierFailsBeforeAnythingStarts() async {
        await #expect(throws: SimulatorRemover.Failure.malformed("all")) { try await SimulatorRemover().run(.removeDevice(udid: "all")) }
    }
}
