import Foundation

/// The state of a git working tree, in plain words.
public struct GitState: Sendable, Hashable {
    public var branch: String?
    public var changedFiles: Int
    public var unpushedCommits: Int
    public var hasRemote: Bool
    /// Ignored files that are not build output (.env, keys, local databases): they exist only here.
    public var ignoredLocalFiles: Int = 0

    public var isCleanAndPushed: Bool { changedFiles == 0 && unpushedCommits == 0 && hasRemote && ignoredLocalFiles == 0 }

    public var summary: String {
        var parts: [String] = []
        if let branch { parts.append(branch) }
        parts.append(changedFiles == 0 ? "clean" : "\(changedFiles) uncommitted change\(changedFiles == 1 ? "" : "s")")
        if ignoredLocalFiles > 0 { parts.append("\(ignoredLocalFiles) ignored local file\(ignoredLocalFiles == 1 ? "" : "s")") }
        if !hasRemote {
            parts.append("no remote")
        } else {
            parts.append(unpushedCommits == 0 ? "pushed" : "\(unpushedCommits) unpushed commit\(unpushedCommits == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    /// Parses `git status --porcelain=v1 --branch`.
    static func parseStatus(_ output: String) -> (branch: String?, changed: Int) {
        var branch: String?
        var changed = 0
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.hasPrefix("## ") else { changed += 1; continue }
            var rest = String(line.dropFirst(3))
            if rest.hasPrefix("No commits yet on ") { rest = String(rest.dropFirst("No commits yet on ".count)) }
            if rest.hasPrefix("HEAD (no branch)") { branch = "detached"; continue }
            if let dots = rest.range(of: "...") { rest = String(rest[..<dots.lowerBound]) }
            branch = rest.split(separator: " ").first.map(String.init)
        }
        return (branch, changed)
    }
}

/// Asks git about a working tree without ever writing to it:
/// optional locks are off, so even `git status` leaves the index alone.
public actor GitInspector {
    private let git: String
    private let runner: CommandRunner
    private var cache: [String: GitState?] = [:]

    public init(gitPath: String, runner: CommandRunner) {
        self.git = gitPath
        self.runner = runner
    }

    static let env = ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_PAGER": "cat"]
    static let safeConfig = ["-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false"]

    public func state(of dir: URL) async -> GitState? {
        if let cached = cache[dir.path] { return cached }
        let result = await read(dir)
        cache[dir.path] = result
        return result
    }

    /// One `git status --porcelain=v2 --branch` gives the branch, changes, ignored local files
    /// and, when the branch tracks a remote one, what is not pushed. Only branches without an
    /// upstream need two more questions.
    private func read(_ dir: URL) async -> GitState? {
        let base = ["-C", dir.path] + Self.safeConfig
        guard let status = try? await runner.run(git, base + Self.statusArguments, environment: Self.env) else { return nil }
        let parsed = Self.parseStatusV2(status)
        var hasRemote = parsed.upstream != nil
        var unpushed = parsed.ahead ?? 0
        if parsed.upstream == nil || parsed.ahead == nil {
            let remotes = (try? await runner.run(git, base + ["remote"], environment: Self.env)) ?? ""
            hasRemote = !remotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let args = hasRemote ? ["rev-list", "--count", "HEAD", "--not", "--remotes"] : ["rev-list", "--count", "HEAD"]
            let count = try? await runner.run(git, base + args, environment: Self.env)
            unpushed = Int(count?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? (hasRemote ? Int.max : 0)
        }
        return GitState(branch: parsed.branch, changedFiles: parsed.changed, unpushedCommits: unpushed, hasRemote: hasRemote,
                        ignoredLocalFiles: GitDetail.parseIgnored(parsed.ignored.joined(separator: "\n")).count)
    }

    static let statusArguments = ["-c", "core.quotePath=false", "status", "--porcelain=v2", "--branch",
                                  "--untracked-files=normal", "--ignored=traditional"]

    /// The parts of `git status --porcelain=v2 --branch --ignored` this needs.
    static func parseStatusV2(_ output: String) -> (branch: String?, upstream: String?, ahead: Int?, changed: Int, ignored: [String]) {
        let v2 = GitDetail.parseStatusV2(output)
        let ignored = output.split(separator: "\n").filter { $0.hasPrefix("! ") }.map { String($0.dropFirst(2)) }
        return (v2.branch, v2.upstream, v2.upstream == nil ? nil : v2.ahead, v2.changed, ignored)
    }
}
