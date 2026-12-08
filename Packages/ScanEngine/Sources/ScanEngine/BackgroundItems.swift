import Foundation

/// Something that runs in the background: a launchd job from a LaunchAgents or
/// LaunchDaemons folder, one bundled inside an app (registered through SMAppService), or a
/// login item helper app. Read-only: plists are parsed, nothing is loaded or unloaded.
public struct BackgroundItem: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case userAgent, allUsersAgent, daemon, appAgent, appDaemon, loginItemApp

        public var title: String {
            switch self {
            case .userAgent: "Your launch agent"
            case .allUsersAgent: "Launch agent (all users)"
            case .daemon: "Launch daemon (system)"
            case .appAgent: "Agent inside an app"
            case .appDaemon: "Daemon inside an app"
            case .loginItemApp: "Login item helper"
            }
        }
    }

    public var id: String { plistPath }
    public var kind: Kind
    /// The plist (or helper app) that defines the item.
    public var plistPath: String
    public var label: String
    /// The program it runs, resolved to an absolute path where possible.
    public var program: String?
    public var runAtLoad: Bool
    public var keepAlive: Bool
    public var associatedBundleIDs: [String]
    public var ownerName: String?
    public var ownerPath: String?
    public var teamID: String?
    public var programExists: Bool
    /// An installed app signed by the same developer team, when no app claims the item.
    public var sameDeveloperApp: String?
    /// Currently known to launchd (loaded), where launchctl could say.
    public var loaded: Bool?
    public var pid: Int?

    /// The program is gone and no installed app claims the item: probably left behind.
    public var isOrphan: Bool { !programExists && ownerPath == nil }

    /// Runs on its own: loaded in launchd, or set to start at load or stay alive. A plist
    /// bundled in an app that was never registered does neither, so it does not count.
    public var startsAutomatically: Bool { loaded == true || runAtLoad || keepAlive }
}

extension BackgroundItems {
    /// What starts with the Mac, for Performance's startup figure.
    public static func startupCount(_ items: [BackgroundItem]) -> Int { items.filter(\.startsAutomatically).count }
}

/// What a launchd plist says, read defensively.
public struct LaunchdJob: Sendable, Equatable {
    public var label: String
    public var program: String?
    public var bundleProgram: String?
    public var runAtLoad: Bool
    public var keepAlive: Bool
    public var associatedBundleIDs: [String]
}

public enum LaunchdPlistError: Error, Equatable { case tooLarge, notADictionary, noLabel, unreadable }

public enum LaunchdPlist {
    public static let maxSize = 256 * 1024

    public static func parse(_ data: Data) throws -> LaunchdJob {
        guard data.count <= maxSize else { throw LaunchdPlistError.tooLarge }
        guard let any = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            throw LaunchdPlistError.unreadable
        }
        guard let dict = any as? [String: Any] else { throw LaunchdPlistError.notADictionary }
        guard let label = dict["Label"] as? String, !label.isEmpty, label.count < 512 else { throw LaunchdPlistError.noLabel }
        let args = dict["ProgramArguments"] as? [Any]
        let program = (dict["Program"] as? String) ?? (args?.first as? String)
        let keepAlive: Bool = {
            if let b = dict["KeepAlive"] as? Bool { return b }
            return dict["KeepAlive"] is [String: Any]
        }()
        let assoc = (dict["AssociatedBundleIdentifiers"] as? [Any])?.compactMap { $0 as? String }
            ?? (dict["AssociatedBundleIdentifiers"] as? String).map { [$0] } ?? []
        return LaunchdJob(label: label, program: program, bundleProgram: dict["BundleProgram"] as? String,
                          runAtLoad: dict["RunAtLoad"] as? Bool ?? false, keepAlive: keepAlive,
                          associatedBundleIDs: assoc)
    }
}

public enum BackgroundItems {
    public struct Places: Sendable {
        public var userAgents: URL
        public var allUsersAgents: URL
        public var daemons: URL

        public init(home: URL, root: URL = URL(fileURLWithPath: "/")) {
            userAgents = home.appendingPathComponent("Library/LaunchAgents")
            allUsersAgents = root.appendingPathComponent("Library/LaunchAgents")
            daemons = root.appendingPathComponent("Library/LaunchDaemons")
        }
    }

