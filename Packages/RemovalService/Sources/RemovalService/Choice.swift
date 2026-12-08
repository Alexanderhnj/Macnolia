import CleanerCore
import Darwin
import Foundation
import RuleCatalog
import SafetyGuard

/// Checks one path right before it moves. `Revalidator` checks scan results against their
/// rules; `ChoiceChecker` checks files the user picked by hand.
public protocol PathChecker: Sendable {
    func check(_ member: PlannedMember, of item: PlannedItem) -> Revalidator.Verdict
}

extension Revalidator: PathChecker {}

/// What kind of hand-picked path this is. It only changes what may sit *inside* a folder:
/// the folder itself always passes the full never-touch check.
public enum ChoiceScope: String, Sendable, Hashable, CaseIterable {
    /// Your own files: anything protected inside keeps the whole folder.
    case personal
    /// A folder a tool rebuilds (node_modules, .build, .venv, target, .next, dist, .turbo, a
    /// DerivedData folder). Package checkouts and test keys inside it (`.git`, `*.pem`, `*.key`,
    /// databases) belong to the downloaded packages, so they do not keep it. Only when the top
    /// folder really is one of these kinds; otherwise it is checked like `personal`.
    case buildFolder
    /// A git worktree checkout. Its own top-level `.git` file (a pointer to the main repository's
    /// `worktrees` folder) is expected; build folders inside follow `buildFolder`. Everything
    /// else protected inside (like `.env`) keeps it.
    case worktree
    /// One of an app's own folders, removed with the app as one unit when it is uninstalled (or
    /// is a leftover of an app that is gone).
    /// Only a
    /// folder named after the app's bundle id, directly in a place apps keep their data
    /// (`appDataPlaces`). Inside it, the app's databases, web storage and documents go with it;
    /// credentials and keys (keychains, keys, tokens, vaults, wallets) still keep the folder, and
    /// so does anything that is a never-touch place itself. Links inside are removed as links;
    /// what they point to is never followed or touched.
    case appData

    public var ruleID: String { self == .personal ? ChoicePlan.ruleID : ChoicePlan.ruleID + "." + rawValue }

    static func of(ruleID: String) -> ChoiceScope? { allCases.first { $0.ruleID == ruleID } }

    /// Folder names that `buildFolder` accepts as the top.
    public static let buildNames: Set<String> = ["node_modules", ".build", ".venv", "target", ".next", "dist", ".turbo", "DerivedData"]
}

/// One thing the user ticked by hand: a large file, a duplicate copy, an app or its leftovers.
public struct ChosenPath: Sendable, Hashable {
    public var id: String
    public var title: String
    public var url: URL
    public var scope: ChoiceScope
    /// The app this path belongs to, for `.appData`.
    public var ownerBundleID: String?

    public init(id: String, title: String, url: URL, scope: ChoiceScope = .personal, ownerBundleID: String? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.scope = scope
        self.ownerBundleID = ownerBundleID
    }
}

/// Plans for things the user picked by hand. They are always the user's own choice, ticked one
/// by one, and go to the Trash with a receipt so they can be put back, or, with `permanent`
/// (the "Delete right away" setting), are deleted for good after the same checks.
public enum ChoicePlan {
    /// The rule id written into receipts for hand-picked items.
    public static let ruleID = "user.choice"

    /// Freezes the picked paths with their identity now, so anything that changes between the
    /// confirmation and the move is left alone. Paths that are already gone are dropped.
    public static func build(_ picked: [ChosenPath], sizes: [String: Int64], permanent: Bool = false, now: Date = .now) -> RemovalPlan {
        let items = picked.compactMap { p -> PlannedItem? in
            guard let identity = FileIdentity.of(p.url) else { return nil }
            return PlannedItem(id: p.id, title: p.title, ruleID: p.scope.ruleID, tier: .review, ownerBundleID: p.ownerBundleID,
                               size: ByteCount(sizes[p.id] ?? 0), members: [PlannedMember(url: p.url, identity: identity)],
                               permanent: permanent)
        }
        return RemovalPlan(items: items, stage: "choice", createdAt: now)
    }
}

/// The checks for hand-picked paths. The user chose them, so their own files may go; what may
/// never go is anything macOS, logins, keys, app databases, libraries or whole personal folders.
public struct ChoiceChecker: PathChecker {
    public var home: URL
    /// Bundle identifiers of apps running now: a running app or its data is left alone.
    public var runningBundleIDs: Set<String>
    /// Folders apps can be uninstalled from, besides the home folder.
    public var appFolders: [URL]
    public var walkEntryLimit = 20_000_000
    public var walkTimeLimit: Duration = .seconds(120)

    public init(home: URL, runningBundleIDs: Set<String>, appFolders: [URL] = [URL(fileURLWithPath: "/Applications")]) {
        self.home = home
        self.runningBundleIDs = runningBundleIDs
        self.appFolders = appFolders
    }

