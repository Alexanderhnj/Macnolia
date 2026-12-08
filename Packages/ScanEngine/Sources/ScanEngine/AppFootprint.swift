import CoreServices
import Foundation
import SafetyGuard
import Synchronization

// What an app leaves around the system, for the Uninstaller to show. Review only: files are
// matched by name (bundle id, team id, then cautiously by app name) and measured, never opened.

public struct RelatedFile: Sendable, Hashable, Identifiable {
    public enum Confidence: Int, Sendable, Hashable, Comparable {
        /// Named after the app's bundle id (or one of its helpers').
        case bundleID = 0
        /// A group container of the app's developer (team id).
        case teamID = 1
        /// Only the folder name looks like the app's name. Never ticked; check before removing.
        case possible = 2

        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        public var title: String {
            switch self {
            case .bundleID: "Matched by bundle id"
            case .teamID: "Matched by developer"
            case .possible: "Possible match, check before removing"
            }
        }
    }

    public var id: String { path }
    public var path: String
    public var category: String
    public var confidence: Confidence
    public var evidence: String
    /// Allocated bytes; nil when it could not be measured (for example without Full Disk Access).
    public var size: Int64?
    public var modified: Date?
    /// Other installed apps that use the same item (shared group containers).
    public var sharedWith: [String]
    /// Why SafetyGuard keeps this item (logins, conversations, preferences). Protected items
    /// are shown but can never be ticked.
    public var protection: String?
    /// Found under /Library (launch daemons, helper tools, shared support): a system place.
    public var system: Bool

    public init(path: String, category: String, confidence: Confidence, evidence: String, size: Int64? = nil,
                modified: Date? = nil, sharedWith: [String] = [], protection: String? = nil, system: Bool = false) {
        self.system = system
        self.path = path
        self.category = category
        self.confidence = confidence
        self.evidence = evidence
        self.size = size
        self.modified = modified
        self.sharedWith = sharedWith
        self.protection = protection
    }

    public var isProtected: Bool { protection != nil }

    /// How safe this item is to remove, shown on every row.
    public enum Safety: Sendable, Hashable {
        case safe, yourCall, protected

        public var title: String {
            switch self {
            case .safe: "Safe"
            case .yourCall: "Your call"
            case .protected: "Protected"
            }
        }
    }

    /// Categories that hold the person's documents and databases for sandboxed and document
    /// apps, or are shared with the developer's other apps.
    static let personalCategories: Set<String> = ["Container", "Group container", "Application Support"]

    public var safety: Safety {
        if isProtected { return .protected }
        if confidence != .bundleID || !sharedWith.isEmpty || system || path.hasPrefix("/Library/")
            || Self.personalCategories.contains(category) { return .yourCall }
        return .safe
    }

    /// One line on why this item has its label.
    public var safetyReason: String {
        switch safety {
        case .protected: return protection ?? evidence
        case .safe: return evidence
        case .yourCall:
            var why = evidence
            if !sharedWith.isEmpty { why += ". Also used by \(sharedWith.joined(separator: ", "))" }
            else if system || path.hasPrefix("/Library/") { why += ". A system place, shared by every user" }
            else if Self.personalCategories.contains(category), confidence == .bundleID { why += ". May hold your documents and databases" }
            return why
        }
    }

    /// Whether the Uninstaller ticks this item when the person picks its app: only Safe items.
    public var ticksByDefault: Bool { safety == .safe }

    public var name: String { (path as NSString).lastPathComponent }
}

/// Files of an app that is no longer installed, grouped by its bundle id.
public struct LeftoverSet: Sendable, Hashable, Identifiable {
    public var id: String { bundleID }
    public var bundleID: String
    /// A readable name guessed from the bundle id.
    public var name: String
    public var files: [RelatedFile]
    public var evidence: String

    public var size: Int64 { files.reduce(0) { $0 + ($1.size ?? 0) } }
    /// Bytes of the files that can be removed (SafetyGuard protects none of them).
    public var removableSize: Int64 { files.filter { $0.protection == nil }.reduce(0) { $0 + ($1.size ?? 0) } }
    public var unmeasured: Int { files.filter { $0.size == nil }.count }
    public var lastModified: Date? { files.compactMap(\.modified).max() }

