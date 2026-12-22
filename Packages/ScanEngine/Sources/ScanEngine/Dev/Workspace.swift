import Darwin
import Foundation

/// Where the Dev modules look for code.
public struct DevRoots: Sendable {
    public var home: URL
    /// Folders searched for projects and repositories (Desktop, Developer, Codex projects by default).
    public var projectRoots: [URL]
    /// Folders where agents and tools keep their own worktrees.
    public var agentRoots: [URL]
    /// Folders never entered (Desktop, Documents and Downloads without Full Disk Access, so macOS
    /// never asks). Repositories and worktrees inside them are skipped, and git is not run there.
    public var blocked: [URL]

    public init(home: URL, projectRoots: [URL]? = nil, agentRoots: [URL]? = nil, blocked: [URL] = []) {
        self.home = home
        self.blocked = blocked
        self.projectRoots = (projectRoots ?? Self.defaultProjectRoots(home: home))
        self.agentRoots = agentRoots ?? Self.defaultAgentRoots(home: home)
    }

    /// The folders macOS asks about before an app may look inside.
    public static func consentFolders(home: URL) -> [URL] {
        ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) }
    }

    public func isBlocked(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return blocked.contains { path == $0.standardizedFileURL.path || path.hasPrefix($0.standardizedFileURL.path + "/") }
    }

    /// Project roots that may be entered.
    public var searchableRoots: [URL] { projectRoots.filter { !isBlocked($0) } }

    public static func defaultProjectRoots(home: URL) -> [URL] {
        ["Desktop", "Developer", "Codex projects", "Projects", "Code", "code", "src", "dev", "Sites"]
            .map { home.appendingPathComponent($0) }
    }

    public static func defaultAgentRoots(home: URL) -> [URL] {
        [".codex/worktrees", ".codex-workspaces", ".claude/worktrees", "conductor/workspaces", ".cursor/worktrees",
         ".t3/worktrees"]
            .map { home.appendingPathComponent($0) }
    }
}

/// What a code folder is built with, from the files at its root.
public enum Toolchain: String, Sendable, CaseIterable, Hashable {
    case swift = "Swift", xcode = "Xcode", node = "Node", bun = "Bun", deno = "Deno", python = "Python", rust = "Rust"
    case go = "Go", ruby = "Ruby", gradle = "Gradle", flutter = "Flutter", docker = "Docker"

    static func detect(in dir: URL) -> [Toolchain] {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        var out: [Toolchain] = []
        if names.contains("Package.swift") { out.append(.swift) }
        if names.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) || names.contains("project.yml") { out.append(.xcode) }
        if names.contains("bun.lockb") || names.contains("bun.lock") { out.append(.bun) }
        else if names.contains("package.json") { out.append(.node) }
        if names.contains("deno.json") || names.contains("deno.jsonc") { out.append(.deno) }
        if names.contains("pyproject.toml") || names.contains("requirements.txt") || names.contains("setup.py") || names.contains("Pipfile") { out.append(.python) }
        if names.contains("Cargo.toml") { out.append(.rust) }
        if names.contains("go.mod") { out.append(.go) }
        if names.contains("Gemfile") { out.append(.ruby) }
        if names.contains("build.gradle") || names.contains("build.gradle.kts") { out.append(.gradle) }
        if names.contains("pubspec.yaml") { out.append(.flutter) }
        if names.contains("Dockerfile") || names.contains("docker-compose.yml") || names.contains("compose.yaml") { out.append(.docker) }
        return out
    }

    static let markerFiles: Set<String> = ["Package.swift", "package.json", "Cargo.toml", "pyproject.toml", "requirements.txt",
                                           "go.mod", "Gemfile", "build.gradle", "build.gradle.kts", "pubspec.yaml", "deno.json",
                                           "project.yml"]
}