    /// The user's own folders: their contents may be picked, the folders themselves never.
    static let ownFolders: Set<String> = ["Documents", "Desktop", "Pictures", "Movies", "Music", "Downloads", "Public", "Sites"]

    /// Why a path may never be picked, or nil when it may. Read-only and lexical, except for
    /// reading an app bundle's identifier.
    public func refusal(for url: URL) -> String? {
        let path = PathExpander.canonicalSystemAliases(url.standardizedFileURL.path)
        let homePath = PathExpander.canonicalSystemAliases(home.standardizedFileURL.path)
        let inHome = path.hasPrefix(homePath + "/")
        let appFolder = appFolders.first { path.hasPrefix(PathExpander.canonicalSystemAliases($0.path) + "/") }
        guard inHome || appFolder != nil else { return "Outside your home folder and Applications" }
        if let appFolder {
            // Only a whole app directly inside Applications, and never one of Apple's.
            let rel = String(path.dropFirst(PathExpander.canonicalSystemAliases(appFolder.path).count + 1))
            guard !rel.contains("/"), rel.hasSuffix(".app") else { return "Only whole apps go from Applications" }
            if let id = Bundle(url: URL(fileURLWithPath: path))?.bundleIdentifier, id.hasPrefix("com.apple.") {
                return "Part of macOS"
            }
        }
        if let reason = Self.guardReason(URL(fileURLWithPath: path), home: home) { return reason }
        if path.hasSuffix(".app"), let id = Bundle(url: URL(fileURLWithPath: path))?.bundleIdentifier,
           runningBundleIDs.contains(id) {
            return "Quit the app first"
        }
        if inHome, path.contains("/Library/"), let owner = runningBundleIDs.first(where: { path.contains("/" + $0) }) {
            return "Quit \(owner) first"
        }
        return nil
    }

    /// What inside a picked folder keeps the whole folder, by scope.
    static func insideReason(_ url: URL, top: String, scope: ChoiceScope, home: URL) -> String? {
        guard let reason = guardReason(url, home: home) else { return nil }
        guard scope != .personal, let hit = SafetyGuard.protection(for: url, home: home) else { return reason }
        // Only names that belong to downloaded packages; never a personal place, a system place
        // or anything else.
        let packageKinds: Set<ProtectionReason.Kind> = [.protectedName, .credential, .database]
        guard packageKinds.contains(hit.kind) else { return reason }
        let rel = url.path.dropFirst(top.count + 1).split(separator: "/").map(String.init)
        let topName = (top as NSString).lastPathComponent
        let topParent = ((top as NSString).deletingLastPathComponent as NSString).lastPathComponent
        switch scope {
        case .personal, .appData:
            return reason
        case .buildFolder:
            return isBuildFolder(name: topName, parent: topParent) ? nil : reason
        case .worktree:
            if rel == [".git"], isWorktreePointer(url) { return nil }
            // Inside a build folder of the worktree (not the first level of the checkout).
            if rel.dropLast().contains(where: { ChoiceScope.buildNames.contains($0) }) { return nil }
            return reason
        }
    }

    // MARK: App data

    /// Where apps keep their own data, relative to the home folder. Preferences are not here:
    /// SafetyGuard keeps all of ~/Library/Preferences.
    public static let appDataPlaces = [
        "Library/Containers", "Library/Group Containers", "Library/Application Support", "Library/Caches",
        "Library/Saved Application State", "Library/Logs", "Library/HTTPStorages", "Library/WebKit",
        "Library/Application Scripts",
    ]

