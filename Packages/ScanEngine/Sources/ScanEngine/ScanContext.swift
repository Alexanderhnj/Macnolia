import CleanerCore
import Foundation
import RuleCatalog

/// Everything a scan needs to know about the Mac it runs on. Built once per scan,
/// injectable so every rule can be tested against a fake home.
public struct ScanContext: Sendable {
    public var home: URL
    public var userCacheDir: URL?
    /// Bundle id -> display name of apps running when the scan started.
    public var runningApps: [String: String]
    /// Bundle id -> display name of installed apps, looked up on demand.
    public var appName: @Sendable (String) -> String?
    /// Folders searched for project build folders.
    public var projectRoots: [URL]
    /// Override for the project idle limit (days). nil uses each rule's value.
    public var projectIdleDays: Int?
    /// Where to look for tools. Empty disables commands (tests).
    public var xcrunPath: String?
    public var gitPath: String?
    public var dockerPath: String?
    /// Xcode's custom DerivedData location, if set in its preferences.
    public var xcodeCustomDerivedData: URL?
    public var now: Date
    public var commands: CommandRunner
    /// Whether Launch Services knows an app with this bundle id anywhere but the Trash.
    /// Defaults to yes, so nothing counts as removed unless a test or the live context says so.
    public var isKnownApp: @Sendable (String) -> Bool = { _ in true }
    /// The app (bundle id, name) whose data folder in Application Support has this name.
    public var appForFolder: @Sendable (String) -> (id: String, name: String)? = { _ in nil }
    /// Sandboxed apps' containers are read only with Full Disk Access; without it macOS asks.
    public var fullDiskAccess = false
    public var exceptions: CacheExceptions = .bundled
    /// The shared temporary folder. Nil (the default) leaves it out, so tests never look at the real one.
    public var tempDir: URL?

    public init(home: URL, userCacheDir: URL? = PathExpander.systemUserCacheDir(), runningApps: [String: String] = [:],
                appName: @escaping @Sendable (String) -> String? = { _ in nil }, projectRoots: [URL]? = nil,
                projectIdleDays: Int? = nil, xcrunPath: String? = nil, gitPath: String? = nil, dockerPath: String? = nil,
                xcodeCustomDerivedData: URL? = nil, now: Date = Date(), commands: CommandRunner = CommandRunner()) {
        self.home = home
        self.userCacheDir = userCacheDir
        self.runningApps = runningApps
        self.appName = appName
        self.projectRoots = projectRoots ?? Self.defaultProjectRoots(home: home)
        self.projectIdleDays = projectIdleDays
        self.xcrunPath = xcrunPath
        self.gitPath = gitPath
        self.dockerPath = dockerPath
        self.xcodeCustomDerivedData = xcodeCustomDerivedData
        self.now = now
        self.commands = commands
    }

    public static func defaultProjectRoots(home: URL) -> [URL] {
        // Desktop and Documents are left out: the never-touch list protects them, so a
        // search there could only find things that would be refused. The folders where agents
        // keep their working copies are searched too: each copy has its own dependencies.
        ["Developer", "Codex projects", "Projects", "Code", "code", "src", "dev", "Sites"]
            .map { home.appendingPathComponent($0) } + DevRoots.defaultAgentRoots(home: home)
    }

    var expander: PathExpander { PathExpander(home: home, userCacheDir: userCacheDir) }

    func runningName(for bundleIDs: [String]) -> String? {
        for id in bundleIDs { if let name = runningApps[id] { return name } }
        return nil
    }
}