/// A folder inside a project that its tools rebuild or download again.
public struct RegenerableFolder: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case nodeModules = "node_modules", swiftBuild = ".build", cargoTarget = "target", pythonVenv = ".venv"
        case nextBuild = ".next", distOutput = "dist", turboCache = ".turbo", derivedData = "DerivedData"
    }

    public var id: String { url.path }
    public var url: URL
    public var kind: Kind
    public var size: Int64
    /// The command that brings it back.
    public var wake: String
    /// Roughly what waking downloads (0 when it rebuilds locally).
    public var downloadEstimate: Int64

    public init(url: URL, kind: Kind, size: Int64, wake: String, downloadEstimate: Int64) {
        self.url = url
        self.kind = kind
        self.size = size
        self.wake = wake
        self.downloadEstimate = downloadEstimate
    }

    /// The wake step and download estimate for a folder of this kind beside these files.
    /// Downloads are estimates: installed packages take about 2.5 times their download size.
    public static func make(_ url: URL, size: Int64) -> RegenerableFolder? {
        let parent = url.deletingLastPathComponent()
        let has: (String) -> Bool = { FS.exists(parent.appendingPathComponent($0)) }
        let ratio = 0.4
        switch url.lastPathComponent {
        case "node_modules":
            let cmd = has("bun.lockb") || has("bun.lock") ? "bun install"
                : has("pnpm-lock.yaml") ? "pnpm install" : has("yarn.lock") ? "yarn install" : "npm install"
            return .init(url: url, kind: .nodeModules, size: size, wake: cmd, downloadEstimate: Int64(Double(size) * ratio))
        case ".venv":
            let cmd = has("uv.lock") ? "uv sync" : has("poetry.lock") ? "poetry install"
                : has("requirements.txt") ? "pip install -r requirements.txt" : "pip install -e ."
            return .init(url: url, kind: .pythonVenv, size: size, wake: cmd, downloadEstimate: Int64(Double(size) * ratio))
        case ".build":
            return .init(url: url, kind: .swiftBuild, size: size, wake: "swift build", downloadEstimate: Int64(Double(size) * 0.1))
        case "target":
            return .init(url: url, kind: .cargoTarget, size: size, wake: "cargo build", downloadEstimate: 0)
        case ".next":
            return .init(url: url, kind: .nextBuild, size: size, wake: "npm run build", downloadEstimate: 0)
        case "dist":
            return .init(url: url, kind: .distOutput, size: size, wake: "npm run build", downloadEstimate: 0)
        case ".turbo":
            return .init(url: url, kind: .turboCache, size: size, wake: "Rebuilt by the next turbo run", downloadEstimate: 0)
        default:
            return nil
        }
    }
}

/// One project: a git repository or a folder with a build file at its root.
public struct ProjectInfo: Sendable, Identifiable, Hashable {
    public var id: String { url.path }
    public var url: URL
    public var name: String
    public var toolchains: [Toolchain]
    /// Everything inside the folder.
    public var totalSize: Int64
    /// Build output and dependencies inside the folder, plus Xcode's DerivedData for it.
    public var regenerable: [RegenerableFolder]
    public var lastActivity: Date?
    public var git: GitDetail?
    public var isRepository: Bool

    public var regenerableSize: Int64 { regenerable.reduce(0) { $0 + $1.size } }
    /// What is left after hibernating: the work itself.
    public var sourceSize: Int64 {
        max(0, totalSize - regenerable.filter { $0.kind != .derivedData }.reduce(0) { $0 + $1.size })
    }

    /// The one idle rule for every Dev screen and plan: untouched for `days` or more. With no
    /// activity found, a project is not idle: unknown is never treated as unused.
    public static func isIdle(lastActivity: Date?, days: Int, now: Date = Date()) -> Bool {
        guard let lastActivity else { return false }
        return now.timeIntervalSince(lastActivity) >= TimeInterval(days) * 86_400
    }

    public func isIdle(days: Int, now: Date = Date()) -> Bool {
        Self.isIdle(lastActivity: lastActivity, days: days, now: now)
    }
}

/// Whether a project may be hibernated at all. Work git has not recorded is never touched:
/// uncommitted changes, or a repository whose state could not be read.
public enum HibernatePolicy {
    public static func protection(_ p: ProjectInfo) -> String? {
        if p.isRepository {
            guard let g = p.git else { return "Git state could not be read" }
            if g.changedFiles > 0 { return "\(g.changedFiles) uncommitted change\(g.changedFiles == 1 ? "" : "s")" }
        }
        if HibernatePlan(project: p).frees == 0 { return "Nothing here rebuilds itself" }
        return nil
    }
}

/// Hibernate: strip what rebuilds, keep every source file, and say what waking costs.
public struct HibernatePlan: Sendable, Hashable {
    public var project: ProjectInfo
    public var folders: [RegenerableFolder]
    public var frees: Int64 { folders.reduce(0) { $0 + $1.size } }
    public var downloadEstimate: Int64 { folders.reduce(0) { $0 + $1.downloadEstimate } }
    /// The commands to run, in order, each once.
    public var wakeSteps: [String] {
        var seen: Set<String> = []
        return folders.map(\.wake).filter { seen.insert($0).inserted }
    }

    public init(project: ProjectInfo) {
        self.project = project
        // Only folders of a known kind, beside the file that proves what they are, inside the
        // project or in DerivedData. Nothing else is ever part of the plan.
        self.folders = project.regenerable.filter { f in
            f.kind == .derivedData || f.url.path.hasPrefix(project.url.path + "/")
        }
    }
}

