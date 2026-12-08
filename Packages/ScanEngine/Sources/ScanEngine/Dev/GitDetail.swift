import Foundation

/// Everything the Dev modules need to know about one git working tree.
public struct GitDetail: Sendable, Hashable {
    public var branch: String?
    public var upstream: String?
    /// Commits ahead of and behind the upstream branch (nil without an upstream).
    public var ahead: Int?
    public var behind: Int?
    /// Files with uncommitted changes, untracked ones included.
    public var changedFiles: Int
    /// Commits that are on no remote at all.
    public var unpushedCommits: Int
    public var hasRemote: Bool
    /// The default branch HEAD is already part of ("main"), when it is.
    public var mergedInto: String?
    public var lastCommit: Date?
    /// Files git ignores that are not known build output (.env, keys, local databases), which
    /// exist only on this Mac. nil when they could not be counted.
    public var ignoredLocalFiles: Int?
    /// A few of their names, for the reason shown.
    public var ignoredExamples: [String]

    public init(branch: String? = nil, upstream: String? = nil, ahead: Int? = nil, behind: Int? = nil, changedFiles: Int = 0,
                unpushedCommits: Int = 0, hasRemote: Bool = true, mergedInto: String? = nil, lastCommit: Date? = nil,
                ignoredLocalFiles: Int? = 0, ignoredExamples: [String] = []) {
        self.branch = branch
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.changedFiles = changedFiles
        self.unpushedCommits = unpushedCommits
        self.hasRemote = hasRemote
        self.mergedInto = mergedInto
        self.lastCommit = lastCommit
        self.ignoredLocalFiles = ignoredLocalFiles
        self.ignoredExamples = ignoredExamples
    }

    /// "3 ignored local files (e.g. .env)", or why they could not be counted; nil when there are none.
    public var ignoredSummary: String? {
        guard let n = ignoredLocalFiles else { return "Ignored local files could not be checked" }
        guard n > 0 else { return nil }
        let names = ignoredExamples.prefix(2).joined(separator: ", ")
        return "\(n) ignored local file\(n == 1 ? "" : "s")" + (names.isEmpty ? "" : " (e.g. \(names))")
    }

    /// Ignored names that are build output or caches, rebuilt by tools; everything else git
    /// ignores counts as a local file worth keeping.
    static let rebuildableIgnored: Set<String> = Set(Providers.buildFolderMarkers.keys).union([
        "DerivedData", "build", "Build", ".gradle", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache",
        ".swiftpm", "xcuserdata", ".DS_Store", ".parcel-cache", ".svelte-kit", ".nuxt", ".expo", ".dart_tool",
        ".angular", ".vite", ".eslintcache", "coverage", ".nyc_output", "Pods", ".cache",
    ])

