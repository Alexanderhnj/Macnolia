import CleanerCore
import Darwin
import Foundation

public enum RuleCatalogError: Error, Equatable, CustomStringConvertible {
    case invalidJSON(String)
    case invalidRule(id: String, reason: String)
    case duplicateID(String)

    public var description: String {
        switch self {
        case .invalidJSON(let m): "The rule file could not be read: \(m)"
        case .invalidRule(let id, let reason): "Rule \(id) is not valid: \(reason)"
        case .duplicateID(let id): "Two rules share the id \(id)."
        }
    }
}

/// The set of rules the app knows. Suggestions come only from here.
public struct RuleCatalog: Sendable {
    public static let supportedSchemaVersion = 2
    /// Built-in finders a rule may name in `provider`.
    public static let knownProviders: Set<String> = [
        "appCaches", "xcodeDerivedData", "simctlUnavailable", "simctlDevices", "simctlRuntimes",
        "dockerBuildCache", "dockerImages", "projectBuilds", "worktrees",
        "removedAppCaches", "chromiumCaches", "containerCaches", "cachesYourCall",
        "taggedCaches", "idleCaches", "tempFiles", "idleProjectBuilds",
    ]
    /// Finders whose folders hold downloaded packages or build output by definition, so a rule
    /// using them may set `packageContents`.
    public static let packageProviders: Set<String?> = [nil, "xcodeDerivedData", "taggedCaches", "idleProjectBuilds"]

    public let rules: [Rule]

    public init(rules: [Rule]) throws {
        var seen = Set<String>()
        for rule in rules {
            try Self.validate(rule)
            guard seen.insert(rule.id).inserted else { throw RuleCatalogError.duplicateID(rule.id) }
        }
        self.rules = rules
    }

    public func rule(id: String) -> Rule? { rules.first { $0.id == id } }

    /// Decodes one rule object or an array of rules.
    public static func decode(_ data: Data) throws -> [Rule] {
        let decoder = JSONDecoder()
        if let many = try? decoder.decode([Rule].self, from: data) { return many }
        do {
            return [try decoder.decode(Rule.self, from: data)]
        } catch {
            throw RuleCatalogError.invalidJSON(String(describing: error))
        }
    }

    /// Loads every `.json` file in a folder, sorted by file name.
    public static func load(from folder: URL) throws -> RuleCatalog {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var rules: [Rule] = []
        for file in files { rules += try decode(Data(contentsOf: file)) }
        return try RuleCatalog(rules: rules)
    }

    /// The rules shipped inside the app.
    public static func bundled() throws -> RuleCatalog {
        guard let folder = Bundle.module.url(forResource: "Rules", withExtension: nil) else {
            return try RuleCatalog(rules: [])
        }
        return try load(from: folder)
    }

    static func validate(_ rule: Rule) throws {
        func bad(_ reason: String) -> RuleCatalogError { .invalidRule(id: rule.id, reason: reason) }
        if rule.id.isEmpty { throw bad("empty id") }
        if rule.schemaVersion > supportedSchemaVersion { throw bad("needs a newer version of the app") }
        if rule.tier == .personal { throw bad("personal data can never be a cleanup rule") }
        if rule.paths.isEmpty && rule.provider == nil { throw bad("no paths and no provider") }
        if let p = rule.provider, !knownProviders.contains(p) { throw bad("unknown provider \(p)") }
        if let k = rule.keepNewest, k < 1 { throw bad("keepNewest must be at least 1") }
        if rule.why.isEmpty || rule.recreates.isEmpty { throw bad("needs plain words for why and recreates") }
        if let regex = rule.nameRegex, (try? NSRegularExpression(pattern: regex)) == nil { throw bad("bad nameRegex") }
        if rule.method.kind == .command, (rule.method.command ?? "").isEmpty { throw bad("command method without a command") }
        // Project build folders are Your call, but each sits beside the file that proves what it is.
        if rule.packageContents, rule.provider != "projectBuilds",
           rule.tier != .safe || !packageProviders.contains(rule.provider) || rule.method.kind != .direct {
            throw bad("packageContents is only for Safe caches removed by path, and project build folders")
        }
        for path in rule.paths {
            guard path.hasPrefix("~/") || path.hasPrefix("/") || path.hasPrefix(PathExpander.userCacheToken + "/") else {
                throw bad("path \(path) must start with ~/, / or \(PathExpander.userCacheToken)/")
            }
            let parts = path.split(separator: "/")
            if parts.contains("..") || parts.contains(".") { throw bad("path \(path) must not contain . or ..") }
            if path.contains("**") { throw bad("** is not supported") }
            if path == "~/" || path == "/" || parts.count < 2 { throw bad("path \(path) is too broad") }
        }
    }
}

