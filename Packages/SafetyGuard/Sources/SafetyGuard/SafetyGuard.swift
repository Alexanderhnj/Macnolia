import Foundation

/// Why a path is protected, in plain words.
public struct ProtectionReason: Sendable, Hashable, CustomStringConvertible {
    public enum Kind: String, Sendable, Hashable {
        case invalidPath, container, systemLocation, personalLocation, protectedName, credential, database, userLibrary
    }
    public let kind: Kind
    public let matched: String

    public var description: String {
        switch kind {
        case .invalidPath: "Not a plain absolute file path, so it is refused."
        case .container: "\(matched) holds other things and is never removed itself."
        case .systemLocation: "\(matched) is part of macOS."
        case .personalLocation: "\(matched) holds your own files, logins or app data."
        case .protectedName: "Contains \(matched), where apps keep logins, history or repositories."
        case .credential: "\(matched) looks like a password, key or token."
        case .database: "\(matched) looks like an app database."
        case .userLibrary: "\(matched) is a library or project you made."
        }
    }
}

/// The last line of defence. A pure function of the path text (and the home folder),
/// so it can be tested exhaustively and gives the same answer every time.
///
/// Fails closed: anything it cannot reason about is protected.
public enum SafetyGuard {
    /// The real home folder of the user running the app.
    public static var currentHome: URL { FileManager.default.homeDirectoryForCurrentUser }

    public static func isProtected(_ url: URL) -> Bool {
        isProtected(url, home: currentHome)
    }

    public static func isProtected(_ url: URL, home: URL) -> Bool {
        protection(for: url, home: home) != nil
    }