    /// Parses `git ls-files -o -i --exclude-standard --directory`: one path per line, folders
    /// ending in "/". Returns how many are not build output, and a few of their names.
    public static func parseIgnored(_ output: String) -> (count: Int, examples: [String]) {
        var count = 0
        var examples: [String] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let path = raw.hasSuffix("/") ? raw.dropLast() : raw[...]
            let parts = path.split(separator: "/").map(String.init)
            guard let last = parts.last else { continue }
            if parts.contains(where: rebuildableIgnored.contains) || last.hasSuffix(".pyc") { continue }
            count += 1
            if examples.count < 3 { examples.append(last) }
        }
        return (count, examples)
    }

    public var isClean: Bool { changedFiles == 0 }
    public var isMerged: Bool { mergedInto != nil }
    /// Every commit is on a remote.
    public var isPushed: Bool { hasRemote && unpushedCommits == 0 }
    /// Nothing here exists only on this Mac.
    public var isSafeToLetGo: Bool { isClean && (isMerged || isPushed) && unpushedCommits == 0 }

    /// Plain words, most important first.
    public var summary: String {
        ([branch].compactMap { $0 } + [state]).joined(separator: " · ")
    }

    /// The summary without the branch name.
    public var state: String {
        var parts: [String] = []
        parts.append(changedFiles == 0 ? "clean" : "\(changedFiles) uncommitted")
        if let n = ignoredLocalFiles, n > 0 { parts.append("\(n) ignored local") }
        if let mergedInto { parts.append("merged into \(mergedInto)") }
        if !hasRemote {
            parts.append("no remote")
        } else if unpushedCommits > 0 {
            parts.append("\(unpushedCommits) unpushed")
        } else if mergedInto == nil {
            parts.append("pushed")
        }
        if let ahead, let behind, ahead + behind > 0 { parts.append("↑\(ahead) ↓\(behind)") }
        return parts.joined(separator: " · ")
    }

    /// Parses `git status --porcelain=v2 --branch`.
    public static func parseStatusV2(_ output: String) -> (branch: String?, upstream: String?, ahead: Int?, behind: Int?, changed: Int) {
        var branch: String?, upstream: String?, ahead: Int?, behind: Int?
        var changed = 0
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("# branch.head ") {
                let head = String(line.dropFirst("# branch.head ".count))
                branch = head == "(detached)" ? "detached" : head
            } else if line.hasPrefix("# branch.upstream ") {
                upstream = String(line.dropFirst("# branch.upstream ".count))
            } else if line.hasPrefix("# branch.ab ") {
                for part in line.dropFirst("# branch.ab ".count).split(separator: " ") {
                    if part.hasPrefix("+") { ahead = Int(part.dropFirst()) }
                    if part.hasPrefix("-") { behind = Int(part.dropFirst()) }
                }
            } else if line.hasPrefix("#") || line.hasPrefix("!") {
                continue
            } else {
                changed += 1
            }
        }
        return (branch, upstream, ahead, behind, changed)
    }
}

/// One entry of `git worktree list --porcelain`.
public struct WorktreeEntry: Sendable, Hashable {
    public var path: String
    public var head: String?
    public var branch: String?
    public var isMain: Bool
    public var isDetached: Bool
    public var isLocked: Bool
    public var isPrunable: Bool
    public var isBare: Bool

    public static func parseList(_ output: String) -> [WorktreeEntry] {
        var out: [WorktreeEntry] = []
        var current: WorktreeEntry?
        func flush() {
            if let c = current { out.append(c) }
            current = nil
        }
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("worktree ") {
                flush()
                current = WorktreeEntry(path: String(line.dropFirst(9)), head: nil, branch: nil, isMain: out.isEmpty,
                                        isDetached: false, isLocked: false, isPrunable: false, isBare: false)
            } else if line.hasPrefix("HEAD ") {
                current?.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                current?.branch = String(line.dropFirst(7)).replacingOccurrences(of: "refs/heads/", with: "")
            } else if line == "detached" {
                current?.isDetached = true
            } else if line.hasPrefix("locked") {
                current?.isLocked = true
            } else if line.hasPrefix("prunable") {
                current?.isPrunable = true
            } else if line == "bare" {
                current?.isBare = true
            }
        }
        flush()
        return out
    }

    /// A worktree's `.git` file says where its repository is: "gitdir: /repo/.git/worktrees/name".
    public static func repository(fromGitFile contents: String) -> URL? {
        guard let line = contents.split(separator: "\n").first(where: { $0.hasPrefix("gitdir: ") }) else { return nil }
        let gitdir = String(line.dropFirst("gitdir: ".count)).trimmingCharacters(in: .whitespaces)
        guard let range = gitdir.range(of: "/.git/worktrees/") else { return nil }
        return URL(fileURLWithPath: String(gitdir[..<range.lowerBound]))
    }
}

