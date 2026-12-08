import Foundation

/// A compact record of the disk after an index: folder sizes down to a few levels, and how
/// full the volume was.
public struct DiskSnapshot: Codable, Sendable, Hashable {
    public var date: Date
    public var root: String
    public var used: Int64
    public var total: Int64
    /// Folder path -> size in bytes.
    public var folders: [String: Int64]

    public init(date: Date, root: String, used: Int64, total: Int64, folders: [String: Int64]) {
        self.date = date
        self.root = root
        self.used = used
        self.total = total
        self.folders = folders
    }

    /// Keeps folders down to `depth` levels below the root that are at least `minimum` bytes,
    /// the largest `cap` of them.
    public static func make(date: Date, root: String, used: Int64, total: Int64, entries: [(path: String, size: Int64)],
                            depth: Int = 4, minimum: Int64 = 20_000_000, cap: Int = 3000) -> DiskSnapshot {
        let base = root.hasSuffix("/") ? root : root + "/"
        let kept = entries.filter { e in
            guard e.size >= minimum, e.path.hasPrefix(base) else { return false }
            return e.path.dropFirst(base.count).split(separator: "/").count <= depth
        }.sorted { $0.size > $1.size }.prefix(cap)
        return DiskSnapshot(date: date, root: root, used: used, total: total,
                            folders: Dictionary(kept.map { ($0.path, $0.size) }, uniquingKeysWith: max))
    }
}

/// All snapshots in one file in Application Support, thinned as they age and capped in size,
/// so nothing ever needs deleting.
public struct SnapshotStore: Sendable {
    public var url: URL
    public static let maxBytes = 6_000_000

    public init(url: URL) {
        self.url = url
    }

    public static func standard() -> SnapshotStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SnapshotStore(url: base.appendingPathComponent("Macnolia/disk-history.json"))
    }

    public func load() -> [DiskSnapshot] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return ((try? decoder.decode([DiskSnapshot].self, from: data)) ?? []).sorted { $0.date < $1.date }
    }

    @discardableResult
    public func append(_ snapshot: DiskSnapshot) throws -> [DiskSnapshot] {
        var all = Self.thin(load() + [snapshot], now: snapshot.date)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var data = try encoder.encode(all)
        while data.count > Self.maxBytes, all.count > 2 {
            all.remove(at: 1)   // the oldest after the first, so the longest view survives
            data = try encoder.encode(all)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return all
    }

    /// Everything from the last two days; then the newest per day for a month; then the newest
    /// per week. At most 120 snapshots.
    public static func thin(_ snapshots: [DiskSnapshot], now: Date) -> [DiskSnapshot] {
        let cal = Calendar(identifier: .gregorian)
        var keep: [String: DiskSnapshot] = [:]
        for s in snapshots.sorted(by: { $0.date < $1.date }) {
            let age = now.timeIntervalSince(s.date)
            let key: String
            if age < 2 * 86_400 {
                key = "r\(s.date.timeIntervalSince1970)"
            } else if age < 31 * 86_400 {
                let c = cal.dateComponents([.year, .month, .day], from: s.date)
                key = "d\(c.year!)-\(c.month!)-\(c.day!)"
            } else {
                let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: s.date)
                key = "w\(c.yearForWeekOfYear!)-\(c.weekOfYear!)"
            }
            keep[key] = s   // later snapshots replace earlier ones in the same slot
        }
        return Array(keep.values.sorted { $0.date < $1.date }.suffix(120))
    }
}

public struct FolderChange: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var before: Int64
    public var after: Int64
    public var delta: Int64 { after - before }
}

/// What grew and shrank between two snapshots.
public struct GrowthReport: Sendable {
    public var from: DiskSnapshot
    public var to: DiskSnapshot
    public var growers: [FolderChange]
    public var shrinkers: [FolderChange]

    public var usedDelta: Int64 { to.used - from.used }

    /// Compares folder by folder. A folder is left out when one of its subfolders explains most
    /// of its change, so the list names the most specific place.
    public static func diff(_ a: DiskSnapshot, _ b: DiskSnapshot, minimum: Int64 = 50_000_000) -> GrowthReport {
        let paths = Set(a.folders.keys).union(b.folders.keys)
        let changes = paths.map { FolderChange(path: $0, before: a.folders[$0] ?? 0, after: b.folders[$0] ?? 0) }
            .filter { abs($0.delta) >= minimum }
        func specific(_ list: [FolderChange]) -> [FolderChange] {
            list.filter { parent in
                !list.contains { child in
                    child.path.hasPrefix(parent.path + "/") && Double(child.delta) >= 0.8 * Double(parent.delta)
                        && (child.delta > 0) == (parent.delta > 0)
                }
            }
        }
        let grew = specific(changes.filter { $0.delta > 0 }).sorted { $0.delta > $1.delta }
        let shrank = specific(changes.filter { $0.delta < 0 }.map { FolderChange(path: $0.path, before: -$0.before, after: -$0.after) })
            .map { FolderChange(path: $0.path, before: -$0.before, after: -$0.after) }
            .sorted { $0.delta < $1.delta }
        return GrowthReport(from: a, to: b, growers: grew, shrinkers: shrank)
    }

    /// Change per project folder (a direct child of a project root).
    public func byProject(roots: [String]) -> [FolderChange] {
        let all = Set(from.folders.keys).union(to.folders.keys)
        return all.filter { p in roots.contains { root in
            p.hasPrefix(root + "/") && !p.dropFirst(root.count + 1).contains("/")
        } }
        .map { FolderChange(path: $0, before: from.folders[$0] ?? 0, after: to.folders[$0] ?? 0) }
        .filter { $0.delta != 0 }
        .sorted { abs($0.delta) > abs($1.delta) }
    }
}

public enum DiskForecast {
    /// Days until the disk is full at the current rate: a least-squares line through used space
    /// over time. Needs three snapshots across two days, and a rising trend.
    public static func daysUntilFull(_ snapshots: [DiskSnapshot]) -> Double? {
        guard snapshots.count >= 3, let first = snapshots.first, let last = snapshots.last,
              last.date.timeIntervalSince(first.date) >= 2 * 86_400 else { return nil }
        let xs = snapshots.map { $0.date.timeIntervalSince(first.date) / 86_400 }
        let ys = snapshots.map { Double($0.used) }
        let n = Double(xs.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        let sxx = zip(xs, xs).map { ($0 - mx) * ($1 - mx) }.reduce(0, +)
        guard sxx > 0 else { return nil }
        let slope = zip(xs, ys).map { ($0 - mx) * ($1 - my) }.reduce(0, +) / sxx
        guard slope > 1_000_000 else { return nil }   // under 1 MB a day is no trend
        return Double(last.total - last.used) / slope
    }
}