    /// Checks the path as written and, if it exists, the path with symbolic links resolved.
    /// Use this at deletion time; `isProtected` alone cannot see through links.
    public static func isProtectedResolvingLinks(_ url: URL, home: URL) -> Bool {
        if isProtected(url, home: home) { return true }
        let resolved = url.resolvingSymlinksInPath()
        if resolved.path != url.path, isProtected(resolved, home: home) { return true }
        // A link inside an allowed folder may point to a protected parent.
        let parentResolved = url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent)
        return isProtected(parentResolved, home: home)
    }

    public static func protection(for url: URL, home: URL) -> ProtectionReason? {
        guard url.isFileURL, let path = normalize(url.path) else {
            return ProtectionReason(kind: .invalidPath, matched: url.absoluteString)
        }
        guard let homePath = normalize(home.path), homePath != "/" else {
            return ProtectionReason(kind: .invalidPath, matched: home.path)
        }
        let key = comparisonKey(path)
        let homeKey = comparisonKey(homePath)

        func homeJoin(_ rel: String) -> String { rel.isEmpty ? homeKey : homeKey + "/" + comparisonKey(rel) }

        // 1. Containers (exact match only).
        for c in NeverTouchList.systemContainers where key == comparisonKey(c) {
            return ProtectionReason(kind: .container, matched: c)
        }
        for c in NeverTouchList.homeContainers where key == homeJoin(c) {
            return ProtectionReason(kind: .container, matched: c.isEmpty ? "Your home folder" : "~/" + c)
        }

        // 2. Whole trees.
        for t in NeverTouchList.systemTrees where isSameOrInside(key, comparisonKey(t)) {
            return ProtectionReason(kind: .systemLocation, matched: t)
        }
        for t in NeverTouchList.homeTrees where isSameOrInside(key, homeJoin(t)) {
            return ProtectionReason(kind: .personalLocation, matched: "~/" + t)
        }
        // Another user's home folder.
        if isSameOrInside(key, "/users"), !isSameOrInside(key, homeKey),
           !isSameOrInside(key, "/users/shared") {
            return ProtectionReason(kind: .personalLocation, matched: "Another user's folder")
        }

        // 3. Names anywhere in the path.
        let components = key.split(separator: "/").map(String.init)
        for c in components {
            if NeverTouchList.protectedComponentNames.contains(c) {
                return ProtectionReason(kind: .protectedName, matched: c)
            }
            if let ext = c.split(separator: ".").last.map(String.init), c.contains("."),
               NeverTouchList.userBundleExtensions.contains(ext) {
                return ProtectionReason(kind: .userLibrary, matched: c)
            }
        }
        for c in components where isCredentialName(c) {
            return ProtectionReason(kind: .credential, matched: c)
        }

        // 4. Databases, except in cache roots.
        if let last = components.last, let ext = last.split(separator: ".").last.map(String.init),
           last.contains("."), NeverTouchList.databaseExtensions.contains(ext) {
            let exempt = NeverTouchList.databaseExemptHomeRoots.contains { isInside(key, homeJoin($0)) }
                || NeverTouchList.databaseExemptSystemRoots.contains { isInside(key, comparisonKey($0)) }
                || isInsideContainerCaches(key, homeKey: homeKey)
            if !exempt { return ProtectionReason(kind: .database, matched: last) }
        }
        return nil
    }

    /// Credentials, app databases and app-data folders, judged by names alone wherever they are.
    /// `protection(for:)` stops at the first match, which for a file in ~/Documents is the folder;
    /// this asks the narrower question for screens that list personal files.
    public static func sensitiveContent(for url: URL) -> ProtectionReason? {
        guard url.isFileURL, let path = normalize(url.path) else {
            return ProtectionReason(kind: .invalidPath, matched: url.absoluteString)
        }
        let components = comparisonKey(path).split(separator: "/").map(String.init)
        for c in components where NeverTouchList.protectedComponentNames.contains(c) {
            return ProtectionReason(kind: .protectedName, matched: c)
        }
        for c in components where isCredentialName(c) {
            return ProtectionReason(kind: .credential, matched: c)
        }
        if let last = components.last, let ext = last.split(separator: ".").last.map(String.init),
           last.contains("."), NeverTouchList.databaseExtensions.contains(ext) {
            return ProtectionReason(kind: .database, matched: last)
        }
        return nil
    }

    /// Whether something found inside a left-over cache says a person works there: a repository, or
    /// a library or document of theirs. Such a folder is never offered as Safe.
    public static func holdsOwnWork(named entry: String) -> Bool {
        let name = comparisonKey(entry)
        if name == ".git" { return true }
        guard let ext = name.split(separator: ".").last.map(String.init), name.contains(".") else { return false }
        return NeverTouchList.userBundleExtensions.contains(ext)
    }

    /// Whether `key` lies inside `~/Library/Containers/<id>/Data/Library/Caches` (comparison keys).
    static func isInsideContainerCaches(_ key: String, homeKey: String) -> Bool {
        let parent = homeKey + "/" + comparisonKey(NeverTouchList.containerCachesParent) + "/"
        guard key.hasPrefix(parent) else { return false }
        let rest = key.dropFirst(parent.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // <id>, data, library, caches, then at least one more name.
        guard rest.count >= 5, !rest[0].isEmpty, rest[0] != ".", rest[0] != ".." else { return false }
        return Array(rest[1...3]) == NeverTouchList.containerCachesInside && !rest[4].isEmpty
    }

    /// An app's own preference file, `~/Library/Preferences/<id>.plist` or `<id>.<more>.plist`
    /// (also in ByHost), when that app is being uninstalled or is gone.
    /// The caller decides that; this only checks the name. Never an Apple id, never the
    /// folder itself, never a file not named after `bundleID`.
    public static func isOwnPreferenceFile(_ url: URL, bundleID: String, home: URL) -> Bool {
        let id = comparisonKey(bundleID)
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }), !id.hasPrefix("com.apple."), !id.contains("/"),
              let path = normalize(url.path), let homePath = normalize(home.path) else { return false }
        let key = comparisonKey(path)
        let name = (key as NSString).lastPathComponent
        let parent = (key as NSString).deletingLastPathComponent
        let prefs = comparisonKey(homePath) + "/library/preferences"
        guard parent == prefs || parent == prefs + "/byhost", name.hasSuffix(".plist") else { return false }
        let stem = String(name.dropLast(".plist".count))
        return stem == id || (stem.hasPrefix(id + ".") && stem.count > id.count + 1)
    }

    // MARK: - Path handling

    /// Lexical normalisation: absolute only, resolves `.` and `..`, collapses slashes,
    /// maps the `/var`, `/tmp` and `/etc` aliases to `/private`. Never touches the disk.
    static func normalize(_ raw: String) -> String? {
        guard raw.hasPrefix("/"), !raw.contains("\0") else { return nil }
        var parts: [Substring] = []
        for comp in raw.split(separator: "/", omittingEmptySubsequences: true) {
            switch comp {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(comp)
            }
        }
        var path = "/" + parts.joined(separator: "/")
        for alias in ["/var", "/tmp", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
            path = "/private" + path
        }
        return path
    }

    /// APFS volumes are case-insensitive and normalisation-insensitive by default,
    /// so compare folded, precomposed strings.
    static func comparisonKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func isSameOrInside(_ path: String, _ root: String) -> Bool {
        path == root || isInside(path, root)
    }

    static func isInside(_ path: String, _ root: String) -> Bool {
        if root == "/" { return path != "/" }
        return path.hasPrefix(root + "/")
    }

    static func isCredentialName(_ name: String) -> Bool {
        if NeverTouchList.credentialNames.contains(name) { return true }
        if NeverTouchList.credentialPrefixes.contains(where: { name.hasPrefix($0) }) { return true }
        if name.contains("."), let ext = name.split(separator: ".").last.map(String.init),
           NeverTouchList.credentialExtensions.contains(ext) { return true }
        return false
    }
}
