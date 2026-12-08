import Foundation

extension SafetyGuard {
    /// The never-touch check for everything inside one folder, done name by name instead of
    /// path by path, so a walk of a million entries stays fast.
    ///
    /// For a walk that checks every folder on the way down, it refuses exactly what
    /// `protection(for:)` refuses for `top/<relative path>`: never-touch places come first in
    /// both, and a protected name above an entry was already reported when that folder was
    /// visited. The kind it names can differ below a folder the caller let through (`.git`
    /// passed, then `objects/x.pem` reads as a credential, not as `.git`), and then it is
    /// never more lenient. When the top is protected itself, or lies outside the home folder,
    /// every entry gets the full check instead.
    public struct InsideChecker: Sendable {
        let top: String
        let topKey: String
        let homeURL: URL
        /// The full check for every entry: the top is not a plain folder inside the home folder.
        let slow: Bool
        /// Never-touch places that sit inside the top, relative to it (comparison keys).
        let containersInside: [(rel: String, reason: ProtectionReason)]
        let treesInside: [(rel: String, reason: ProtectionReason)]
        /// Databases are cache under the top already, or only under these places inside it.
        let databasesExempt: Bool
        let exemptInside: [String]
        let homeKey: String

        public init(top: URL, home: URL) {
            homeURL = home
            homeKey = SafetyGuard.normalize(home.path).map(SafetyGuard.comparisonKey) ?? ""
            let path = SafetyGuard.normalize(top.path) ?? top.path
            self.top = path
            topKey = SafetyGuard.comparisonKey(path)
            let homeKey = SafetyGuard.normalize(home.path).map(SafetyGuard.comparisonKey) ?? ""
            func homeJoin(_ rel: String) -> String { rel.isEmpty ? homeKey : homeKey + "/" + SafetyGuard.comparisonKey(rel) }
            let topKey = topKey
            slow = homeKey.isEmpty || homeKey == "/" || !SafetyGuard.isInside(topKey, homeKey)
                || SafetyGuard.protection(for: URL(fileURLWithPath: path), home: home) != nil
            func inside(_ key: String) -> String? {
                SafetyGuard.isInside(key, topKey) ? String(key.dropFirst(topKey.count + 1)) : nil
            }
            var containers: [(String, ProtectionReason)] = []
            for c in NeverTouchList.systemContainers {
                if let rel = inside(SafetyGuard.comparisonKey(c)) { containers.append((rel, ProtectionReason(kind: .container, matched: c))) }
            }
            for c in NeverTouchList.homeContainers {
                if let rel = inside(homeJoin(c)) {
                    containers.append((rel, ProtectionReason(kind: .container, matched: c.isEmpty ? "Your home folder" : "~/" + c)))
                }
            }
            var trees: [(String, ProtectionReason)] = []
            for t in NeverTouchList.systemTrees {
                if let rel = inside(SafetyGuard.comparisonKey(t)) { trees.append((rel, ProtectionReason(kind: .systemLocation, matched: t))) }
            }
            for t in NeverTouchList.homeTrees {
                if let rel = inside(homeJoin(t)) { trees.append((rel, ProtectionReason(kind: .personalLocation, matched: "~/" + t))) }
            }
            containersInside = containers
            treesInside = trees
            let exemptRoots = NeverTouchList.databaseExemptHomeRoots.map(homeJoin)
                + NeverTouchList.databaseExemptSystemRoots.map(SafetyGuard.comparisonKey)
            databasesExempt = exemptRoots.contains { SafetyGuard.isSameOrInside(topKey, $0) }
            exemptInside = exemptRoots.compactMap(inside)
        }

        /// Why `top/<parent>/<name>` is protected, or nil. `parent` is relative to the top, ""
        /// for direct children.
        public func reason(parent: String, name: String) -> ProtectionReason? {
            if slow {
                let rel = parent.isEmpty ? name : parent + "/" + name
                return SafetyGuard.protection(for: URL(fileURLWithPath: top + "/" + rel), home: homeURL)
            }
            guard !name.isEmpty, !name.contains("\0") else {
                return ProtectionReason(kind: .invalidPath, matched: top + "/" + parent + "/" + name)
            }
            let key = SafetyGuard.fastKey(name)
            var relKey: String?
            func rel() -> String {
                if let relKey { return relKey }
                let made = parent.isEmpty ? key : SafetyGuard.comparisonKey(parent) + "/" + key
                relKey = made
                return made
            }
            // 1 and 2. Never-touch places inside the top, in the same order as the full check.
            if !containersInside.isEmpty {
                let r = rel()
                if let hit = containersInside.first(where: { $0.rel == r }) { return hit.reason }
            }
            if !treesInside.isEmpty {
                let r = rel()
                if let hit = treesInside.first(where: { SafetyGuard.isSameOrInside(r, $0.rel) }) { return hit.reason }
            }
            // 3. Names. Every folder above was checked by name on the way down.
            if NeverTouchList.protectedComponentNames.contains(key) { return ProtectionReason(kind: .protectedName, matched: key) }
            if key.contains("."), let ext = key.split(separator: ".").last.map(String.init),
               NeverTouchList.userBundleExtensions.contains(ext) {
                return ProtectionReason(kind: .userLibrary, matched: key)
            }
            if SafetyGuard.isCredentialName(key) { return ProtectionReason(kind: .credential, matched: key) }
            // 4. Databases, except under cache roots.
            if key.contains("."), let ext = key.split(separator: ".").last.map(String.init),
               NeverTouchList.databaseExtensions.contains(ext) {
                if databasesExempt { return nil }
                let r = rel()
                if exemptInside.contains(where: { SafetyGuard.isInside(r, $0) }) { return nil }
                if SafetyGuard.isInsideContainerCaches(topKey + "/" + r, homeKey: homeKey) { return nil }
                return ProtectionReason(kind: .database, matched: key)
            }
            return nil
        }
    }

    /// `comparisonKey` for one name, with a fast path for plain ASCII.
    static func fastKey(_ name: String) -> String {
        var ascii = true
        var upper = false
        for b in name.utf8 {
            if b >= 0x80 { ascii = false; break }
            if b >= 0x41 && b <= 0x5A { upper = true }
        }
        if ascii { return upper ? String(decoding: name.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }, as: UTF8.self) : name }
        return comparisonKey(name)
    }
}