    /// Lists every background item in the given places and inside the installed apps.
    /// `loaded` maps launchd labels to a pid (or nil when loaded but not running).
    public static func scan(places: Places, apps: [InstalledApp], loaded: [String: Int?]?,
                            fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                            teamOf: (String) -> String? = BackgroundItems.teamID(of:)) -> [BackgroundItem] {
        var out: [BackgroundItem] = []
        func add(_ plist: URL, kind: BackgroundItem.Kind, bundle: InstalledApp?) {
            guard let data = try? Data(contentsOf: plist), let job = try? LaunchdPlist.parse(data) else { return }
            var program = job.program
            if program == nil, let bp = job.bundleProgram, let bundle {
                program = (bundle.path as NSString).appendingPathComponent(bp)
            }
            let owner = bundle ?? self.owner(of: job, program: program, apps: apps)
            let exists = program.map { $0.hasPrefix("/") ? fileExists($0) : true } ?? (bundle != nil)
            let state = loaded?[job.label]
            let team = owner?.teamID ?? (exists ? program.flatMap(teamOf) : nil)
            let sibling = owner == nil ? team.flatMap { t in apps.first { $0.teamID == t && !$0.isSystem }?.name } : nil
            out.append(BackgroundItem(kind: kind, plistPath: plist.path, label: job.label, program: program,
                                      runAtLoad: job.runAtLoad, keepAlive: job.keepAlive,
                                      associatedBundleIDs: job.associatedBundleIDs,
                                      ownerName: owner?.name, ownerPath: owner?.path,
                                      teamID: team,
                                      programExists: exists, sameDeveloperApp: sibling,
                                      loaded: loaded.map { _ in state != nil }, pid: state ?? nil))
        }
        for (dir, kind) in [(places.userAgents, BackgroundItem.Kind.userAgent),
                            (places.allUsersAgents, .allUsersAgent), (places.daemons, .daemon)] {
            for plist in plists(in: dir) { add(plist, kind: kind, bundle: nil) }
        }
        for app in apps where !app.isSystem {
            let lib = URL(fileURLWithPath: app.path).appendingPathComponent("Contents/Library")
            for plist in plists(in: lib.appendingPathComponent("LaunchAgents")) { add(plist, kind: .appAgent, bundle: app) }
            for plist in plists(in: lib.appendingPathComponent("LaunchDaemons")) { add(plist, kind: .appDaemon, bundle: app) }
            let loginItems = lib.appendingPathComponent("LoginItems")
            for helper in (try? FileManager.default.contentsOfDirectory(atPath: loginItems.path)) ?? [] where helper.hasSuffix(".app") {
                let url = loginItems.appendingPathComponent(helper)
                let id = Bundle(url: url)?.bundleIdentifier ?? helper
                let state = loaded?[id]
                out.append(BackgroundItem(kind: .loginItemApp, plistPath: url.path, label: id, program: url.path,
                                          runAtLoad: false, keepAlive: false, associatedBundleIDs: [app.bundleID],
                                          ownerName: app.name, ownerPath: app.path, teamID: app.teamID, programExists: true,
                                          sameDeveloperApp: nil,
                                          loaded: loaded.map { _ in state != nil }, pid: state ?? nil))
            }
        }
        return out
    }

    public static func teamID(of path: String) -> String? { Signing.read(URL(fileURLWithPath: path)).teamID }

    static func plists(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".plist") }
            .sorted()
            .map { dir.appendingPathComponent($0) }
    }

    /// The installed app a job belongs to: its program lives inside the app, it names the
    /// app as associated, or its label starts with the app's bundle id.
    public static func owner(of job: LaunchdJob, program: String?, apps: [InstalledApp]) -> InstalledApp? {
        if let program, let app = apps.first(where: { program.hasPrefix($0.path + "/") }) { return app }
        if let app = apps.first(where: { a in job.associatedBundleIDs.contains { a.bundleIDs.contains($0) || $0 == a.bundleID } }) {
            return app
        }
        return apps.filter { !$0.bundleID.isEmpty && (job.label == $0.bundleID || job.label.hasPrefix($0.bundleID + ".")) }
            .max { $0.bundleID.count < $1.bundleID.count }
    }

    /// Parses `launchctl list` (PID, Status, Label columns) into label → pid.
    public static func parseLaunchctlList(_ text: String) -> [String: Int?] {
        var out: [String: Int?] = [:]
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            let label = cols[2...].joined(separator: "\t")
            guard !label.isEmpty else { continue }
            out[label] = Int(cols[0])
        }
        return out
    }

    /// Parses the `services = { … }` block of `launchctl print system` into label → pid.
    public static func parseLaunchctlPrint(_ text: String) -> [String: Int?] {
        var out: [String: Int?] = [:]
        var inServices = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "services = {" { inServices = true; continue }
            guard inServices else { continue }
            if line == "}" { break }
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard cols.count >= 3, let pid = Int(cols[0]) else { continue }
            out[String(cols.last!)] = pid > 0 ? pid : nil
        }
        return out
    }

    /// Asks launchd what is loaded, read-only (`launchctl list` and `launchctl print system`).
    public static func loadedJobs(runner: CommandRunner = CommandRunner(timeout: .seconds(10))) async -> [String: Int?]? {
        guard let user = try? await runner.run("/bin/launchctl", ["list"]) else { return nil }
        var out = parseLaunchctlList(user)
        if let system = try? await runner.run("/bin/launchctl", ["print", "system"]) {
            out.merge(parseLaunchctlPrint(system)) { a, _ in a }
        }
        return out
    }
}