/// A worktree checked out beside its repository, often by an agent.
public struct WorktreeInfo: Sendable, Identifiable, Hashable {
    public enum Origin: String, Sendable, Hashable {
        case codex = "Codex", claude = "Claude", conductor = "Conductor", cursor = "Cursor", folder = "Worktree"
    }

    public var id: String { url.path }
    public var url: URL
    public var repository: URL
    public var origin: Origin
    public var git: GitDetail?
    public var lastActivity: Date?
    public var totalSize: Int64
    public var buildFolders: [RegenerableFolder]
    public var isLocked: Bool
    /// git thinks the folder is gone.
    public var isMissing: Bool

    public var buildSize: Int64 { buildFolders.reduce(0) { $0 + $1.size } }
    public var repositoryName: String { repository.lastPathComponent }

    public static func origin(of url: URL) -> Origin {
        let p = url.path
        if p.contains("/.codex/") || p.contains("/.codex-workspaces/") { return .codex }
        if p.contains("/.claude/worktrees/") || p.contains("/.claude-worktrees/") { return .claude }
        if p.contains("/conductor/") { return .conductor }
        if p.contains("/.cursor/") { return .cursor }
        return .folder
    }
}

/// The rules for what may be offered for a worktree. Unpushed or uncommitted work is protected
/// and can never be selected; build data of merged or pushed worktrees is offered however
/// recently they were used, since nothing in it is unique.
public enum WorktreePolicy {
    public enum Verdict: Sendable, Hashable {
        case allowed
        case protected(String)

        public var isAllowed: Bool { self == .allowed }
        public var reason: String? { if case .protected(let r) = self { r } else { nil } }
    }

    public static func protection(_ w: WorktreeInfo) -> String? {
        guard let g = w.git else { return "Git state could not be read" }
        if g.changedFiles > 0 { return "\(g.changedFiles) uncommitted change\(g.changedFiles == 1 ? "" : "s")" }
        if g.unpushedCommits > 0 {
            return g.unpushedCommits == Int.max ? "Commits could not be checked"
                : "\(g.unpushedCommits) commit\(g.unpushedCommits == 1 ? "" : "s") only on this Mac"
        }
        if !g.hasRemote && g.mergedInto == nil { return "No remote and not merged" }
        if !(g.isMerged || g.isPushed) { return "Not merged or pushed" }
        return nil
    }

    public static func clearBuildData(_ w: WorktreeInfo) -> Verdict {
        if let reason = protection(w) { return .protected(reason) }
        return w.buildSize > 0 ? .allowed : .protected("No build data")
    }

    /// Removing the whole checkout also needs it unused for `idleDays` (unknown use counts as
    /// recent) and no ignored local files (.env, keys, local databases) that exist only here.
    public static func archive(_ w: WorktreeInfo, idleDays: Int = 30, now: Date = Date()) -> Verdict {
        if let reason = protection(w) { return .protected(reason) }
        if w.isLocked { return .protected("Locked by git") }
        if let ignored = w.git?.ignoredSummary { return .protected(ignored) }
        guard let last = w.lastActivity else { return .protected("Last use unknown") }
        if !ProjectInfo.isIdle(lastActivity: last, days: idleDays, now: now) {
            let days = max(0, Int(now.timeIntervalSince(last) / 86_400))
            return .protected(days == 0 ? "Used today" : "Used \(days) day\(days == 1 ? "" : "s") ago")
        }
        return .allowed
    }
}

/// Finds projects and worktrees. Reads names, sizes and git metadata only; never opens a file
/// of the user's work.
public struct WorkspaceScanner: Sendable {
    public var roots: DevRoots
    public var gitPath: String?
    public var runner: CommandRunner
    public var derivedData: URL

    public init(roots: DevRoots, gitPath: String?, runner: CommandRunner = CommandRunner(), derivedData: URL? = nil) {
        self.roots = roots
        self.gitPath = gitPath
        self.runner = runner
        self.derivedData = derivedData ?? roots.home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
    }

    /// Code folders under the project roots: repositories (a .git folder), worktree checkouts
    /// (a .git file) and plain projects (a build file at the root).
    public struct Found: Sendable {
        public var repositories: [URL] = []
        public var checkouts: [URL] = []
        public var plainProjects: [URL] = []
    }

