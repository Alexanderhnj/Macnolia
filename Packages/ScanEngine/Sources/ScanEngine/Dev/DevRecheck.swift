import Foundation

/// The read-only checks a Dev removal runs again right before each line, on what the disk and
/// git say now rather than what the scan saw. Each returns why the line must be left alone, or
/// nil when it may go on to the Trash (where RemovalService checks the path itself once more).
public struct DevRecheck: Sendable {
    public var gitPath: String?
    public var runner: CommandRunner

    public init(gitPath: String?, runner: CommandRunner = CommandRunner()) {
        self.gitPath = gitPath
        self.runner = runner
    }

    // MARK: Projects (Hibernate)

    /// Hibernating one folder of `project`: the project has no uncommitted changes now and git
    /// does not track anything in the folder.
    public func hibernate(_ folder: URL, of project: ProjectInfo) async -> String? {
        let isRepository = project.isRepository || FS.exists(project.url.appendingPathComponent(".git"))
        guard isRepository else { return nil }
        guard let gitPath else { return "Git is not available to check it again" }
        let reader = GitDetailReader(gitPath: gitPath, runner: runner)
        let git = await reader.detail(of: project.url)
        let inside = folder.standardizedFileURL.path.hasPrefix(project.url.standardizedFileURL.path + "/")
        let tracked = inside ? await reader.trackedFolders(in: project.url, among: [folder]) : []
        return Self.hibernateRefusal(folder: folder, git: git, tracked: tracked)
    }

    /// The decision behind `hibernate`, on git's answers.
    public static func hibernateRefusal(folder: URL, git: GitDetail?, tracked: Set<String>?) -> String? {
        guard let git else { return "Git state could not be read again" }
        if git.changedFiles > 0 {
            return "Now has \(git.changedFiles) uncommitted change\(git.changedFiles == 1 ? "" : "s")"
        }
        guard let tracked else { return "Git could not say whether it tracks this folder" }
        if tracked.contains(folder.path) { return "Git now tracks files in it" }
        return nil
    }

    // MARK: Worktrees (Remove Worktree)

    /// Removing a whole worktree: it is still a checkout of the same repository, and still clean,
    /// merged or pushed, without ignored local files, unlocked and idle.
    public func worktree(_ w: WorktreeInfo, idleDays: Int, now: Date = Date()) async -> String? {
        guard FS.isDirectory(w.url) else { return nil }  // gone: the Trash step says so
        guard let repo = WorkspaceScanner.repository(ofCheckout: w.url),
              repo.standardizedFileURL.path == w.repository.standardizedFileURL.path else {
            return "No longer a worktree of \(w.repositoryName)"
        }
        guard let gitPath else { return "Git is not available to check it again" }
        let reader = GitDetailReader(gitPath: gitPath, runner: runner)
        var fresh = w
        fresh.git = await reader.detail(of: w.url, repository: w.repository)
        if let locked = await reader.worktrees(ofRepository: w.repository)
            .first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == w.url.standardizedFileURL.path })?.isLocked {
            fresh.isLocked = locked
        }
        fresh.lastActivity = [w.lastActivity, fresh.git?.lastCommit].compactMap { $0 }.max()
        return Self.worktreeRefusal(fresh, idleDays: idleDays, now: now)
    }

    /// The decision behind `worktree`: the same rule the screen uses to offer it at all.
    public static func worktreeRefusal(_ w: WorktreeInfo, idleDays: Int, now: Date = Date()) -> String? {
        WorktreePolicy.archive(w, idleDays: idleDays, now: now).reason.map { "Now: \($0)" }
    }

    // MARK: Models

    /// Why a model copy may not go to the Trash by its path, or nil. Ollama tags share blobs, so
    /// only `ollama rm` removes them; a copy whose weights are a kept model's file (a hard link or
    /// a shared blob), or that holds or sits inside a kept model, stays.
    public static func modelRefusal(_ m: ModelEntry, keeping kept: [ModelEntry]) -> String? {
        if let note = m.removalNote { return note }
        let path = m.path.standardizedFileURL.path
        if path.contains("/.ollama/") || m.weightFile?.resolvingSymlinksInPath().path.contains("/.ollama/models/blobs/") == true {
            return "Its weights are an Ollama blob; remove with `ollama rm`"
        }
        let weights = m.weightFile.flatMap(ModelLibrary.fileIdentity)
        for k in kept where k.id != m.id {
            let other = k.path.standardizedFileURL.path
            if other.hasPrefix(path + "/") || path.hasPrefix(other + "/") { return "Holds or sits inside \(k.name), which stays" }
            if let w = weights, k.weightFile.flatMap(ModelLibrary.fileIdentity) == w { return "Shares its weights with \(k.name), which stays" }
        }
        return nil
    }
}

// MARK: Simulators

extension SimulatorPlan {
    /// Why this step may not run now, judged on a fresh read of simctl (`SimulatorScanner`), or
    /// nil. Never a device that is booted (or booting, or shutting down), never a runtime a
    /// device or the installed Xcode still needs.
    public func refusal(now report: SimulatorReport?) -> String? {
        guard let report else { return "Simulators could not be read again" }
        switch self {
        case .shutDown:
            return nil
        case .erase(let d), .removeDevice(let d):
            guard let now = report.devices.first(where: { $0.udid == d.udid }) else { return "It is no longer listed" }
            if now.isBooted { return "It is running now; shut it down first" }
            guard now.state == "Shutdown" else { return "It is \(now.state.lowercased()) now" }
            return nil
        case .removeRuntime(let r):
            guard let now = report.runtimes.first(where: { $0.identifier == r.identifier }) else { return "It is no longer listed" }
            if let reason = now.protectedReason { return reason }
            if report.devices.contains(where: { $0.runtime == now.name }) { return "A simulator still uses it" }
            return nil
        }
    }
}
