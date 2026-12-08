import Foundation

/// Which sidebar module a rule's findings belong to.
public enum ScanModule: String, Codable, Sendable, CaseIterable {
    case systemJunk
    case developerAI

    public var title: String {
        switch self {
        case .systemJunk: "System Junk"
        case .developerAI: "Developer & AI"
        }
    }
}

/// A family of related rules. Groups are scanned concurrently and shown as progress steps.
public enum RuleGroup: String, Codable, Sendable, CaseIterable, Comparable {
    case appCaches, removedAppCaches, logs, updaters, trash, leftovers
    case xcode, simulators, packageCaches, toolchains, homebrew, containers
    case aiApps, aiModels, browserAutomation, projectBuilds, worktrees

    public var module: ScanModule {
        switch self {
        case .appCaches, .removedAppCaches, .logs, .updaters, .trash, .leftovers: .systemJunk
        default: .developerAI
        }
    }

    public var title: String {
        switch self {
        case .appCaches: "App caches"
        case .removedAppCaches: "Caches of removed apps"
        case .logs: "Logs and crash reports"
        case .updaters: "Updater leftovers"
        case .trash: "Trash"
        case .leftovers: "Leftover temporary files"
        case .xcode: "Xcode"
        case .simulators: "Simulators"
        case .packageCaches: "Package caches"
        case .toolchains: "Language toolchains"
        case .homebrew: "Homebrew"
        case .containers: "Docker"
        case .aiApps: "AI apps"
        case .aiModels: "Local AI models"
        case .browserAutomation: "Browser automation"
        case .projectBuilds: "Project build folders"
        case .worktrees: "Agent worktrees"
        }
    }

    /// Plain words for the progress capsule while this group runs.
    public var stepTitle: String {
        switch self {
        case .appCaches: "Looking at app caches"
        case .removedAppCaches: "Looking for caches of removed apps"
        case .logs: "Reading log folders"
        case .updaters: "Checking updater leftovers"
        case .trash: "Measuring the Trash"
        case .leftovers: "Looking for leftover temporary files"
        case .xcode: "Looking at Xcode build files"
        case .simulators: "Asking Xcode about simulators"
        case .packageCaches: "Checking package caches"
        case .toolchains: "Checking language toolchains"
        case .homebrew: "Checking Homebrew"
        case .containers: "Checking Docker"
        case .aiApps: "Checking AI apps"
        case .aiModels: "Finding local AI models"
        case .browserAutomation: "Checking browser automation downloads"
        case .projectBuilds: "Searching projects for build folders"
        case .worktrees: "Checking agent worktrees"
        }
    }

    public var symbol: String {
        switch self {
        case .appCaches: "square.stack.3d.up"
        case .removedAppCaches: "app.dashed"
        case .logs: "doc.text.magnifyingglass"
        case .updaters: "arrow.down.app"
        case .trash: "trash"
        case .leftovers: "doc.badge.clock"
        case .xcode: "hammer"
        case .simulators: "iphone"
        case .packageCaches: "shippingbox"
        case .toolchains: "chevron.left.forwardslash.chevron.right"
        case .homebrew: "mug"
        case .containers: "cube.transparent"
        case .aiApps: "sparkles"
        case .aiModels: "brain"
        case .browserAutomation: "globe"
        case .projectBuilds: "folder.badge.gearshape"
        case .worktrees: "arrow.triangle.branch"
        }
    }

    private var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (lhs: RuleGroup, rhs: RuleGroup) -> Bool { lhs.order < rhs.order }
}

/// How something would be removed in phase 3. Recorded as metadata only; nothing here executes.
public struct RemovalMethod: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// Removed directly (Safe items only).
        case direct
        /// Moved to the Trash.
        case trash
        /// A tool's own command does it (simctl, brew, uv, docker...).
        case command
        /// Shown for information only; never removed by the app.
        case none
    }

    public var kind: Kind
    public var command: String?

    public init(kind: Kind, command: String? = nil) {
        self.kind = kind
        self.command = command
    }

    public static let direct = RemovalMethod(kind: .direct)
    public static let trash = RemovalMethod(kind: .trash)
    public static func command(_ c: String) -> RemovalMethod { RemovalMethod(kind: .command, command: c) }

    public var label: String {
        switch kind {
        case .direct: "Remove"
        case .trash: "Move to Trash"
        case .command: command ?? "Command"
        case .none: "Information only"
        }
    }
}

/// Conditions a match must meet before it becomes a suggestion.
public struct RuleConditions: Codable, Sendable, Hashable {
    /// Items are blocked ("Quit X to include") while one of these apps runs.
    public var ownerNotRunning: [String]
    /// Only items whose newest change is at least this old.
    public var minimumAgeDays: Int?
    /// One of these files must sit beside the match (in its parent folder).
    public var markerFiles: [String]
    /// The project around a build folder must have been idle this long.
    public var projectIdleDays: Int?
    /// Git checks for worktrees.
    public var git: GitCheck
    /// Skip matches smaller than this.
    public var minimumBytes: Int64?

    public enum GitCheck: String, Codable, Sendable { case none, showState, cleanAndPushed }