    public static func find(under root: URL, maxDepth: Int = 5) -> Found {
        var found = Found()
        guard FS.isDirectory(root), let r = strdup(root.path) else { return found }
        defer { free(r) }
        var argv: [UnsafeMutablePointer<CChar>?] = [r, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR | FTS_NOSTAT, nil) else { return found }
        defer { fts_close(fts) }
        while let e = fts_read(fts) {
            if Task.isCancelled { break }
            guard Int32(e.pointee.fts_info) == FTS_D else { continue }
            let level = Int(e.pointee.fts_level)
            let name = String(cString: e.pointee.fts_name_ptr)
            let url = URL(fileURLWithPath: String(cString: e.pointee.fts_path))
            if level > 0 && (skipNames.contains(name) || name.hasPrefix(".") || name.hasSuffix(".app")
                || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")) {
                fts_set(fts, e, FTS_SKIP)
                continue
            }
            if let st = FS.lstatInfo(url.path), st.st_flags & DirectorySizer.datalessFlag != 0 {
                fts_set(fts, e, FTS_SKIP)
                continue
            }
            if level > 0 {
                let git = url.appendingPathComponent(".git")
                if let st = FS.lstatInfo(git.path) {
                    if (st.st_mode & S_IFMT) == S_IFDIR { found.repositories.append(url) } else { found.checkouts.append(url) }
                    fts_set(fts, e, FTS_SKIP)
                    continue
                }
                if Toolchain.markerFiles.contains(where: { FS.exists(url.appendingPathComponent($0)) })
                    || ((try? FileManager.default.contentsOfDirectory(atPath: url.path))?.contains { $0.hasSuffix(".xcodeproj") } ?? false) {
                    found.plainProjects.append(url)
                    fts_set(fts, e, FTS_SKIP)
                    continue
                }
            }
            if level >= maxDepth { fts_set(fts, e, FTS_SKIP) }
        }
        return found
    }

    static let skipNames: Set<String> = Providers.heavyNames.union(["node_modules", "Library", "Applications", "Pictures",
                                                                    "Movies", "Music", "target", "dist"])

