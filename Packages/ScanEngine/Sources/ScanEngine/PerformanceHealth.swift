import Foundation

/// Performance's verdict: one headline and six areas, each with what it means and one thing to
/// do. Plain rules on figures macOS already reports; nothing here changes the Mac.
public struct PerformanceHealth: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable {
        case good, watch, act
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Area: String, Sendable, CaseIterable {
        case memory, processor, storage, startup, heat, uptime
    }

    public enum Action: String, Sendable {
        case freeMemory, showProcesses, openSpaceMap, showBackground, showBattery, restartAdvice, none
    }

    public struct Finding: Sendable, Equatable, Identifiable {
        public var id: Area { area }
        public var area: Area
        public var level: Level
        /// The figure, short: "Normal", "12% busy", "38 GB free".
        public var value: String
        /// What it means, one sentence.
        public var meaning: String
        public var action: Action
        public var actionTitle: String
    }

    public struct Input: Sendable {
        public var cpuBusy: Double?            // 0...1
        public var pressure: MemoryPressure?
        public var swapUsed: Int64 = 0
        public var diskFree: Int64?
        public var diskTotal: Int64?
        public var thermal: ThermalLevel = .nominal
        public var uptime: TimeInterval?
        public var backgroundCount: Int?
        public var orphanCount: Int = 0
        public var batteryHealth: Double?      // 0...1, nil on desktops
        public var batteryCondition: String?
        /// The short check is over (or gave up, for example while the window was hidden).
        /// Missing figures then read "could not measure" instead of "measuring".
        public var checkFinished = false
        public init() {}
    }

    public var findings: [Finding]
    public var headline: String
    public var summary: String
    public var level: Level
    /// Memory pressure and processor load were both read. Without them the Mac is never
    /// called healthy.
    public var measured: Bool

    public static func assess(_ i: Input) -> PerformanceHealth {
        var out: [Finding] = []

        // Memory: pressure is what matters, not how full memory looks.
        switch i.pressure ?? .unknown {
        case .critical:
            out.append(.init(area: .memory, level: .act, value: "Critical",
                             meaning: "Apps are waiting for memory, so the Mac feels slow.",
                             action: .freeMemory, actionTitle: "Free Up Memory…"))
        case .warning:
            out.append(.init(area: .memory, level: .watch, value: "Tight",
                             meaning: "macOS is compressing and swapping to keep up.",
                             action: .freeMemory, actionTitle: "Free Up Memory…"))
        case .normal:
            let swap = i.swapUsed > 4_000_000_000
            out.append(.init(area: .memory, level: swap ? .watch : .good, value: "Normal",
                             meaning: swap ? "Fine now, but several GB were swapped to disk earlier."
                                 : "Enough memory for what is running. Full-looking memory is normal on a Mac.",
                             action: .freeMemory, actionTitle: "See What Holds Memory"))
        case .unknown:
            out.append(.init(area: .memory, level: .good, value: i.checkFinished ? "Not measured" : "Measuring",
                             meaning: i.checkFinished ? "Could not read memory pressure from macOS."
                                 : "Reading memory pressure from macOS.", action: .none, actionTitle: ""))
        }

        // Processor.
        if let busy = i.cpuBusy {
            let pct = Int((busy * 100).rounded())
            let level: Level = busy > 0.85 ? .act : busy > 0.6 ? .watch : .good
            out.append(.init(area: .processor, level: level, value: "\(pct)% busy",
                             meaning: level == .good ? "Plenty of headroom right now."
                                 : "Something is keeping the processor busy. The list shows which app.",
                             action: .showProcesses, actionTitle: "Show Busiest Apps"))
        } else {
            out.append(.init(area: .processor, level: .good, value: i.checkFinished ? "Not measured" : "Measuring",
                             meaning: i.checkFinished ? "Could not take two samples. Open the window and check again."
                                 : "Needs two samples, two seconds apart.", action: .showProcesses, actionTitle: "Show Busiest Apps"))
        }

        // Storage: under 10% or 15 GB free slows updates, swap and caches.
        if let free = i.diskFree, let total = i.diskTotal, total > 0 {
            let share = Double(free) / Double(total)
            let level: Level = share < 0.05 || free < 10_000_000_000 ? .act : share < 0.12 || free < 25_000_000_000 ? .watch : .good
            out.append(.init(area: .storage, level: level, value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file) + " free",
                             meaning: level == .good ? "Room for updates, swap and caches."
                                 : "Low space slows macOS updates and memory swap. See what uses it.",
                             action: .openSpaceMap, actionTitle: "Open Space Map"))
        }