    public init(bundleID: String, name: String, files: [RelatedFile], evidence: String) {
        self.bundleID = bundleID
        self.name = name
        self.files = files
        self.evidence = evidence
    }
}

public struct FootprintOptions: Sendable {
    public var home: URL
    /// Also look in /Library (launch daemons, helper tools, shared support files).
    public var systemLibrary: URL?
    /// Whether to measure inside Containers and Group Containers. Without Full Disk Access
    /// macOS asks the user first, so the app passes false and shows those sizes as unknown.
    public var measureContainers: Bool
    /// How long to wait for a folder listing before treating it as blocked by macOS.
    public var listingTimeout: Duration

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, systemLibrary: URL? = URL(fileURLWithPath: "/Library"),
                measureContainers: Bool, listingTimeout: Duration = .seconds(2)) {
        self.home = home
        self.systemLibrary = systemLibrary
        self.measureContainers = measureContainers
        self.listingTimeout = listingTimeout
    }
}

public enum AppFootprint {
    /// Places apps keep their files, with how each entry is named.
    struct Place {
        var category: String
        var rel: String
        var system = false
        /// Only GUI apps create entries here, so a bundle id here is evidence of an app.
        var appOnly = false
        var container = false
    }

    static let places: [Place] = [
        Place(category: "Container", rel: "Library/Containers", appOnly: true, container: true),
        Place(category: "Group container", rel: "Library/Group Containers", container: true),
        Place(category: "Application Support", rel: "Library/Application Support"),
        Place(category: "Caches", rel: "Library/Caches"),
        Place(category: "Preferences", rel: "Library/Preferences", appOnly: true),
        Place(category: "Preferences", rel: "Library/Preferences/ByHost", appOnly: true),
        Place(category: "Saved state", rel: "Library/Saved Application State", appOnly: true),
        Place(category: "Logs", rel: "Library/Logs"),
        Place(category: "Web data", rel: "Library/HTTPStorages", appOnly: true),
        Place(category: "Web data", rel: "Library/WebKit", appOnly: true),
        Place(category: "Cookies", rel: "Library/Cookies", appOnly: true),
        Place(category: "App scripts", rel: "Library/Application Scripts", appOnly: true),
        Place(category: "Launch agent", rel: "Library/LaunchAgents"),
        Place(category: "Launch agent", rel: "LaunchAgents", system: true),
        Place(category: "Launch daemon", rel: "LaunchDaemons", system: true),
        Place(category: "Helper tool", rel: "PrivilegedHelperTools", system: true),
        Place(category: "Application Support", rel: "Application Support", system: true),
        Place(category: "Caches", rel: "Caches", system: true),
    ]

    /// Whether `entry` (a file or folder name) is named after `id`: the id itself, or the id
    /// followed by a dot and more (".plist", ".savedState", ".helper").
    public static func entry(_ entry: String, matches id: String) -> Bool {
        let e = entry.lowercased(), i = id.lowercased()
        return e == i || (e.hasPrefix(i + ".") && e.count > i.count + 1)
    }