/// Turns rule patterns into concrete paths, reading folder names only.
/// Never follows symbolic links and never matches them.
public struct PathExpander: Sendable {
    public static let userCacheToken = "{userCache}"

    public let home: URL
    public let userCacheDir: URL?

    public init(home: URL, userCacheDir: URL? = PathExpander.systemUserCacheDir()) {
        self.home = home
        self.userCacheDir = userCacheDir
    }

    /// `getconf DARWIN_USER_CACHE_DIR`, without running a process.
    public static func systemUserCacheDir() -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count)
        guard n > 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public struct Result: Sendable {
        public var matches: [URL] = []
        /// Folders that exist but could not be listed (permission or Full Disk Access).
        public var unreadable: [String] = []
    }

    public func expand(_ pattern: String, exclude: [String] = [], nameRegex: String? = nil) -> Result {
        var result = Result()
        let absolute: String
        if pattern.hasPrefix("~/") {
            absolute = home.path + pattern.dropFirst(1)
        } else if pattern.hasPrefix(Self.userCacheToken + "/") {
            guard let dir = userCacheDir else { return result }
            absolute = dir.path + "/" + pattern.dropFirst(Self.userCacheToken.count + 1)
        } else {
            absolute = pattern
        }
        let components = Self.canonicalSystemAliases(absolute).split(separator: "/").map(String.init)
        var current: [String] = ["/"]
        for (index, component) in components.enumerated() {
            let isLast = index == components.count - 1
            var next: [String] = []
            for base in current {
                if Self.hasGlob(component) {
                    guard let names = list(base, unreadable: &result.unreadable) else { continue }
                    for name in names where Self.matches(name, component) {
                        let path = Self.join(base, name)
                        if Self.isSymlink(path) { continue }
                        if !isLast && !Self.isDirectory(path) { continue }
                        next.append(path)
                    }
                } else {
                    let path = Self.join(base, component)
                    var st = stat()
                    if lstat(path, &st) != 0 { continue }
                    if (st.st_mode & S_IFMT) == S_IFLNK { continue }
                    if !isLast && (st.st_mode & S_IFMT) != S_IFDIR { continue }
                    next.append(path)
                }
            }
            current = next.sorted()
            if current.isEmpty { break }
        }
        let regex = nameRegex.flatMap { try? NSRegularExpression(pattern: $0) }
        for path in current {
            let name = (path as NSString).lastPathComponent
            if exclude.contains(where: { Self.matches(name, $0) }) { continue }
            if let regex {
                let range = NSRange(name.startIndex..., in: name)
                guard let m = regex.firstMatch(in: name, range: range), m.range == range else { continue }
            }
            result.matches.append(URL(fileURLWithPath: path))
        }
        return result
    }

    private func list(_ dir: String, unreadable: inout [String]) -> [String]? {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: dir)
        } catch {
            let ns = error as NSError
            let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
            if ns.code == NSFileReadNoPermissionError || posix == Int(EPERM) || posix == Int(EACCES) {
                unreadable.append(dir)
            }
            return nil
        }
    }

    /// `/var`, `/tmp` and `/etc` are system symlinks into `/private`. They are the only links
    /// the expander looks through; every other link is skipped.
    public static func canonicalSystemAliases(_ path: String) -> String {
        for alias in ["/var", "/tmp", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
            return "/private" + path
        }
        return path
    }

    public static func hasGlob(_ s: String) -> Bool { s.contains("*") || s.contains("?") || s.contains("[") }

    /// Shell-style match within one component. A leading dot must be matched explicitly.
    static func matches(_ name: String, _ pattern: String) -> Bool {
        if name.hasPrefix("."), !pattern.hasPrefix(".") { return false }
        return fnmatch(pattern, name, 0) == 0
    }

    static func join(_ base: String, _ name: String) -> String { base == "/" ? "/" + name : base + "/" + name }

    static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }
}
