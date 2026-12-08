import CleanerCore
import Darwin
import Foundation
import RuleCatalog

/// The mark the Space Map shows on every folder and file: may it go, and why.
public enum SpaceMark: String, Sendable, CaseIterable {
    /// Rebuilds itself: a safe-tier rule in the catalog covers it.
    case safe
    /// Yours to decide: nothing protects it, nothing says it comes back.
    case yourCall
    /// Never offered for removal.
    case protected

    public var title: String {
        switch self {
        case .safe: "Safe to remove"
        case .yourCall: "Your call"
        case .protected: "Protected"
        }
    }
}

public struct SpaceVerdict: Sendable, Equatable {
    public var mark: SpaceMark
    public var reason: String
    /// The rule that matched, when one did.
    public var ruleTitle: String?

    public init(mark: SpaceMark, reason: String, ruleTitle: String? = nil) {
        self.mark = mark
        self.reason = reason
        self.ruleTitle = ruleTitle
    }
}

/// Marks paths for the Space Map. Lexical and quick: no walking, no reading of contents. The
/// Trash run checks everything again, inside folders too, right before anything moves.
public struct SpaceSafety: Sendable {
    struct Pattern: Sendable {
        var components: [String]
        var exclude: [String]
        var rule: Rule
        var hasConditions: Bool
    }

    let home: URL
    let checker: ChoiceChecker
    let patterns: [Pattern]

    public init(home: URL, catalog: RuleCatalog, userCacheDir: URL? = PathExpander.systemUserCacheDir(),
                appFolders: [URL] = [URL(fileURLWithPath: "/Applications")]) {
        self.home = home
        checker = ChoiceChecker(home: home, runningBundleIDs: [], appFolders: appFolders)
        var out: [Pattern] = []
        for rule in catalog.rules where rule.tier != .personal {
            var paths = rule.paths
            if rule.provider == "appCaches" { paths.append("~/Library/Caches/*") }
            if rule.provider == "xcodeDerivedData" { paths.append("~/Library/Developer/Xcode/DerivedData/*") }
            for p in paths {
                let absolute: String
                if p.hasPrefix("~/") { absolute = home.path + p.dropFirst(1) }
                else if p.hasPrefix(PathExpander.userCacheToken + "/") {
                    guard let dir = userCacheDir else { continue }
                    absolute = dir.path + "/" + p.dropFirst(PathExpander.userCacheToken.count + 1)
                } else { absolute = p }
                let c = rule.conditions
                out.append(Pattern(components: Self.split(PathExpander.canonicalSystemAliases(absolute)), exclude: rule.exclude,
                                   rule: rule, hasConditions: c.minimumAgeDays != nil || !c.ownerNotRunning.isEmpty
                                       || !c.markerFiles.isEmpty || c.projectIdleDays != nil
                                       // These finders check each folder themselves (its app not open,
                                       // no build running, caches some apps cannot rebuild left out).
                                       || rule.provider == "appCaches" || rule.provider == "xcodeDerivedData"))
            }
        }
        patterns = out
    }

    static func split(_ path: String) -> [String] { path.split(separator: "/").map(String.init) }

    public func verdict(for url: URL) -> SpaceVerdict {
        let path = PathExpander.canonicalSystemAliases(url.standardizedFileURL.path)
        let homePath = PathExpander.canonicalSystemAliases(home.standardizedFileURL.path)
        if path == homePath { return SpaceVerdict(mark: .protected, reason: "Your home folder. It holds everything of yours.") }
        if let refusal = checker.refusal(for: URL(fileURLWithPath: path)) {
            return SpaceVerdict(mark: .protected, reason: Self.sentence(refusal))
        }
        if let p = match(path) {
            let why = p.rule.why + " " + p.rule.recreates
            if p.rule.tier == .safe && !p.hasConditions {
                return SpaceVerdict(mark: .safe, reason: why, ruleTitle: p.rule.title)
            }
            let extra = p.hasConditions ? " Smart Scan applies extra conditions to it, so here it stays your call." : ""
            return SpaceVerdict(mark: .yourCall, reason: why + extra, ruleTitle: p.rule.title)
        }
        let inLibrary = path.hasPrefix(homePath + "/Library/")
        return SpaceVerdict(mark: .yourCall, reason: inLibrary
            ? "App settings or data that no rule covers. Removing it can reset or break an app."
            : "Your own files. Nothing brings them back except the Trash, so check before removing.")
    }

    /// The most specific matching rule pattern: the path is the match itself or inside it.
    func match(_ path: String) -> Pattern? {
        let parts = Self.split(path)
        var best: Pattern?
        for p in patterns where parts.count >= p.components.count {
            guard zip(parts, p.components).allSatisfy({ Self.matches($0, $1) }) else { continue }
            let matchedName = parts[p.components.count - 1]
            if p.exclude.contains(where: { Self.matches(matchedName, $0) }) { continue }
            if best == nil || p.components.count > best!.components.count { best = p }
        }
        return best
    }

    static func matches(_ name: String, _ pattern: String) -> Bool {
        guard PathExpander.hasGlob(pattern) else { return name == pattern }
        if name.hasPrefix("."), !pattern.hasPrefix(".") { return false }
        return fnmatch(pattern, name, 0) == 0
    }

    static func sentence(_ s: String) -> String {
        guard let last = s.last else { return s }
        return ".!?".contains(last) ? s : s + "."
    }
}