    /// Strict name comparison for the cautious tier: letters and digits only, case-folded.
    static func normalized(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: One app

    /// Files that belong to `app`, best evidence first. `others` are the other installed apps,
    /// used to spot shared group containers and to avoid claiming another app's files.
    public static func related(to app: InstalledApp, others: [InstalledApp], options: FootprintOptions) -> [RelatedFile] {
        let ids = app.bundleIDs.filter { !$0.isEmpty }
        let names = Set([app.name, (app.path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")]
            .map(normalized).filter { $0.count >= 3 })
        let otherIDs = others.filter { $0.path != app.path }
        var out: [RelatedFile] = []
        var seen = Set<String>()

        for place in places {
            guard let base = baseURL(place, options) else { continue }
            guard let entries = list(base, timeout: options.listingTimeout) else { continue }
            for e in entries where !e.hasPrefix(".") {
                let path = base.appendingPathComponent(e).path
                guard !seen.contains(path) else { continue }
                // 1. Bundle id (the app's own or a helper's), including "group.<id>".
                if let id = ids.first(where: { entry(e, matches: $0) || entry(e, matches: "group." + $0) }) {
                    // A longer id of another installed app wins (com.foo.app.pro vs com.foo.app).
                    if otherIDs.contains(where: { o in o.bundleIDs.contains { $0.count > id.count && entry(e, matches: $0) } }) { continue }
                    // Another installed app uses the same id: shared, so never ticked for the user.
                    let sharing = otherIDs.filter { $0.bundleIDs.contains(id) }.map(\.name)
                    seen.insert(path)
                    out.append(RelatedFile(path: path, category: place.category, confidence: .bundleID,
                                           evidence: "Named after \(id)", sharedWith: sharing, system: place.system))
                    continue
                }
                // 2. Team id: group containers are named "<TEAMID>.<name>".
                if place.container, let team = app.teamID, e.hasPrefix(team + ".") {
                    seen.insert(path)
                    let shared = otherIDs.filter { $0.teamID == team }.map(\.name)
                    out.append(RelatedFile(path: path, category: place.category, confidence: .teamID,
                                           evidence: "Group container of the app's developer (\(team))", sharedWith: shared,
                                           system: place.system))
                    continue
                }
                // 3. Exactly the app's name, in places where apps name folders after themselves.
                if !place.appOnly, !place.container, ["Application Support", "Caches", "Logs"].contains(place.category),
                   names.contains(normalized((e as NSString).deletingPathExtension)),
                   !otherIDs.contains(where: { normalized($0.name) == normalized((e as NSString).deletingPathExtension) }) {
                    seen.insert(path)
                    out.append(RelatedFile(path: path, category: place.category, confidence: .possible,
                                           evidence: "Folder has the app's name, \"\(e)\"", system: place.system))
                }
            }
        }
        return guarded(out, home: options.home, ownIDs: Array(ids))
            .sorted { ($0.confidence, $0.category, $0.path) < ($1.confidence, $1.category, $1.path) }
    }

    // MARK: Leftovers

    /// Files named after apps that are not installed. A bundle id counts only when it appears
    /// somewhere only apps write (containers, preferences, saved state, web data), and is
    /// neither an installed app's (or helper's) id nor known to Launch Services.
    public static func leftovers(installed: [InstalledApp], options: FootprintOptions,
                                 isKnownApp: (String) -> Bool = launchServicesKnows) -> [LeftoverSet] {
        let installedIDs = installed.flatMap(\.bundleIDs).map { $0.lowercased() }
        // Team ids are uppercase; entry ids are compared lowercased below.
        let installedTeams = Set(installed.compactMap { $0.teamID?.lowercased() })
        var byID: [String: [RelatedFile]] = [:]
        var appEvidence: [String: Set<String>] = [:]

        for place in places {
            guard let base = baseURL(place, options), let entries = list(base, timeout: options.listingTimeout) else { continue }
            for e in entries where !e.hasPrefix(".") {
                guard let id = bundleID(fromEntry: e, place: place) else { continue }
                let lower = id.lowercased()
                if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.com.apple.") || systemIDs.contains(lower) { continue }
                if installedIDs.contains(where: { lower == $0 || lower.hasPrefix($0 + ".") || $0.hasPrefix(lower + ".") }) { continue }
                let path = base.appendingPathComponent(e).path
                byID[lower, default: []].append(RelatedFile(path: path, category: place.category, confidence: .bundleID,
                                                            evidence: "Named after \(id)", system: place.system))
                if place.appOnly { appEvidence[lower, default: []].insert(place.category) }
            }
        }
        var sets: [LeftoverSet] = []
        for (id, files) in byID {
            guard let evidence = appEvidence[id], !evidence.isEmpty else { continue }
            guard !isKnownApp(id) else { continue }
            // A team-prefixed group container of a developer whose other apps are installed is
            // shared; leave it to those apps.
            if let team = id.split(separator: ".").first.map(String.init), team.count == 10,
               team.allSatisfy({ $0.isLetter || $0.isNumber }), installedTeams.contains(team.lowercased()) { continue }
            let places = evidence.sorted().joined(separator: ", ").lowercased()
            sets.append(LeftoverSet(bundleID: id, name: readableName(id), files: guarded(files, home: options.home, ownIDs: [id]).sorted { $0.path < $1.path },
                                    evidence: "No installed app uses \(id); found in \(places)"))
        }
        return sets.sorted { $0.bundleID < $1.bundleID }
    }

    /// Marks what SafetyGuard protects. Its answer is final, with one exception SafetyGuard itself
    /// names: an app's own preference file, matched by bundle id, when that app is the one being
    /// uninstalled or is gone (`SafetyGuard.isOwnPreferenceFile`).
    static func guarded(_ files: [RelatedFile], home: URL, ownIDs: [String] = []) -> [RelatedFile] {
        files.map { f in
            var f = f
            let url = URL(fileURLWithPath: f.path)
            let ownPrefs = f.confidence == .bundleID && f.sharedWith.isEmpty
                && ownIDs.contains { SafetyGuard.isOwnPreferenceFile(url, bundleID: $0, home: home) }
            f.protection = ownPrefs ? nil : SafetyGuard.protection(for: url, home: home)?.description
            return f
        }
    }

    /// The bundle id an entry is named after, if it looks like one.
    static func bundleID(fromEntry e: String, place: Place) -> String? {
        var name = e
        for suffix in [".savedState", ".plist", ".binarycookies"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        if place.rel.hasSuffix("ByHost") {
            // com.foo.app.<hardware uuid>
            let parts = name.split(separator: ".")
            if parts.count > 3, let last = parts.last, last.count >= 8, last.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
                name = parts.dropLast().joined(separator: ".")
            }
        }
        if name.hasPrefix("group.") { name = String(name.dropFirst(6)) }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }),
              let first = parts.first, first.first?.isLetter == true || first.count == 10 else { return nil }
        return name
    }

    static func readableName(_ id: String) -> String {
        let parts = id.split(separator: ".")
        guard let last = parts.last else { return id }
        let generic: Set<String> = ["mac", "macos", "app", "desktop", "osx", "helper", "client"]
        let pick = generic.contains(String(last).lowercased()) && parts.count > 2 ? parts[parts.count - 2] : last
        return String(pick).prefix(1).uppercased() + String(pick).dropFirst()
    }

    /// macOS components that are not apps but write to the same places.
    static let systemIDs: Set<String> = ["org.cups.printingprefs", "com.microsoft.autoupdate2", "com.microsoft.autoupdate.fba"]

    public static func launchServicesKnows(_ id: String) -> Bool {
        guard let urls = LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL] else { return false }
        return !urls.isEmpty
    }