    /// Whether `path` is one of the app's own folders: directly inside an `appDataPlaces` place
    /// and named after `bundleID` (the id itself, "<id>.<more>", or "group.<id>"). Never an
    /// Apple app's.
    public static func isAppOwnFolder(_ path: String, bundleID: String, home: URL) -> Bool {
        let id = bundleID.lowercased()
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }), !id.hasPrefix("com.apple."), !id.contains("/") else { return false }
        let p = PathExpander.canonicalSystemAliases(URL(fileURLWithPath: path).standardizedFileURL.path).lowercased()
        let h = PathExpander.canonicalSystemAliases(home.standardizedFileURL.path).lowercased()
        let name = (p as NSString).lastPathComponent
        let parent = (p as NSString).deletingLastPathComponent
        guard appDataPlaces.contains(where: { parent == h + "/" + $0.lowercased() }) else { return false }
        return [id, "group." + id].contains { name == $0 || (name.hasPrefix($0 + ".") && name.count > $0.count + 1) }
    }

    /// What inside an app's own folder stays: credentials and keys (keychains, keys, tokens,
    /// vaults, wallets) are kept in place while the rest goes; a never-touch place keeps the
    /// whole folder. The app's databases, web storage and documents belong to the app.
    static func appDataInside(_ url: URL, name: String, home: URL) -> Revalidator.Inside {
        guard let hit = SafetyGuard.protection(for: url, home: home) else { return .fine }
        switch hit.kind {
        case .database, .userLibrary: return .fine
        case .protectedName: return hit.matched == "keychains" ? .keep(name) : .fine
        case .credential: return .keep(name)
        default: return .problem(Revalidator.Problem(message: "Holds something protected (\(hit))", isGuard: false))
        }
    }

    static func isBuildFolder(name: String, parent: String) -> Bool {
        ChoiceScope.buildNames.contains(name) || parent == "DerivedData"
    }

    /// A worktree's `.git` is a small regular file: `gitdir: <repo>/.git/worktrees/<name>`.
    static func isWorktreePointer(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size < 4096,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.hasPrefix("gitdir: ") && line.contains("/.git/worktrees/") && !line.contains("\n")
    }

    /// The never-touch check for hand-picked paths: SafetyGuard's, except that files inside the
    /// user's own folders (not the folders themselves) may go, unless they look sensitive.
    static func guardReason(_ url: URL, home: URL) -> String? {
        guard let reason = SafetyGuard.protection(for: url, home: home) else { return nil }
        let folder = String(reason.matched.dropFirst(2))
        if reason.kind == .personalLocation, ownFolders.contains(folder) {
            // The folder itself, or anything above it, never goes: only what is inside it.
            let own = PathExpander.canonicalSystemAliases(home.appendingPathComponent(folder).standardizedFileURL.path)
            let path = PathExpander.canonicalSystemAliases(url.standardizedFileURL.path)
            guard path.lowercased().hasPrefix(own.lowercased() + "/") else { return "\(reason)" }
            return SafetyGuard.sensitiveContent(for: url).map { "\($0)" }
        }
        return "\(reason)"
    }

    public func check(_ member: PlannedMember, of item: PlannedItem) -> Revalidator.Verdict {
        guard let scope = ChoiceScope.of(ruleID: item.ruleID) else { return .skip("Not a hand-picked item") }
        let path = PathExpander.canonicalSystemAliases(member.url.standardizedFileURL.path)
        guard let identity = member.identity else { return .skip("Review it again first") }
        guard let now = FileIdentity.of(URL(fileURLWithPath: path)) else { return .alreadyGone }
        guard now.isSameFile(as: identity), identity.isDirectory == now.isDirectory else { return .skip("Changed since you picked it") }
        if now.isSymlink { return .skip("Is a link, so it is left alone") }
        // Reached without links higher up.
        let parent = (path as NSString).deletingLastPathComponent
        guard let real = realpath(parent, nil) else { return .skip("Its folder could not be checked") }
        let resolved = PathExpander.canonicalSystemAliases(String(cString: real)) + "/" + (path as NSString).lastPathComponent
        free(real)
        guard resolved == path else { return .skip("Reached through a link, so it is left alone") }
        let home = home
        // An uninstalled app's own preference file (SafetyGuard.isOwnPreferenceFile): a plain file only.
        if scope == .appData, let id = item.ownerBundleID,
           SafetyGuard.isOwnPreferenceFile(URL(fileURLWithPath: path), bundleID: id, home: home) {
            guard !now.isDirectory else { return .skip("Not a preference file", guardRefusal: false) }
            if runningBundleIDs.contains(id) { return .skip("Quit the app first", guardRefusal: false) }
            var st = stat()
            return .ok(bytes: lstat(path, &st) == 0 ? Int64(st.st_size) : 0)
        }
        if let reason = refusal(for: URL(fileURLWithPath: path)) { return .skip(reason, guardRefusal: false) }
        if scope == .appData {
            guard let id = item.ownerBundleID, Self.isAppOwnFolder(path, bundleID: id, home: home) else {
                return .skip("Not named after the app's bundle id, so it is left alone", guardRefusal: false)
            }
            let walk = Revalidator.walk(path, device: identity.device, entryLimit: walkEntryLimit, timeLimit: walkTimeLimit,
                                        classify: { entry in
                // A link is removed as a link; only its own name is checked.
                Self.appDataInside(URL(fileURLWithPath: path + "/" + entry.relativePath), name: entry.name, home: home)
            })
            if let problem = walk.problem { return .skip(problem.message, guardRefusal: problem.isGuard) }
            return walk.verdict
        }
        let walk = Revalidator.walk(path, device: identity.device, entryLimit: walkEntryLimit, timeLimit: walkTimeLimit) { entry in
            let url = URL(fileURLWithPath: path + "/" + entry.relativePath)
            return Self.insideReason(url, top: path, scope: scope, home: home).map {
                Revalidator.Problem(message: "Holds something protected (\($0))", isGuard: false)
            }
        }
        if let problem = walk.problem { return .skip(problem.message, guardRefusal: problem.isGuard) }
        return .ok(bytes: walk.bytes)
    }
}
