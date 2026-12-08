import CleanerCore
import Darwin
import Foundation
import RuleCatalog

/// Remembers folder sizes so a rescan is fast.
///
/// In memory, an entry is reused while the folder's own modification time is unchanged and it
/// is younger than `maxAge`. With a `file`, the sizes are kept on disk between launches together
/// with the FSEvents event id of when they were good: before each scan, `prepare()` reads what
/// macOS logged since then and forgets every size under a folder that changed, so the rest are
/// reused for any age. When the log cannot say (it was reset, events were dropped, it is slow),
/// everything is measured again. Sizes are for display; a clean measures again before acting.
public actor SizeCache {
    struct Entry: Codable {
        var seconds: Int
        var nanos: Int
        var result: SizeResult
        var measuredAt: Date
    }

    struct Saved: Codable {
        var version = 1
        var eventID: UInt64
        var logID: String
        var root: String
        var entries: [String: Entry]
    }

    private var entries: [String: Entry] = [:]
    public let maxAge: TimeInterval
    public let file: URL?
    /// The folder whose changes are followed (the home folder).
    public let root: URL
    /// The event id the entries are good up to, once checked against FSEvents.
    private var eventID: UInt64?
    private var logID: String?
    private var loaded = false
    public private(set) var hits = 0
    public private(set) var misses = 0
    /// How many saved sizes the last `prepare()` dropped, and whether it dropped them all.
    public private(set) var lastDropped = 0
    public private(set) var lastFullReset = false

    public init(maxAge: TimeInterval = 600, file: URL? = nil,
                root: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.maxAge = maxAge
        self.file = file
        self.root = root
    }

    /// The cache file in Macnolia's own folder in Application Support.
    public static func defaultFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Macnolia/size-cache.json")
    }

    static func key(_ path: String) -> String { PathExpander.canonicalSystemAliases(path) }

    func lookup(_ path: String, seconds: Int, nanos: Int) -> SizeResult? {
        let key = Self.key(path)
        if let e = entries[key], e.seconds == seconds, e.nanos == nanos,
           eventID != nil || Date().timeIntervalSince(e.measuredAt) < maxAge {
            hits += 1
            return e.result
        }
        misses += 1
        return nil
    }

    func store(_ path: String, seconds: Int, nanos: Int, result: SizeResult) {
        entries[Self.key(path)] = Entry(seconds: seconds, nanos: nanos, result: result, measuredAt: Date())
    }

    public func clear() {
        entries.removeAll()
        eventID = nil
    }

    public var count: Int { entries.count }

    /// Call before a scan. Loads the saved sizes once, then forgets every size FSEvents says may
    /// have changed since they were good. Without a file this does nothing.
    public func prepare() {
        guard file != nil else { return }
        let rootPath = Self.key(root.path)
        let now = FSEventsHistory.currentEventID()
        let currentLog = FSEventsHistory.logID(for: root.path)
        if !loaded {
            loaded = true
            if let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data),
               saved.version == 1, saved.root == rootPath {
                entries = saved.entries
                eventID = saved.eventID
                logID = saved.logID
            }
        }
        lastDropped = 0
        lastFullReset = false
        defer {
            eventID = now
            logID = currentLog
        }
        guard let since = eventID else { return }
        guard let currentLog, logID == currentLog,
              let changes = FSEventsHistory.changes(under: rootPath, since: since, until: now) else {
            lastDropped = entries.count
            lastFullReset = true
            entries.removeAll()
            return
        }
        guard !changes.isEmpty else { return }
        let stale = FSEventsHistory.stale(Array(entries.keys), after: changes)
        for key in stale { entries[key] = nil }
        lastDropped = stale.count
    }

    /// Writes the sizes and the event id they are good up to. Without a file this does nothing.
    public func save() {
        guard let file, let eventID, let logID else { return }
        let saved = Saved(eventID: eventID, logID: logID, root: Self.key(root.path), entries: entries)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Measures outside the actor, so several folders are walked at once.
    public nonisolated func size(of url: URL, sizer: DirectorySizer = DirectorySizer()) async -> SizeResult {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return .empty }
        let s = st.st_mtimespec.tv_sec, n = st.st_mtimespec.tv_nsec
        if let cached = await lookup(url.path, seconds: s, nanos: n) { return cached }
        let result: SizeResult = await sizer.measure(url, progress: nil)
        if !result.wasCancelled { await store(url.path, seconds: s, nanos: n, result: result) }
        return result
    }
}
