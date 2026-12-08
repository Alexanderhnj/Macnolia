import Foundation

/// A local APFS snapshot. macOS makes these for system updates and Time Machine and
/// releases them on its own when space is needed.
public struct LocalSnapshot: Sendable, Hashable {
    public enum Kind: Sendable { case timeMachine, systemUpdate, other }
    public var name: String
    public var kind: Kind
    public var date: Date?

    public var explanation: String {
        switch kind {
        case .timeMachine: "A Time Machine snapshot. macOS removes it after about a day, or sooner if space runs low."
        case .systemUpdate: "Kept by macOS for a system update so it can be finished or undone. macOS releases it itself."
        case .other: "A snapshot made by macOS or another app. Its space is shared with your files and is not shown in the map."
        }
    }
}

/// Space on the volume that holds a folder, as macOS reports it.
public struct VolumeInfo: Sendable {
    public var name: String
    public var total: Int64
    /// Free right now.
    public var available: Int64
    /// Free once macOS clears what it can on its own (caches it manages, snapshots, iCloud copies).
    public var availableForImportantUse: Int64
    public var snapshots: [LocalSnapshot]

    /// Free space as Finder and System Settings show it: free now plus what macOS clears on its
    /// own for an important write. The one figure the app shows as "free".
    public var free: Int64 { max(available, availableForImportantUse) }

    public var used: Int64 { max(0, total - available) }
    /// Space macOS can free by itself when needed.
    public var purgeable: Int64 { max(0, availableForImportantUse - available) }

    /// Reads the volume figures for `url` (no snapshots; see `localSnapshots`). Always fresh: any
    /// value cached on the URL is dropped first, since a cached figure can be minutes old.
    public static func read(for url: URL) -> VolumeInfo? {
        var url = url
        url.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity else { return nil }
        let available = Int64(v.volumeAvailableCapacity ?? 0)
        return VolumeInfo(name: v.volumeName ?? "Disk", total: Int64(total), available: available,
                          availableForImportantUse: max(available, v.volumeAvailableCapacityForImportantUsage ?? 0),
                          snapshots: [])
    }

    /// Lists local snapshots with `tmutil listlocalsnapshots` (read-only; on the allowlist).
    public static func localSnapshots(runner: CommandRunner = CommandRunner(timeout: .seconds(10))) async -> [LocalSnapshot] {
        guard let out = try? await runner.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]) else { return [] }
        return parseSnapshots(out)
    }

    static func parseSnapshots(_ text: String) -> [LocalSnapshot] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("com.") else { return nil }
            if line.hasPrefix("com.apple.TimeMachine.") {
                // com.apple.TimeMachine.2026-11-16-101530.local
                let stamp = line.dropFirst("com.apple.TimeMachine.".count).prefix(17)
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy-MM-dd-HHmmss"
                return LocalSnapshot(name: line, kind: .timeMachine, date: f.date(from: String(stamp)))
            }
            if line.hasPrefix("com.apple.os.update") { return LocalSnapshot(name: line, kind: .systemUpdate, date: nil) }
            return LocalSnapshot(name: line, kind: .other, date: nil)
        }
    }
}
