import Darwin
import Foundation
import IOKit

// Live figures about this Mac, read with public, read-only calls. Nothing here changes the system.

// MARK: CPU

/// Cumulative CPU ticks for the whole machine.
public struct CPUTicks: Sendable, Equatable {
    public var user: UInt64
    public var system: UInt64
    public var idle: UInt64
    public var nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// Share of all cores in use between two readings, 0...1.
public struct CPULoad: Sendable, Equatable {
    public var user: Double
    public var system: Double
    public var total: Double { min(1, user + system) }

    public init(user: Double, system: Double) {
        self.user = user
        self.system = system
    }

    public static func between(_ a: CPUTicks, _ b: CPUTicks) -> CPULoad {
        func d(_ x: UInt64, _ y: UInt64) -> Double { y >= x ? Double(y - x) : 0 }
        let user = d(a.user, b.user) + d(a.nice, b.nice)
        let system = d(a.system, b.system)
        let all = user + system + d(a.idle, b.idle)
        guard all > 0 else { return CPULoad(user: 0, system: 0) }
        return CPULoad(user: user / all, system: system / all)
    }
}

// MARK: Memory

/// The kernel's own memory pressure level: what decides whether the Mac feels slow, unlike
/// "free memory", which macOS keeps low on purpose by caching.
public enum MemoryPressure: Sendable, Equatable {
    case normal, warning, critical, unknown

    /// Maps `kern.memorystatus_vm_pressure_level` (1 normal, 2 warning, 4 critical).
    public init(sysctlLevel: Int) {
        switch sysctlLevel {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }

    public var title: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Elevated"
        case .critical: "High"
        case .unknown: "Unknown"
        }
    }

    public var explanation: String {
        switch self {
        case .normal: "Your apps have the memory they need. Unused memory is used as cache, which is good."
        case .warning: "macOS is compressing memory and using swap to keep up. Quitting a heavy app you are not using helps."
        case .critical: "Memory is short and the Mac may feel slow. Quit apps or browser tabs you do not need."
        case .unknown: "macOS did not report its memory pressure."
        }
    }
}

/// Page counts from `host_statistics64(HOST_VM_INFO64)`.
public struct VMPages: Sendable, Equatable {
    public var free: UInt64 = 0
    public var active: UInt64 = 0
    public var inactive: UInt64 = 0
    public var speculative: UInt64 = 0
    public var wired: UInt64 = 0
    public var compressed: UInt64 = 0
    public var purgeable: UInt64 = 0
    public var external: UInt64 = 0
    public var `internal`: UInt64 = 0

    public init() {}
}

/// Memory as Activity Monitor explains it: app memory, wired, compressed, cached files, swap.
public struct MemoryStats: Sendable, Equatable {
    public var total: Int64
    public var app: Int64
    public var wired: Int64
    public var compressed: Int64
    public var cached: Int64
    public var swapUsed: Int64
    public var swapTotal: Int64
    public var pressure: MemoryPressure

    /// App memory, wired and compressed: what is really taken.
    public var used: Int64 { app + wired + compressed }

    public init(pages: VMPages, pageSize: Int64, total: Int64, swapUsed: Int64, swapTotal: Int64, pressure: MemoryPressure) {
        func b(_ p: UInt64) -> Int64 { Int64(p) * pageSize }
        self.total = total
        app = max(0, b(pages.internal) - b(pages.purgeable))
        wired = b(pages.wired)
        compressed = b(pages.compressed)
        cached = b(pages.external) + b(pages.purgeable)
        self.swapUsed = swapUsed
        self.swapTotal = swapTotal
        self.pressure = pressure
    }
}

// MARK: Thermal, battery

public enum ThermalLevel: Sendable, Equatable {
    case nominal, fair, serious, critical

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    public var title: String {
        switch self {
        case .nominal: "Cool"
        case .fair: "Warm"
        case .serious: "Hot, slowing down"
        case .critical: "Very hot"
        }
    }
}

public struct BatteryHealth: Sendable, Equatable {
    public var cycleCount: Int
    public var designCapacity: Int
    public var maxCapacity: Int
    public var condition: String?

    /// Capacity left compared with new, 0...1.
    public var health: Double { designCapacity > 0 ? min(1, Double(maxCapacity) / Double(designCapacity)) : 0 }

    /// Reads the AppleSmartBattery registry properties. Desktops report a battery entry with
    /// zeros, which means there is no battery.
    public static func from(properties p: [String: Any]) -> BatteryHealth? {
        func int(_ key: String) -> Int? { (p[key] as? NSNumber)?.intValue }
        if let installed = p["BatteryInstalled"] as? Bool, !installed { return nil }
        guard let design = int("DesignCapacity"), design > 0 else { return nil }
        let max = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity") ?? 0
        guard max > 0 else { return nil }
        return BatteryHealth(cycleCount: int("CycleCount") ?? 0, designCapacity: design, maxCapacity: max,
                             condition: p["BatteryHealthCondition"] as? String)
    }
}

// MARK: Reading

public enum SystemSampler {
    public static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return CPUTicks(user: UInt64(t.0), system: UInt64(t.1), idle: UInt64(t.2), nice: UInt64(t.3))
    }

    public static func memory() -> MemoryStats? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        var pages = VMPages()
        pages.free = UInt64(stats.free_count)
        pages.active = UInt64(stats.active_count)
        pages.inactive = UInt64(stats.inactive_count)
        pages.speculative = UInt64(stats.speculative_count)
        pages.wired = UInt64(stats.wire_count)
        pages.compressed = UInt64(stats.compressor_page_count)
        pages.purgeable = UInt64(stats.purgeable_count)
        pages.external = UInt64(stats.external_page_count)
        pages.internal = UInt64(stats.internal_page_count)
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        return MemoryStats(pages: pages, pageSize: Int64(getpagesize()), total: Int64(ProcessInfo.processInfo.physicalMemory),
                           swapUsed: hasSwap ? Int64(swap.xsu_used) : 0, swapTotal: hasSwap ? Int64(swap.xsu_total) : 0,
                           pressure: pressure())
    }

    public static func pressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .unknown }
        return MemoryPressure(sysctlLevel: Int(level))
    }

    public static func bootTime() -> Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }

    public static func thermal() -> ThermalLevel { ThermalLevel(ProcessInfo.processInfo.thermalState) }

    public static func battery() -> BatteryHealth? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        return BatteryHealth.from(properties: dict)
    }
}