/// Reads git state without writing: optional locks off, no fsmonitor, no prompts.
public actor GitDetailReader {
    private let git: String
    private let runner: CommandRunner
    private var defaultBranch: [String: String?] = [:]

    public init(gitPath: String, runner: CommandRunner = CommandRunner()) {
        self.git = gitPath
        self.runner = runner
    }

    private func run(_ dir: URL, _ args: [String]) async throws -> String {
        try await runner.run(git, ["-C", dir.path] + GitInspector.safeConfig + args, environment: GitInspector.env)
    }

    public func worktrees(ofRepository repo: URL) async -> [WorktreeEntry] {
        guard let out = try? await run(repo, ["worktree", "list", "--porcelain"]) else { return [] }
        return WorktreeEntry.parseList(out)
    }

    public func detail(of dir: URL, repository: URL? = nil) async -> GitDetail? {
        guard let status = try? await run(dir, ["status", "--porcelain=v2", "--branch", "--untracked-files=normal"]) else { return nil }
        let parsed = GitDetail.parseStatusV2(status)
        let remotes = (try? await run(dir, ["remote"])) ?? ""
        let hasRemote = !remotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var unpushed = 0
        if hasRemote {
            let count = try? await run(dir, ["rev-list", "--count", "HEAD", "--not", "--remotes"])
            unpushed = Int(count?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? Int.max
        } else {
            let count = try? await run(dir, ["rev-list", "--count", "HEAD"])
            unpushed = Int(count?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        }
        let when = (try? await run(dir, ["log", "-1", "--format=%ct"]))
            .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .map { Date(timeIntervalSince1970: $0) }
        var merged: String?
        if let base = await defaultBranch(of: repository ?? dir), parsed.branch != base.components(separatedBy: "/").last {
            // Exit status 0 means HEAD is already contained in the default branch.
            if (try? await run(dir, ["merge-base", "--is-ancestor", "HEAD", base])) != nil {
                merged = base.components(separatedBy: "/").last
            }
        }
        let ignored = (try? await run(dir, Self.ignoredArguments)).map(GitDetail.parseIgnored)
        return GitDetail(branch: parsed.branch, upstream: parsed.upstream, ahead: parsed.ahead, behind: parsed.behind,
                         changedFiles: parsed.changed, unpushedCommits: unpushed, hasRemote: hasRemote,
                         mergedInto: merged, lastCommit: when, ignoredLocalFiles: ignored?.count,
                         ignoredExamples: ignored?.examples ?? [])
    }

    /// Lists what git ignores, folders as one entry each.
    static let ignoredArguments = ["-c", "core.quotePath=false", "ls-files", "-o", "-i", "--exclude-standard", "--directory"]

    /// Which of `folders` (inside `dir`) hold files git tracks, so they are someone's work and
    /// not build output. nil when git could not say.
    public func trackedFolders(in dir: URL, among folders: [URL]) async -> Set<String>? {
        let base = dir.standardizedFileURL.path
        let rel = folders.compactMap { f -> (String, String)? in
            let p = f.standardizedFileURL.path
            guard p.hasPrefix(base + "/") else { return nil }
            return (String(p.dropFirst(base.count + 1)), f.path)
        }
        guard !rel.isEmpty else { return [] }
        guard let out = try? await run(dir, ["-c", "core.quotePath=false", "ls-files", "--"] + rel.map(\.0)) else { return nil }
        let lines = out.split(separator: "\n").map(String.init)
        return Set(rel.filter { r in lines.contains { $0 == r.0 || $0.hasPrefix(r.0 + "/") } }.map(\.1))
    }

    /// origin/HEAD when set, else the first of main, master, trunk, develop that exists.
    private func defaultBranch(of repo: URL) async -> String? {
        if let cached = defaultBranch[repo.path] { return cached }
        var found: String?
        if let head = try? await run(repo, ["rev-parse", "--abbrev-ref", "origin/HEAD"]) {
            let name = head.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name != "origin/HEAD" { found = name }
        }
        if found == nil {
            for name in ["origin/main", "main", "origin/master", "master", "trunk", "develop"] {
                if (try? await run(repo, ["rev-parse", "--verify", "--quiet", name])) != nil { found = name; break }
            }
        }
        defaultBranch[repo.path] = found
        return found
    }
}