        // Startup and background.
        if let n = i.backgroundCount {
            let level: Level = i.orphanCount > 0 ? .watch : n > 40 ? .watch : .good
            out.append(.init(area: .startup, level: level,
                             value: i.orphanCount > 0 ? "\(i.orphanCount) left behind" : "\(n) items",
                             meaning: i.orphanCount > 0 ? "Some start at login for apps that are gone."
                                 : n > 40 ? "Many helpers start with your Mac. Check the ones you do not use."
                                 : "A normal number of helpers start with your Mac.",
                             action: .showBackground, actionTitle: "Review Background Items"))
        } else {
            out.append(.init(area: .startup, level: .good, value: "Checking",
                             meaning: "Listing what starts at login.", action: .showBackground, actionTitle: "Review Background Items"))
        }

        // Heat and battery.
        let heatLevel: Level = i.thermal == .critical || i.thermal == .serious ? .act : i.thermal == .fair ? .watch : .good
        let battery = i.batteryHealth.map { Int(($0 * 100).rounded()) }
        let batteryLevel: Level = (i.batteryHealth ?? 1) < 0.8 ? .watch : .good
        let level = max(heatLevel, batteryLevel)
        var meaning = heatLevel == .good ? "Running cool." : "macOS is slowing things down to cool off."
        if let battery { meaning += " Battery at \(battery)% of new" + (batteryLevel == .watch ? ", worth a service check." : ".") }
        out.append(.init(area: .heat, level: level, value: heatLevel == .good ? "Cool" : heatLevel == .watch ? "Warm" : "Hot",
                         meaning: meaning, action: battery != nil ? .showBattery : .none,
                         actionTitle: battery != nil ? "Battery Settings" : ""))

        // Uptime: a restart clears leaks and finishes updates.
        if let up = i.uptime {
            let days = Int(up / 86_400)
            let level: Level = days >= 14 ? .watch : .good
            out.append(.init(area: .uptime, level: level, value: days == 0 ? "Today" : days == 1 ? "1 day" : "\(days) days",
                             meaning: level == .good ? "Restarted recently enough." : "A restart clears slow-building leaks and finishes updates.",
                             action: level == .good ? .none : .restartAdvice, actionTitle: level == .good ? "" : "How to Restart"))
        }

        let worst = out.map(\.level).max() ?? .good
        let lead = out.filter { $0.level == worst }.first
        let measured = i.cpuBusy != nil && (i.pressure ?? .unknown) != .unknown
        let headline: String
        let summary: String
        switch (worst, lead?.area) {
        case (.good, _) where !measured:
            headline = i.checkFinished ? "Could not measure" : "Measuring…"
            summary = i.checkFinished ? "Memory or processor figures did not arrive. Keep the window open and check again."
                : "Reading memory pressure and processor load."
        case (.good, _):
            headline = "Running smoothly"
            summary = "Memory, processor, storage and heat all look healthy."
        case (_, .memory?): headline = worst == .act ? "Memory is the bottleneck" : "Memory is getting tight"; summary = lead!.meaning
        case (_, .processor?): headline = "The processor is busy"; summary = lead!.meaning
        case (_, .storage?): headline = worst == .act ? "Your disk is nearly full" : "Disk space is getting low"; summary = lead!.meaning
        case (_, .startup?): headline = "Worth a look at what starts at login"; summary = lead!.meaning
        case (_, .heat?): headline = worst == .act ? "Your Mac is running hot" : "Worth a look at heat and battery"; summary = lead!.meaning
        case (_, .uptime?): headline = "Time for a restart"; summary = lead!.meaning
        default: headline = "Running smoothly"; summary = ""
        }
        let order = Area.allCases
        return PerformanceHealth(findings: out.sorted { order.firstIndex(of: $0.area)! < order.firstIndex(of: $1.area)! },
                                 headline: headline, summary: summary, level: worst, measured: measured)
    }
}
