import CoreServices
import Foundation
import Security
import Synchronization

// App inventory: every app in /Applications and ~/Applications, with where it came from.
// Read-only: bundles are listed and their Info.plist, executable header and signature read.

/// Where an app came from, which decides how its updates can be checked.
public enum AppSource: Sendable, Hashable {
    case appStore
    case homebrew(token: String)
    case sparkle(feed: String)
    case setapp
    case other

    public var title: String {
        switch self {
        case .appStore: "App Store"
        case .homebrew: "Homebrew"
        case .sparkle: "Sparkle"
        case .setapp: "Setapp"
        case .other: "Other"
        }
    }
}

public struct InstalledApp: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var bundleID: String
    public var version: String
    public var build: String
    public var source: AppSource
    /// "Apple silicon", "Intel", or both.
    public var architectures: [String]
    public var teamID: String?
    /// Part of macOS (platform-signed or under /System). Never offered for removal.
    public var isSystem: Bool
    public var lastUsed: Date?
    /// Allocated bytes of the bundle; nil until measured.
    public var size: Int64?
    /// Bundle ids of the app and everything inside it (helpers, extensions, login items).
    public var bundleIDs: Set<String>
    /// SUFeedURL from Info.plist, also kept when another source wins (for example Homebrew).
    public var sparkleFeed: String?

    public init(path: String, name: String, bundleID: String, version: String = "", build: String = "",
                source: AppSource = .other, architectures: [String] = [], teamID: String? = nil,
                isSystem: Bool = false, lastUsed: Date? = nil, size: Int64? = nil,
                bundleIDs: Set<String> = [], sparkleFeed: String? = nil) {
        self.path = path
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.build = build
        self.source = source
        self.architectures = architectures
        self.teamID = teamID
        self.isSystem = isSystem
        self.lastUsed = lastUsed
        self.size = size
        self.bundleIDs = bundleIDs.isEmpty ? [bundleID] : bundleIDs
        self.sparkleFeed = sparkleFeed
    }

    public var displayVersion: String {
        if version.isEmpty { return build }
        if build.isEmpty || build == version { return version }
        return "\(version) (\(build))"
    }
}

