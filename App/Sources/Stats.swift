import Foundation
import Observation

/// Local, private counters: what Macnolia has done on this Mac. One small JSON file in
/// ~/Library/Application Support/Macnolia/stats.json. Never sent anywhere.
@MainActor @Observable
final class Stats {
    static let shared = Stats()

    enum Kind: String, Codable, CaseIterable {
        case clean, putBack, memoryFreed, appUpdated, appUninstalled, scan
    }

    struct Event: Codable, Hashable {
        var date: Date
        var kind: Kind
        /// Bytes freed (clean, memory) or 0.
        var bytes: Int64
        /// Items moved, put back, apps updated or uninstalled.
        var count: Int
        var module: String?
    }

    private(set) var events: [Event] = []
    private let file: URL

    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Macnolia/stats.json")
        if let data = try? Data(contentsOf: self.file),
           let saved = try? JSONDecoder.stats.decode([Event].self, from: data) { events = saved }
        #if DEBUG
        if AppSettings.args.contains("--stats-demo") { events = Self.demo }
        #endif
    }

    func record(_ kind: Kind, bytes: Int64 = 0, count: Int = 1, module: String? = nil) {
        guard bytes > 0 || count > 0 else { return }
        #if DEBUG
        // Demo, fixture and screenshot runs never count.
        let args = AppSettings.args
        if args.contains("--stats-demo") || args.contains("--effects-ignore-visibility") || args.contains("--autostart")
            || args.contains("--autoscan") || CleanStore.demoRun || AppsStore.fixture != nil { return }
        #endif
        events.append(Event(date: Date(), kind: kind, bytes: max(0, bytes), count: max(0, count), module: module))
        if events.count > 20_000 { events.removeFirst(events.count - 20_000) }
        save()
    }

    private func save() {
        let events = events, file = file
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder.stats.encode(events) { try? data.write(to: file, options: .atomic) }
        }
    }

    // MARK: Totals

    func total(_ kind: Kind) -> Int64 { events.filter { $0.kind == kind }.reduce(0) { $0 + $1.bytes } }
    func count(_ kind: Kind) -> Int { events.filter { $0.kind == kind }.reduce(0) { $0 + $1.count } }
    func times(_ kind: Kind) -> Int { events.filter { $0.kind == kind }.count }

    var spaceFreed: Int64 { total(.clean) }
    var biggestClean: Int64 { events.filter { $0.kind == .clean }.map(\.bytes).max() ?? 0 }
    var firstUse: Date? { events.map(\.date).min() }

    /// Bytes freed per week for the last `weeks` weeks, oldest first.
    func weekly(_ weeks: Int = 12, now: Date = Date()) -> [(start: Date, bytes: Int64)] {
        let cal = Calendar.current
        let thisWeek = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return (0..<weeks).reversed().map { back in
            let start = cal.date(byAdding: .weekOfYear, value: -back, to: thisWeek) ?? thisWeek
            let end = cal.date(byAdding: .weekOfYear, value: 1, to: start) ?? start
            let bytes = events.filter { $0.kind == .clean && $0.date >= start && $0.date < end }.reduce(0) { $0 + $1.bytes }
            return (start, bytes)
        }
    }

    /// Weeks in a row, ending this week or last, with at least one clean or scan.
    func streak(now: Date = Date()) -> Int {
        let cal = Calendar.current
        let weeks = Set(events.filter { $0.kind == .clean || $0.kind == .scan }
            .compactMap { cal.dateInterval(of: .weekOfYear, for: $0.date)?.start })
        guard var week = cal.dateInterval(of: .weekOfYear, for: now)?.start else { return 0 }
        if !weeks.contains(week) { week = cal.date(byAdding: .weekOfYear, value: -1, to: week) ?? week }
        var n = 0
        while weeks.contains(week) {
            n += 1
            week = cal.date(byAdding: .weekOfYear, value: -1, to: week) ?? week
        }
        return n
    }

    #if DEBUG
    /// Made-up history for screenshots (`--stats-demo`); never saved.
    static var demo: [Event] {
        let now = Date()
        var out: [Event] = []
        let gb: Int64 = 1_000_000_000
        for (days, kind, bytes, count) in [(80, Kind.scan, 0, 1), (79, .clean, 3 * gb, 412), (62, .scan, 0, 1), (61, .clean, gb / 2, 88),
                                            (45, .appUpdated, 0, 4), (40, .scan, 0, 1), (39, .clean, 7 * gb, 1_204), (33, .memoryFreed, 2 * gb, 6),
                                            (26, .scan, 0, 1), (25, .clean, 2 * gb, 301), (24, .putBack, 0, 3), (18, .appUninstalled, 0, 2),
                                            (12, .scan, 0, 1), (11, .clean, 4 * gb, 560), (5, .scan, 0, 1), (4, .clean, gb + gb / 3, 140),
                                            (3, .appUpdated, 0, 2), (1, .memoryFreed, gb, 3)] as [(Int, Kind, Int64, Int)] {
            out.append(Event(date: now.addingTimeInterval(-Double(days) * 86_400), kind: kind, bytes: bytes, count: count, module: nil))
        }
        return out
    }
    #endif
}

private extension JSONEncoder {
    static var stats: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
}

private extension JSONDecoder {
    static var stats: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
