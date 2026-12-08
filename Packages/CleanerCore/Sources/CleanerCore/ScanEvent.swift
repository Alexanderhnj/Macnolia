import Foundation

/// A place the scan could not read, in plain words.
public struct AccessIssue: Hashable, Sendable, Codable {
    public var area: String
    public var path: String

    public init(area: String, path: String) {
        self.area = area
        self.path = path
    }
}

/// A match the never-touch list refused. Counted, never shown as a suggestion.
public struct ProtectedHit: Hashable, Sendable, Codable {
    public var ruleID: String
    public var path: String
    public var reason: String

    public init(ruleID: String, path: String, reason: String) {
        self.ruleID = ruleID
        self.path = path
        self.reason = reason
    }
}

/// Everything about a scan that is not a suggestion.
public struct ScanDiagnostics: Sendable, Codable, Hashable {
    public var protectedHits: [ProtectedHit] = []
    public var accessIssues: [AccessIssue] = []
    public var warnings: [String] = []
    public var groupDurations: [String: Double] = [:]
    public var rulesRun = 0

    public init() {}
}

/// The finished result of a scan.
public struct ScanSummary: Sendable, Codable, Hashable {
    public var items: [ScanItem]
    public var diagnostics: ScanDiagnostics
    public var duration: Double
    public var finishedAt: Date
    public var wasCancelled: Bool

    public init(items: [ScanItem], diagnostics: ScanDiagnostics, duration: Double, finishedAt: Date, wasCancelled: Bool) {
        self.items = items
        self.diagnostics = diagnostics
        self.duration = duration
        self.finishedAt = finishedAt
        self.wasCancelled = wasCancelled
    }
}

/// What a scan reports while it runs. The UI renders these; it never inspects the disk itself.
public enum ScanEvent: Sendable {
    /// A group of rules began. `title` is plain words, e.g. "Looking at Xcode build files".
    case groupStarted(RuleGroup, title: String)
    case groupFinished(RuleGroup, found: Int, bytes: ByteCount)
    /// Running total of everything found so far.
    case total(ByteCount)
    case itemFound(ScanItem)
    case warning(String)
    case accessIssue(AccessIssue)
    case finished(ScanSummary)
}