    /// Xcode DerivedData folders by the workspace they belong to (from each folder's info.plist).
    public func derivedDataByWorkspace() -> [(workspace: String, url: URL)] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: derivedData.path) else { return [] }
        return names.compactMap { name in
            let dir = derivedData.appendingPathComponent(name)
            guard let data = FileManager.default.contents(atPath: dir.appendingPathComponent("info.plist").path),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let ws = plist["WorkspacePath"] as? String else { return nil }
            return (ws, dir)
        }
    }

    static func regenerable(in dir: URL, derived: [(workspace: String, url: URL)]) -> [RegenerableFolder] {
        var out = Providers.findBuildFolders(in: dir, maxDepth: 6).compactMap { url in
            RegenerableFolder.make(url, size: DirectorySizer().measure(url).allocated.bytes)
        }
        for d in derived where d.workspace.hasPrefix(dir.path + "/") {
            out.append(RegenerableFolder(url: d.url, kind: .derivedData, size: DirectorySizer().measure(d.url).allocated.bytes,
                                         wake: "Build in Xcode", downloadEstimate: 0))
        }
        return out.filter { $0.size > 0 }.sorted { $0.size > $1.size }
    }

    /// Folders that hold files git tracks are someone's work (a committed `dist`, a vendored
    /// `target`), not build output, so they leave the list. When git cannot say, only the kinds
    /// that are never committed in practice stay.
    static func withoutTracked(_ folders: [RegenerableFolder], in dir: URL, reader: GitDetailReader) async -> [RegenerableFolder] {
        let inside = folders.filter { $0.kind != .derivedData }
        guard !inside.isEmpty else { return folders }
        guard let tracked = await reader.trackedFolders(in: dir, among: inside.map(\.url)) else {
            let neverCommitted: Set<RegenerableFolder.Kind> = [.nodeModules, .swiftBuild, .pythonVenv, .turboCache, .derivedData]
            return folders.filter { neverCommitted.contains($0.kind) }
        }
        return folders.filter { !tracked.contains($0.url.path) }
    }

    public func projects() async -> [ProjectInfo] {
        var folders: [(URL, Bool)] = []
        for root in roots.searchableRoots {
            let f = Self.find(under: root)
            folders += f.repositories.map { ($0, true) } + f.plainProjects.map { ($0, false) }
        }
        let derived = derivedDataByWorkspace()
        let reader = gitPath.map { GitDetailReader(gitPath: $0, runner: runner) }
        return await withTaskGroup(of: ProjectInfo?.self) { group in
            var out: [ProjectInfo] = []
            var iterator = folders.makeIterator()
            func add(_ item: (URL, Bool)) {
                group.addTask {
                    let (url, isRepo) = item
                    if Task.isCancelled { return nil }
                    let total = await DirectorySizer().measure(url).allocated.bytes
                    var regen = Self.regenerable(in: url, derived: derived)
                    if isRepo, let reader { regen = await Self.withoutTracked(regen, in: url, reader: reader) }
                    let git = isRepo ? await reader?.detail(of: url) : nil
                    let touched = FS.newestActivity(in: url, skipping: Set(Providers.buildFolderMarkers.keys))
                    let last = [touched, git?.lastCommit].compactMap { $0 }.max()
                    return ProjectInfo(url: url, name: url.lastPathComponent, toolchains: Toolchain.detect(in: url),
                                       totalSize: total, regenerable: regen, lastActivity: last, git: git, isRepository: isRepo)
                }
            }
            for _ in 0..<4 { if let next = iterator.next() { add(next) } }
            for await result in group {
                if let result { out.append(result) }
                if let next = iterator.next() { add(next) }
            }
            return out.sorted { $0.totalSize > $1.totalSize }
        }
    }

    public func worktrees() async -> [WorktreeInfo] {
        guard let gitPath else { return [] }
        let reader = GitDetailReader(gitPath: gitPath, runner: runner)
        var repos: Set<URL> = []
        for root in roots.searchableRoots {
            let f = Self.find(under: root)
            repos.formUnion(f.repositories.map(\.standardizedFileURL))
            for checkout in f.checkouts {
                if let repo = Self.repository(ofCheckout: checkout) { repos.insert(repo.standardizedFileURL) }
            }
        }
        for root in roots.agentRoots where FS.isDirectory(root) {
            // Agent folders hold checkouts one or two levels down.
            for level1 in FS.childDirectories(root) ?? [] {
                for dir in [level1] + (FS.childDirectories(level1) ?? []) {
                    if let repo = Self.repository(ofCheckout: dir) { repos.insert(repo.standardizedFileURL) }
                }
            }
        }
        var entries: [(WorktreeEntry, URL)] = []
        for repo in repos.sorted(by: { $0.path < $1.path }) where !roots.isBlocked(repo) {
            for e in await reader.worktrees(ofRepository: repo)
            where !e.isMain && !e.isBare && !roots.isBlocked(URL(fileURLWithPath: e.path)) {
                entries.append((e, repo))
            }
        }
        let derived = derivedDataByWorkspace()
        return await withTaskGroup(of: WorktreeInfo.self) { group in
            var out: [WorktreeInfo] = []
            var iterator = entries.makeIterator()
            func add(_ item: (WorktreeEntry, URL)) {
                group.addTask {
                    let (e, repo) = item
                    let url = URL(fileURLWithPath: e.path)
                    let exists = FS.isDirectory(url)
                    let git = exists ? await reader.detail(of: url, repository: repo) : nil
                    let total = exists ? await DirectorySizer().measure(url).allocated.bytes : 0
                    let build = exists ? await Self.withoutTracked(Self.regenerable(in: url, derived: derived), in: url, reader: reader) : []
                    let touched = exists ? FS.newestActivity(in: url, skipping: Set(Providers.buildFolderMarkers.keys), maxDepth: 2) : nil
                    return WorktreeInfo(url: url, repository: repo, origin: WorktreeInfo.origin(of: url), git: git,
                                        lastActivity: [touched, git?.lastCommit].compactMap { $0 }.max(), totalSize: total,
                                        buildFolders: build, isLocked: e.isLocked, isMissing: !exists || e.isPrunable)
                }
            }
            for _ in 0..<4 { if let next = iterator.next() { add(next) } }
            for await result in group {
                out.append(result)
                if let next = iterator.next() { add(next) }
            }
            return out.sorted { $0.totalSize > $1.totalSize }
        }
    }

    static func repository(ofCheckout dir: URL) -> URL? {
        let gitFile = dir.appendingPathComponent(".git")
        guard let st = FS.lstatInfo(gitFile.path), (st.st_mode & S_IFMT) == S_IFREG, st.st_size < 4096,
              let data = FileManager.default.contents(atPath: gitFile.path) else { return nil }
        return WorktreeEntry.repository(fromGitFile: String(decoding: data, as: UTF8.self))
    }
}

extension WorktreeInfo {
    /// The branch names a worktree best; agents nest checkouts as <id>/<repo>, so fall back to
    /// the folder that differs from the repository name.
    public var displayName: String {
        if let branch = git?.branch, branch != "detached" { return branch }
        let name = url.lastPathComponent
        let folder = name == repositoryName ? url.deletingLastPathComponent().lastPathComponent : name
        return git?.branch == "detached" ? "\(folder) (detached)" : folder
    }
}