    public init(ownerNotRunning: [String] = [], minimumAgeDays: Int? = nil, markerFiles: [String] = [],
                projectIdleDays: Int? = nil, git: GitCheck = .none, minimumBytes: Int64? = nil) {
        self.ownerNotRunning = ownerNotRunning
        self.minimumAgeDays = minimumAgeDays
        self.markerFiles = markerFiles
        self.projectIdleDays = projectIdleDays
        self.git = git
        self.minimumBytes = minimumBytes
    }

    enum CodingKeys: String, CodingKey {
        case ownerNotRunning, minimumAgeDays, markerFiles, projectIdleDays, git, minimumBytes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ownerNotRunning = try c.decodeIfPresent([String].self, forKey: .ownerNotRunning) ?? []
        minimumAgeDays = try c.decodeIfPresent(Int.self, forKey: .minimumAgeDays)
        markerFiles = try c.decodeIfPresent([String].self, forKey: .markerFiles) ?? []
        projectIdleDays = try c.decodeIfPresent(Int.self, forKey: .projectIdleDays)
        git = try c.decodeIfPresent(GitCheck.self, forKey: .git) ?? .none
        minimumBytes = try c.decodeIfPresent(Int64.self, forKey: .minimumBytes)
    }
}

/// A declarative description of something that may be suggested for cleanup.
/// Suggestions come only from rules (allowlist): nothing is ever suggested just
/// because it is big or old. The never-touch list always wins over a rule.
public struct Rule: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    /// The app or tool that owns what this rule finds.
    public var owner: String
    /// Bundle identifier of the owner, for its icon and running check.
    public var ownerBundleID: String?
    public var group: RuleGroup
    public var tier: SafetyTier
    /// Path patterns. `~` expands to the home folder; `*` matches within one path component.
    public var paths: [String]
    /// Names (globs) to leave out of `*` matches, e.g. "DiagnosticReports".
    public var exclude: [String]
    /// When set, a match's file name must fully match this regular expression.
    public var nameRegex: String?
    /// A built-in finder for things that are not plain paths (simulators, projects...).
    public var provider: String?
    /// Fold every match into one item (e.g. hundreds of crash reports).
    public var aggregate: Bool
    /// When matches are versions of the same thing, keep the newest N out of the suggestions.
    public var keepNewest: Int?
    /// One line: why removing it is safe (or what to check).
    public var why: String
    /// One line: what brings it back.
    public var recreates: String
    public var conditions: RuleConditions
    public var method: RemovalMethod
    public var schemaVersion: Int
    /// A Safe cache or build folder whose contents are downloaded packages or tool output:
    /// package checkouts (`.git`), test keys and certificates (`cacert.pem`), and databases
    /// inside it belong to those packages, so they do not keep the folder at removal time.
    /// Personal and system places inside it still do. Only for Safe rules matched by path.
    public var packageContents: Bool

    public var module: ScanModule { group.module }

    public init(id: String, title: String, owner: String, ownerBundleID: String? = nil, group: RuleGroup,
                tier: SafetyTier, paths: [String] = [], exclude: [String] = [], nameRegex: String? = nil,
                provider: String? = nil, aggregate: Bool = false,
                keepNewest: Int? = nil, why: String, recreates: String, conditions: RuleConditions = .init(),
                method: RemovalMethod = .direct, schemaVersion: Int = 2, packageContents: Bool = false) {
        self.id = id
        self.title = title
        self.owner = owner
        self.ownerBundleID = ownerBundleID
        self.group = group
        self.tier = tier
        self.paths = paths
        self.exclude = exclude
        self.nameRegex = nameRegex
        self.provider = provider
        self.aggregate = aggregate
        self.keepNewest = keepNewest
        self.why = why
        self.recreates = recreates
        self.conditions = conditions
        self.method = method
        self.schemaVersion = schemaVersion
        self.packageContents = packageContents
    }

    enum CodingKeys: String, CodingKey {
        case id, title, owner, ownerBundleID, group, tier, paths, exclude, nameRegex, provider, aggregate, keepNewest
        case why, recreates, conditions, method, schemaVersion, packageContents
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        owner = try c.decode(String.self, forKey: .owner)
        ownerBundleID = try c.decodeIfPresent(String.self, forKey: .ownerBundleID)
        group = try c.decode(RuleGroup.self, forKey: .group)
        tier = try c.decode(SafetyTier.self, forKey: .tier)
        paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? []
        exclude = try c.decodeIfPresent([String].self, forKey: .exclude) ?? []
        nameRegex = try c.decodeIfPresent(String.self, forKey: .nameRegex)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        aggregate = try c.decodeIfPresent(Bool.self, forKey: .aggregate) ?? false
        keepNewest = try c.decodeIfPresent(Int.self, forKey: .keepNewest)
        why = try c.decode(String.self, forKey: .why)
        recreates = try c.decode(String.self, forKey: .recreates)
        conditions = try c.decodeIfPresent(RuleConditions.self, forKey: .conditions) ?? .init()
        method = try c.decodeIfPresent(RemovalMethod.self, forKey: .method) ?? .direct
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        packageContents = try c.decodeIfPresent(Bool.self, forKey: .packageContents) ?? false
    }
}
