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
}