public enum AppInventory {
    public static var defaultRoots: [URL] {
        [URL(fileURLWithPath: "/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    /// Lists apps under `roots` (and their subfolders, a few levels deep). `casks` maps app
    /// bundle names (for example "Raycast.app") to the Homebrew cask that installed them.
    public static func scan(roots: [URL] = defaultRoots, casks: [String: String] = [:]) -> [InstalledApp] {
        let bundles = roots.flatMap { findBundles(in: $0, depth: 0) }
        let out = Mutex<[InstalledApp]>([])
        DispatchQueue.concurrentPerform(iterations: bundles.count) { i in
            if let app = read(bundles[i], casks: casks) { out.withLock { $0.append(app) } }
        }
        return out.withLock { $0 }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func findBundles(in dir: URL, depth: Int) -> [URL] {
        guard depth <= 3, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [URL] = []
        for name in names where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            // Symlinked apps are listed where they point only if that is also under a root.
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if name.hasSuffix(".app") {
                out.append(url)
            } else if !name.contains(".") || name.hasSuffix(".localized") {
                out.append(contentsOf: findBundles(in: url, depth: depth + 1))
            }
        }
        return out
    }

    /// Reads one bundle. Returns nil when it has no bundle id.
    public static func read(_ url: URL, casks: [String: String] = [:]) -> InstalledApp? {
        guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String else { return nil }
        let name = (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.deletingPathExtension().lastPathComponent
        let feed = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespaces)
        let signing = Signing.read(url)
        let path = url.path
        let isSystem = path.hasPrefix("/System/") || signing.isPlatform
            || (bundleID.hasPrefix("com.apple.") && signing.teamID == nil)

        let source: AppSource
        if FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path) {
            source = .appStore
        } else if let token = casks[url.lastPathComponent] {
            source = .homebrew(token: token)
        } else if path.hasPrefix("/Applications/Setapp/") || info["SetappLicensing"] != nil {
            source = .setapp
        } else if let feed, !feed.isEmpty {
            source = .sparkle(feed: feed)
        } else {
            source = .other
        }
        let executable = (info["CFBundleExecutable"] as? String).map { url.appendingPathComponent("Contents/MacOS/\($0)") }
        return InstalledApp(
            path: path, name: name, bundleID: bundleID,
            version: info["CFBundleShortVersionString"] as? String ?? "",
            build: info["CFBundleVersion"] as? String ?? "",
            source: source,
            architectures: executable.map(MachO.architectures) ?? [],
            teamID: signing.teamID, isSystem: isSystem, lastUsed: lastUsed(path),
            bundleIDs: nestedBundleIDs(url).union([bundleID]), sparkleFeed: feed)
    }

    /// Bundle ids of helpers, extensions, login items and XPC services inside an app.
    static func nestedBundleIDs(_ app: URL) -> Set<String> {
        var ids = Set<String>()
        let contents = app.appendingPathComponent("Contents")
        for sub in ["PlugIns", "Extensions", "Library/LoginItems", "Library/LaunchServices", "XPCServices", "Helpers",
                    "Library/SystemExtensions", "MacOS"] {
            // Frameworks are left out: their ids (Sparkle, Electron and the like) are shared by
            // many apps and say nothing about which app a file belongs to.
            let dir = contents.appendingPathComponent(sub)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { continue }
            for n in names {
                let bundle = dir.appendingPathComponent(n)
                if let id = (NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
                    ?? NSDictionary(contentsOf: bundle.appendingPathComponent("Resources/Info.plist")))?["CFBundleIdentifier"] as? String {
                    ids.insert(id)
                }
                // Launch services helpers are often bare executables named by bundle id.
                if sub == "Library/LaunchServices", n.contains(".") { ids.insert(n) }
            }
        }
        return ids
    }

    static func lastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(nil, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Parses `brew info --cask --json=v2 --installed` into app bundle name → cask token.
    public static func parseCasks(_ json: String) -> [String: String] {
        guard let start = json.firstIndex(of: "{"),
              let data = String(json[start...]).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = root["casks"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for cask in casks {
            guard let token = cask["token"] as? String else { continue }
            for artifact in cask["artifacts"] as? [[String: Any]] ?? [] {
                for app in artifact["app"] as? [Any] ?? [] {
                    if let name = app as? String {
                        out[(name as NSString).lastPathComponent] = token
                    } else if let d = app as? [String: Any], let target = d["target"] as? String {
                        out[(target as NSString).lastPathComponent] = token
                    }
                }
            }
        }
        return out
    }
}

/// Code signature facts, read without validating (fast, no network).
struct Signing {
    var teamID: String?
    var isPlatform: Bool

    static func read(_ url: URL) -> Signing {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            return Signing(teamID: nil, isPlatform: false)
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return Signing(teamID: nil, isPlatform: false)
        }
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let platform = (dict[kSecCodeInfoPlatformIdentifier as String] as? NSNumber).map { $0.intValue > 0 } ?? false
        return Signing(teamID: team, isPlatform: platform)
    }
}

/// Reads the CPU types from a Mach-O header (the first few bytes of the executable).
enum MachO {
    static let arm64: UInt32 = 0x0100_000C
    static let x86_64: UInt32 = 0x0100_0007

    static func architectures(_ url: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096) else { return [] }
        return architectures(header: data)
    }

    static func architectures(header data: Data) -> [String] {
        guard data.count >= 8 else { return [] }
        let bytes = [UInt8](data)
        func be32(_ o: Int) -> UInt32 { o + 4 <= bytes.count ? bytes[o..<o + 4].reduce(0) { $0 << 8 | UInt32($1) } : 0 }
        func le32(_ o: Int) -> UInt32 { o + 4 <= bytes.count ? bytes[o..<o + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) } : 0 }
        var types: [UInt32] = []
        switch be32(0) {
        case 0xCAFE_BABE, 0xCAFE_BABF:
            let count = Int(min(be32(4), 16))
            let stride = be32(0) == 0xCAFE_BABF ? 32 : 20
            for i in 0..<count { types.append(be32(8 + i * stride)) }
        case 0xCFFA_EDFE, 0xCEFA_EDFE:
            types.append(le32(4))
        default:
            return []
        }
        var out: [String] = []
        if types.contains(arm64) { out.append("Apple silicon") }
        if types.contains(x86_64) { out.append("Intel") }
        return out
    }
}
