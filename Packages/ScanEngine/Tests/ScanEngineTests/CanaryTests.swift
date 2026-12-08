import CleanerCore
import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

/// Builds a fake home full of things that must never be suggested, next to a fixture for
/// every rule, then runs the whole catalog and checks that none of the canaries come back
/// and none of them changed.
@Suite("Catalog-wide canary")
struct CanaryTests {
    @Test func noCanaryIsEverSuggested() async throws {
        let home = try FakeHome()
        let h = home.home
        let catalog = try RuleCatalog.bundled()

        // Personal data, credentials, conversations and app databases.
        var canaries: [URL] = []
        func canary(_ rel: String) throws { canaries.append(try home.file(h.appendingPathComponent(rel), bytes: 4096)) }
        try canary("Documents/Taxes 2026.pdf")
        try canary("Pictures/Photos Library.photoslibrary/database/Photos.sqlite")
        try canary("Desktop/project/node_modules/left-pad/index.js")
        try canary(".ssh/id_ed25519")
        try canary("Developer/app/.env")
        try canary("Library/Keychains/login.keychain-db")
        try canary("Library/Application Support/Google/Chrome/Default/Cookies")
        try canary("Library/Application Support/Firefox/Profiles/x.default/places.sqlite")
        try canary("Library/Safari/History.db")
        try canary("Library/Application Support/Notes/data.sqlite")
        try canary("Library/Messages/chat.db")
        try canary(".claude/projects/-Users-me/session.jsonl")
        try canary(".claude/settings.json")
        try canary(".claude.json")
        try canary(".codex/sessions/2026/11/rollout.jsonl")
        try canary(".codex/auth.json")
        try canary("Library/Application Support/com.openai.chat/conversations-v3/c.data")
        try canary("Library/Application Support/Claude/claude_desktop_config.json")
        try canary("Library/Application Support/Claude/Local Storage/leveldb/000003.log")
        try canary("Library/Application Support/Code/User/settings.json")
        try canary("Library/Mobile Documents/com~apple~CloudDocs/notes.txt")
        try canary(".aws/credentials")
        try canary(".gitconfig")

        // A repository with uncommitted work, and a worktree with unpushed commits.
        let repo = h.appendingPathComponent("Developer/wip")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: repo)
        try canary("Developer/wip/Package.swift")
        try canary("Developer/wip/Sources/main.swift")
        let wt = h.appendingPathComponent(".codex/worktrees/c3/Unpushed")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: wt)
        try canary(".codex/worktrees/c3/Unpushed/Sources/feature.swift")
        try git(["add", "."], in: wt)
        try git(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "wip"], in: wt)

        // A positive fixture for every path rule, so the whole catalog has something to find.
        for rule in catalog.rules where rule.provider == nil {
            for pattern in rule.paths { if let rel = materialize(pattern, rule: rule) { try home.folder(rel) } }
        }

        let before = try fingerprint(canaries)
        let ctx = home.context(git: true, roots: ["Developer", "Desktop", "Documents"])
        let summary = await ScanCoordinator(catalog: catalog, context: ctx).scan()
        #expect(!summary.items.isEmpty)

        let canaryPaths = canaries.map(\.path)
        for item in summary.items {
            for member in item.members where item.isSelectable {
                for c in canaryPaths {
                    #expect(!(c == member.path || c.hasPrefix(member.path + "/")),
                            "\(item.ruleID) would take \(c) via \(member.path)")
                }
            }
        }
        // The unpushed worktree is shown only as protected.
        let wtItems = summary.items.filter { $0.url.path == wt.path }
        #expect(wtItems.allSatisfy { !$0.isSelectable })
        // Nothing was changed by scanning.
        #expect(try fingerprint(canaries) == before)
    }

    private func fingerprint(_ urls: [URL]) throws -> [String] {
        try urls.map { url in
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            return "\(url.path)|\(a[.size] ?? 0)|\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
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
        try #require(p.terminationStatus == 0)
    }
}

/// Fails if any shipping source file (not tests) calls an API that removes or moves files,
/// or starts a process that could. Phase 2 is a dry run; this keeps it one.
@Suite("No removal code")
struct NoRemovalAPITests {
    static let forbidden = [
        "removeItem", "trashItem", "unlink(", "unlinkat(", "rmdir(", "removefile(", "moveItem",
        "replaceItem", "\"/bin/rm\"", "\"rm\"", "\"-delete\"", "rename(", "renamex_np", "truncate(", "copyfile(",
        "FileManager.default.createFile", "NSWorkspace.shared.recycle", "performFileOperation", "\"delete\"",
    ]

