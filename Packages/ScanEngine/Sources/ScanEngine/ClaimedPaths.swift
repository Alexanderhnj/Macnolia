import CleanerCore
import Darwin
import Foundation
import RuleCatalog

/// What other rules already offer in `~/Library/Caches` and `~/Library/Application Support`, so
/// the generic cache finders leave it to them. A folder is either claimed whole, or only in parts:
/// then the rest of it can still be offered.
struct ClaimedPaths: Sendable {
    /// Top-level folders that belong to one rule entirely.
    var whole = Set<String>()
    /// Top-level folder -> folders inside it that other rules offer on their own.
    var inside: [String: [String]] = [:]
    /// Folders a tool tagged as a cache (`CACHEDIR.TAG`) that no other rule names.
    var tagged: [String] = []

    /// More pieces than this and the folder is left alone.
    static let pieceLimit = 400

    /// What may be offered of a top-level cache folder nobody names: the folder itself when nothing
    /// in it is claimed, its other direct children when something is, and nil when nothing is left.
    func candidate(for folder: URL) -> Candidate? {
        let path = PathExpander.canonicalSystemAliases(folder.path)
        if whole.contains(path) { return nil }
        guard let claims = inside[path], !claims.isEmpty else { return Candidate(url: folder) }
        guard !claims.contains(path), let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        var pieces: [URL] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let child = path + "/" + name
            if claims.contains(where: { $0 == child || $0.hasPrefix(child + "/") }) { continue }
            var st = stat()
            guard lstat(child, &st) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG else { continue }
            pieces.append(URL(fileURLWithPath: child))
        }
        guard !pieces.isEmpty, pieces.count <= Self.pieceLimit else { return nil }
        var c = Candidate(url: folder, members: pieces)
        c.aggregate = true
        return c
    }
}

extension ScanCoordinator {
    /// Reads which folders the rules name. Exact folders belong to their rule whole. What is found
    /// by its shape inside a folder (an updater's download, a DerivedData folder, a tagged cache)
    /// only claims that part.
    func claimedCachePaths() -> ClaimedPaths {
        let home = PathExpander.canonicalSystemAliases(context.home.path)
        let caches = home + "/Library/Caches"
        let support = home + "/Library/Application Support"
        let xdg = home + "/.cache"
        var claimed = ClaimedPaths()
        var named: [String] = []

        func top(_ path: String, _ root: String) -> String? {
            guard path.hasPrefix(root + "/") else { return nil }
            return path.dropFirst(root.count + 1).split(separator: "/").first.map { root + "/" + $0 }
        }
        for rule in catalog.rules where rule.provider == nil {
            for pattern in rule.paths {
                // `~/Library/Caches/*/org.sparkle-project.Sparkle`: in any app's folder, so only that part.
                let inAnyFolder = pattern.hasPrefix("~/Library/Caches/*") && pattern.dropFirst("~/Library/Caches/".count).contains("/")
                for url in context.expander.expand(pattern, exclude: rule.exclude, nameRegex: rule.nameRegex).matches {
                    let path = PathExpander.canonicalSystemAliases(url.path)
                    if path.hasPrefix(caches + "/") || path.hasPrefix(xdg + "/") { named.append(path) }
                    for root in [caches, support] {
                        guard let folder = top(path, root) else { continue }
                        if inAnyFolder { claimed.inside[folder, default: []].append(path) } else { claimed.whole.insert(folder) }
                    }
                }
            }
        }
        var roots = named
        for root in Providers.findDerivedDataRoots(under: URL(fileURLWithPath: caches), depth: 3) {
            guard let folder = top(root.path, caches) else { continue }
            claimed.inside[folder, default: []].append(root.path)
            roots.append(root.path)
        }
        for path in CacheShapes.taggedCaches(under: caches, depth: 4) + CacheShapes.taggedCaches(under: xdg, depth: 3) {
            // Another rule offers it, something in it or the folder around it.
            if roots.contains(where: { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }) { continue }
            if let folder = top(path, caches), claimed.whole.contains(folder) { continue }
            let names = path.dropFirst(home.count).split(separator: "/").map(String.init)
            // Models and browsers a tool tags too: big downloads stay the person's call.
            if names.contains(where: { CacheShapes.isApple($0) || context.exceptions.reason(for: $0) != nil }) { continue }
            claimed.tagged.append(path)
            if let folder = top(path, caches) { claimed.inside[folder, default: []].append(path) }
        }
        return claimed
    }
}
