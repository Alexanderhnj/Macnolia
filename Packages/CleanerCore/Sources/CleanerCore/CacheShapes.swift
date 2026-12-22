import Darwin
import Foundation

/// The shapes of cache folders found by structure rather than by a fixed path. The scan finds
/// them with these, and the re-check right before a clean asks the same questions again.
/// Read-only: names, links and process ids only.
public enum CacheShapes {
    /// Whether a folder name looks like a bundle id: at least three dot-separated parts of
    /// letters, digits, - or _, the first starting with a letter or being a ten-character
    /// team id. `com.example.app` does, `Google`, `io.sentry` and `node-gyp` do not.
    public static func looksLikeBundleID(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }),
              let first = parts.first else { return false }
        return first.first?.isLetter == true || first.count == 10
    }

    /// Apple's own ids; their caches belong to macOS and are left to it.
    public static func isApple(_ id: String) -> Bool {
        let lower = id.lowercased()
        return lower.hasPrefix("com.apple.") || lower.hasPrefix("group.com.apple.")
    }

    // MARK: Chromium and Electron apps

    /// The cache folders Chromium keeps inside an app's own data folder. Everything else
    /// there (Local Storage, IndexedDB, Cookies, databases, settings) is the person's.
    public static let chromiumCacheFolders = [
        "Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache",
        "ShaderCache", "Service Worker/CacheStorage",
    ]

    /// Files Chromium writes into every data folder it owns.
    static let chromiumMarkers = ["Local State", "Preferences", "Local Storage", "Network Persistent State", "Cookies", "Network"]

    /// Whether a folder is a Chromium or Electron app's data folder: two of the marker files.
    public static func isChromiumDataFolder(_ path: String) -> Bool {
        var found = 0
        for marker in chromiumMarkers {
            var st = stat()
            if lstat(path + "/" + marker, &st) == 0 { found += 1 }
            if found >= 2 { return true }
        }
        return false
    }

    /// Whether the app that owns a Chromium data folder is running now. Chromium holds a
    /// `SingletonLock` link named `host-pid` while it runs; a live pid means it is open.
    public static func chromiumOwnerRunning(_ dataFolder: String) -> Bool {
        var buffer = [CChar](repeating: 0, count: 1024)
        let n = readlink(dataFolder + "/SingletonLock", &buffer, buffer.count - 1)
        guard n > 0 else { return false }
        let target = String(decoding: buffer[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard let dash = target.lastIndex(of: "-"), let pid = Int32(target[target.index(after: dash)...]), pid > 0 else {
            return true  // a lock we cannot read: treat as running
        }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// For `~/Library/Application Support/<App>/<cache folder>`, the app folder's path.
    public static func chromiumDataFolder(ofMember path: String, home: String) -> String? {
        let root = home + "/Library/Application Support/"
        guard path.hasPrefix(root) else { return nil }
        let rest = path.dropFirst(root.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let app = String(rest[..<slash])
        let inner = String(rest[rest.index(after: slash)...])
        guard !app.isEmpty, !app.hasPrefix("."), chromiumCacheFolders.contains(inner) else { return nil }
        return root + app
    }

    // MARK: Sandboxed apps

    /// For `~/Library/Containers/<id>/Data/Library/Caches/<name>`, the container's id.
    public static func containerID(ofCacheMember path: String, home: String) -> String? {
        let root = home + "/Library/Containers/"
        guard path.hasPrefix(root) else { return nil }
        let parts = path.dropFirst(root.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[1] == "Data", parts[2] == "Library", parts[3] == "Caches",
              !parts[0].isEmpty, !parts[4].isEmpty, !parts[4].hasPrefix(".") else { return nil }
        return String(parts[0])
    }

    // MARK: Tagged caches

    /// The file a tool leaves in a folder to say "everything here can be made again"
    /// (the Cache Directory Tagging Specification). SwiftPM, Cargo, uv and others write it.
    public static let cacheTagName = "CACHEDIR.TAG"
    static let cacheTagSignature = Array("Signature: 8a477f597d28d172789f06886806bc55".utf8)

    /// Whether a folder carries a valid cache tag. Reads only the tag's first 43 bytes, and only
    /// from a plain file: a link with that name does not count.
    public static func isTaggedCache(_ folder: String) -> Bool {
        let fd = open(folder + "/" + cacheTagName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        var buffer = [UInt8](repeating: 0, count: cacheTagSignature.count)
        return read(fd, &buffer, buffer.count) == buffer.count && buffer == cacheTagSignature
    }

    /// Every tagged cache at most `depth` folders below `root`, outermost ones only.
    public static func taggedCaches(under root: String, depth: Int) -> [String] {
        let walked = BulkWalk.walk(root, threads: 4, makeState: { [String]() }) { (found: inout [String], e: BulkEntry) -> BulkVisit in
            switch e.kind {
            case .file:
                if e.depth > 1, e.name == cacheTagName { found.append(e.parent) }
                return .go
            case .directory:
                return e.depth > depth ? .skip : .go
            default:
                return .skip
            }
        }
        var outer: [String] = []
        for rel in walked.states.flatMap({ $0 }).sorted(by: { $0.count != $1.count ? $0.count < $1.count : $0 < $1 }) {
            let path = root + "/" + rel
            if outer.contains(where: { path.hasPrefix($0 + "/") }) { continue }
            if isTaggedCache(path) { outer.append(path) }
        }
        return outer.sorted()
    }

    /// For `~/Library/Caches/<name>` or, when another rule offers a part of it, one of its direct
    /// children `~/Library/Caches/<name>/<child>`: the name. Nil for anything else.
    public static func topCacheFolder(of path: String, home: String) -> String? {
        let root = home + "/Library/Caches/"
        guard path.hasPrefix(root) else { return nil }
        let parts = path.dropFirst(root.count).split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return nil }
        return String(parts[0])
    }

    /// A cache no app and no rule names is left over after this many days without use.
    public static let idleCacheDays = 14

    // MARK: Project build output

    /// Build output of a project untouched for this many days goes with the Safe items.
    public static let idleProjectDays = 30

    /// Every build and dependency folder the project rules know, and the files beside it that prove it.
    public static let buildFolderMarkers: [String: [String]] = [
        "node_modules": ["package.json"], ".next": ["package.json"], "dist": ["package.json"], ".turbo": ["package.json"],
        ".venv": ["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"], "target": ["Cargo.toml"],
        ".build": ["Package.swift"],
    ]

    /// Whether a folder has a build folder's name and still sits beside the file that proves it.
    public static func isBuildFolder(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        func exists(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 }
        return (buildFolderMarkers[name] ?? []).contains { exists(parent + "/" + $0) }
            || (name == ".venv" && exists(path + "/pyvenv.cfg"))
    }

    /// The newest change in a project at most `depth` folders down, build folders and `.git` left out.
    public static func projectActivity(_ project: String, depth: Int = 3) -> Date? {
        let walked = BulkWalk.walk(project, threads: 2, makeState: { 0 }) { (newest: inout Int, e: BulkEntry) -> BulkVisit in
            if e.kind == .directory, buildFolderMarkers[e.name] != nil || e.name == ".git" { return .skip }
            if e.isDataless { return .skip }
            if e.modified > newest { newest = e.modified }
            return e.depth >= depth ? .skip : .go
        }
        let newest = walked.states.max() ?? 0
        return newest > 0 ? Date(timeIntervalSince1970: TimeInterval(newest)) : nil
    }

    /// Build output that comes back by itself on the next build, and the file beside it that
    /// proves what it is. Dependencies someone has to install again (`node_modules`, `.venv`)
    /// are not here.
    public static let selfRebuilding: [String: [String]] = [
        ".build": ["Package.swift"], "target": ["Cargo.toml"],
        ".next": ["package.json"], ".turbo": ["package.json"],
    ]

    /// Whether a folder is such build output, judged by its name and the file beside it.
    public static func isSelfRebuilding(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        return (selfRebuilding[name] ?? []).contains { marker in
            var st = stat()
            return lstat(parent + "/" + marker, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
        }
    }

    // MARK: Temporary files

    /// For a path in the shared temporary folder, whether it is a whole unit that may go: a
    /// direct child, or one session folder of a tool that keeps many (`claude-<uid>/<project>/<session>`).
    /// Anything deeper belongs to a unit that may still be in use.
    public static func isTempUnit(_ path: String, tempDir: String) -> Bool {
        guard path.hasPrefix(tempDir + "/") else { return false }
        let parts = path.dropFirst(tempDir.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let top = parts.first, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }), !isSystemTempName(top) else { return false }
        return holdsTempSessions(top) ? parts.count == 3 : parts.count == 1
    }

    /// A folder in the temporary folder that holds one folder per project, with one per session inside.
    public static func holdsTempSessions(_ name: String) -> Bool {
        name.hasPrefix("claude-") && !name.dropFirst(7).isEmpty && name.dropFirst(7).allSatisfy(\.isNumber)
    }

    /// Sockets and locks macOS and X11 keep there, and Apple's own folders.
    public static func isSystemTempName(_ name: String) -> Bool {
        name.hasPrefix(".") || isApple(name) || name.hasPrefix("powerlog") || name.hasPrefix("com.apple")
    }
}
