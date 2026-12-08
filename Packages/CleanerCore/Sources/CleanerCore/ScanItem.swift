import Foundation

/// Why an item cannot be selected right now.
public enum BlockReason: Hashable, Sendable, Codable {
    case appRunning(String)
    case unpushedWork(String)
    case noAccess
    case activeProject(daysIdle: Int, needed: Int)
    case simulatorBooted
    case tooRecent(daysOld: Int, needed: Int)
    /// The check a clean runs right before anything goes was run after the scan, and it would
    /// leave this alone, for this reason.
    case wontClean(String)

    public var label: String {
        switch self {
        case .appRunning(let app): "Quit \(app) to include"
        case .unpushedWork: "Protected: unpushed work"
        case .noAccess: "Needs Full Disk Access"
        case .activeProject(let days, let needed):
            // A negative count means the last use could not be read: never treated as idle.
            days < 0 ? "Last use unknown (idle limit \(needed) days)"
                : days == 0 ? "Project used today (idle limit \(needed) days)"
                      : "Project used \(days) day\(days == 1 ? "" : "s") ago (idle limit \(needed) days)"
        case .simulatorBooted: "Shut down this simulator to include"
        case .tooRecent(let days, let needed):
            (days == 0 ? "Changed today" : "Changed \(days) day\(days == 1 ? "" : "s") ago")
                + " (waits \(needed) day\(needed == 1 ? "" : "s"))"
        case .wontClean(let reason): reason
        }
    }

    public var detail: String? {
        if case .unpushedWork(let d) = self { return d }
        return nil
    }
}

/// One thing a scan found: a path, how big it is, and why it was suggested.
public struct ScanItem: Identifiable, Hashable, Sendable, Codable {
    /// Stable across scans: rule plus path (plus a key for non-path items).
    public var id: String
    public var url: URL
    /// For aggregated items: how many files or folders it stands for.
    public var memberCount: Int
    /// The exact paths this item stands for (the item's own path when it is one folder).
    public var members: [URL]
    public var title: String
    public var detail: String
    public var size: ByteCount
    public var tier: SafetyTier
    public var ruleID: String
    public var group: RuleGroup
    public var owner: String
    public var ownerBundleID: String?
    public var why: String
    public var recreates: String
    public var method: RemovalMethod
    public var lastUsed: Date?
    public var blocked: BlockReason?
    /// Plain words about the git state around this item, when checked.
    public var gitState: String?
    /// Some folders inside could not be read, so the size is a lower bound.
    public var partiallyUnreadable: Bool
    /// The identity of each member when the scan found it (same order as `members`). Cleaning
    /// skips a member whose path now points to something else. Nil for items made before this
    /// existed, which cleaning therefore never acts on.
    public var memberIdentities: [FileIdentity?]?

    public var module: ScanModule { group.module }
    public var isSelectable: Bool { blocked == nil && tier != .personal }

    public init(id: String? = nil, url: URL, memberCount: Int = 1, members: [URL]? = nil, title: String, detail: String = "",
                size: ByteCount, tier: SafetyTier, ruleID: String, group: RuleGroup, owner: String,
                ownerBundleID: String? = nil, why: String = "", recreates: String = "",
                method: RemovalMethod = .direct, lastUsed: Date? = nil, blocked: BlockReason? = nil,
                gitState: String? = nil, partiallyUnreadable: Bool = false, memberIdentities: [FileIdentity?]? = nil) {
        self.id = id ?? (ruleID + "|" + url.path)
        self.url = url
        self.memberCount = memberCount
        self.members = members ?? [url]
        self.title = title
        self.detail = detail
        self.size = size
        self.tier = tier
        self.ruleID = ruleID
        self.group = group
        self.owner = owner
        self.ownerBundleID = ownerBundleID
        self.why = why
        self.recreates = recreates
        self.method = method
        self.lastUsed = lastUsed
        self.blocked = blocked
        self.gitState = gitState
        self.partiallyUnreadable = partiallyUnreadable
        self.memberIdentities = memberIdentities
    }
}