    // MARK: Measuring

    /// Fills in sizes and dates. Containers are measured only when allowed.
    public static func measure(_ files: [RelatedFile], options: FootprintOptions) async -> [RelatedFile] {
        await withTaskGroup(of: (Int, RelatedFile).self) { group in
            for (i, f) in files.enumerated() {
                group.addTask {
                    var f = f
                    let url = URL(fileURLWithPath: f.path)
                    // Other apps' containers: without Full Disk Access even reading their
                    // attributes makes macOS ask the user and wait, so they are not touched.
                    let inContainer = f.path.contains("/Library/Containers/") || f.path.contains("/Library/Group Containers/")
                    if inContainer, !options.measureContainers { return (i, f) }
                    var st = stat()
                    guard lstat(f.path, &st) == 0 else { return (i, f) }
                    f.modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                    if (st.st_mode & S_IFMT) == S_IFDIR {
                        let r = await DirectorySizer().measure(url)
                        f.size = r.allocated.bytes
                    } else {
                        f.size = Int64(st.st_blocks) * 512
                    }
                    return (i, f)
                }
            }
            var out = files
            for await (i, f) in group { out[i] = f }
            return out
        }
    }

    // MARK: Listing

    static func baseURL(_ place: Place, _ options: FootprintOptions) -> URL? {
        if place.system { return options.systemLibrary?.appendingPathComponent(place.rel) }
        return options.home.appendingPathComponent(place.rel)
    }

    /// Lists a folder, giving up after `timeout` (macOS may hold the call while it asks the
    /// user for permission; that answer is the user's, so it is never waited for here).
    static func list(_ url: URL, timeout: Duration) -> [String]? {
        let box = Mutex<[String]??>(nil)
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let names = try? FileManager.default.contentsOfDirectory(atPath: url.path)
            box.withLock { $0 = .some(names) }
            done.signal()
        }
        let ms = Int(timeout.components.seconds * 1000 + timeout.components.attoseconds / 1_000_000_000_000_000)
        guard done.wait(timeout: .now() + .milliseconds(ms)) == .success else { return nil }
        return box.withLock { $0 } ?? nil
    }
}