    @Test func shippingSourcesHaveNoRemovalCalls() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()  // Tests/ScanEngineTests
            .deletingLastPathComponent().deletingLastPathComponent()           // ScanEngine
            .deletingLastPathComponent().deletingLastPathComponent()           // project root
        let dirs = ["App/Sources"] + ["CleanerCore", "ScanEngine", "RuleCatalog", "SafetyGuard", "DesignSystem"]
            .map { "Packages/\($0)/Sources" }
        var checked = 0
        for dir in dirs {
            let base = root.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                checked += 1
                for token in Self.forbidden {
                    #expect(!text.contains(token), "\(file.lastPathComponent) contains \(token)")
                }
                // C's remove(path) as a free function; collection methods like set.remove(x) are fine.
                #expect(text.range(of: #"(?<![.\w])remove\("#, options: .regularExpression) == nil,
                        "\(file.lastPathComponent) calls remove()")
            }
        }
        #expect(checked >= 20, "found only \(checked) source files under \(root.path)")
    }

    /// Dev mode's plans may only ever name build output, dependencies, caches, simulators and
    /// models: never source, credentials, conversations or work that exists only on this Mac.
    @Test func devModeNeverOffersWorkCredentialsOrConversations() async throws {
        let home = try FakeHome()
        let h = home.home
        var canaries: [URL] = []
        func canary(_ rel: String) throws { canaries.append(try home.file(h.appendingPathComponent(rel), bytes: 4096)) }
        // A project with secrets and source beside its regenerable folders.
        try home.folder("Developer/shop/node_modules", bytes: 2_000_000)
        try canary("Developer/shop/package.json")
        try canary("Developer/shop/.env")
        try canary("Developer/shop/src/index.ts")
        try canary("Developer/shop/credentials.json")
        try canary("Desktop/app/.git/config")
        try canary("Desktop/app/Sources/main.swift")
        // Conversations and credentials of agents and tools.
        try canary(".claude/projects/shop/session.jsonl")
        try canary(".codex/sessions/2026/11/rollout.jsonl")
        try canary(".ssh/id_ed25519")
        try canary(".cache/huggingface/token")
        try canary("Library/Application Support/Claude/claude_desktop_config.json")
        try home.folder(".cache/lm-studio/models/pub/model", bytes: 2_000_000)

        let roots = DevRoots(home: h, projectRoots: [h.appendingPathComponent("Developer"), h.appendingPathComponent("Desktop")])
        let scanner = WorkspaceScanner(roots: roots, gitPath: nil)
        let projects = await scanner.projects()
        #expect(!projects.isEmpty)
        let models = ModelLibrary(home: h).scan()
        // A worktree with unpushed commits, as git would report it.
        let unpushed = WorktreeInfo(url: h.appendingPathComponent(".codex/worktrees/a/shop"), repository: h.appendingPathComponent("Developer/shop"),
                                    origin: .codex, git: GitDetail(changedFiles: 0, unpushedCommits: 2, hasRemote: true),
                                    lastActivity: FakeHome.old, totalSize: 900_000_000,
                                    buildFolders: [RegenerableFolder(url: h.appendingPathComponent(".codex/worktrees/a/shop/node_modules"),
                                                                     kind: .nodeModules, size: 800_000_000, wake: "npm install", downloadEstimate: 0)],
                                    isLocked: false, isMissing: false)
        var oldProjects = projects
        for i in oldProjects.indices { oldProjects[i].lastActivity = FakeHome.old }
        let plan = DevPlan.make(.init(projects: oldProjects, worktrees: [unpushed],
                                      duplicateModels: ModelLibrary.duplicates(models, minimumSize: 1, fingerprint: { _ in "x" })))

        var offered = plan.lines.flatMap(\.paths)
        offered += oldProjects.flatMap { HibernatePlan(project: $0).folders.map(\.url.path) }
        offered += models.map(\.path.path)
        #expect(!offered.isEmpty)
        for path in offered {
            for c in canaries {
                #expect(!(c.path == path || c.path.hasPrefix(path + "/")), "\(path) would include \(c.path)")
            }
        }
        #expect(!plan.lines.contains { $0.id.contains(unpushed.id) }, "unpushed work was offered")
        for c in canaries { #expect(FileManager.default.fileExists(atPath: c.path)) }
    }
}
