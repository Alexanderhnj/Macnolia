import Darwin
import Foundation

/// One reading of a process's counters.
public struct ProcessSample: Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var path: String
    /// CPU time used so far, in nanoseconds.
    public var cpuNanos: UInt64
    /// Memory footprint (what Activity Monitor calls Memory), in bytes.
    public var footprint: Int64
    /// Energy used so far, in nanojoules, where the hardware reports it.
    public var energyNJ: UInt64
    public var wakeups: UInt64

    public init(pid: Int32, name: String, path: String, cpuNanos: UInt64, footprint: Int64, energyNJ: UInt64 = 0, wakeups: UInt64 = 0) {
        self.pid = pid
        self.name = name
        self.path = path
        self.cpuNanos = cpuNanos
        self.footprint = footprint
        self.energyNJ = energyNJ
        self.wakeups = wakeups
    }
}

public struct ProcessSnapshot: Sendable {
    public var time: UInt64
    public var samples: [Int32: ProcessSample]
    /// Processes macOS would not let us read (other users', mostly the system's own).
    public var unreadable: Int

    public init(time: UInt64, samples: [Int32: ProcessSample], unreadable: Int) {
        self.time = time
        self.samples = samples
        self.unreadable = unreadable
    }
}

/// A process's use between two snapshots.
public struct ProcessUsage: Sendable, Equatable, Identifiable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var name: String
    public var path: String
    /// Percent of one core (100 = one core fully busy), as Activity Monitor shows it.
    public var cpu: Double
    public var memory: Int64
    /// Average power in watts over the interval (0 where not reported).
    public var power: Double
    public var wakeupsPerSecond: Double

    public init(pid: Int32, name: String, path: String, cpu: Double, memory: Int64, power: Double = 0, wakeupsPerSecond: Double = 0) {
        self.pid = pid
        self.name = name
        self.path = path
        self.cpu = cpu
        self.memory = memory
        self.power = power
        self.wakeupsPerSecond = wakeupsPerSecond
    }

    public static func between(_ a: ProcessSnapshot, _ b: ProcessSnapshot) -> [ProcessUsage] {
        let wall = Double(b.time &- a.time)
        guard wall > 0 else { return [] }
        return b.samples.values.map { s in
            let old = a.samples[s.pid]
            let sameProcess = old?.path == s.path
            func delta(_ x: UInt64?, _ y: UInt64) -> Double {
                guard sameProcess, let x, y >= x else { return 0 }
                return Double(y - x)
            }
            return ProcessUsage(pid: s.pid, name: s.name, path: s.path,
                                cpu: delta(old?.cpuNanos, s.cpuNanos) / wall * 100,
                                memory: s.footprint,
                                power: delta(old?.energyNJ, s.energyNJ) / wall,
                                wakeupsPerSecond: delta(old?.wakeups, s.wakeups) / wall * 1e9)
        }
    }
}

/// Processes of one app (its helpers included), or a single process outside any app.
public struct ProcessGroup: Sendable, Equatable, Identifiable {
    public var id: String { key }
    /// The app bundle path, or the executable path for a process outside an app.
    public var key: String
    public var name: String
    public var isApp: Bool
    public var processes: [ProcessUsage]

    public var cpu: Double { processes.reduce(0) { $0 + $1.cpu } }
    public var memory: Int64 { processes.reduce(0) { $0 + $1.memory } }
    public var power: Double { processes.reduce(0) { $0 + $1.power } }
    public var note: String? { HeavyHelpers.note(for: name) ?? processes.lazy.compactMap { HeavyHelpers.note(for: $0.name) }.first }

    /// Groups processes by the outermost app bundle in their path, so a browser's helpers
    /// count under the browser.
    public static func group(_ usages: [ProcessUsage]) -> [ProcessGroup] {
        var groups: [String: ProcessGroup] = [:]
        for u in usages {
            if let app = outermostApp(u.path) {
                let name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
                groups[app, default: ProcessGroup(key: app, name: name, isApp: true, processes: [])].processes.append(u)
            } else {
                let key = u.path.isEmpty ? "pid:\(u.pid)" : u.path
                groups[key, default: ProcessGroup(key: key, name: u.name, isApp: false, processes: [])].processes.append(u)
            }
        }
        return Array(groups.values)
    }

    public static func outermostApp(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : nil }
        return String(path[..<r.lowerBound]) + ".app"
    }
}

/// Plain words for processes people often find at the top of the list.
public enum HeavyHelpers {
    static let notes: [(String, String)] = [
        ("kernel_task", "macOS itself. It also holds the CPU back on purpose when the Mac is hot, to cool it down."),
        ("WindowServer", "Draws everything on screen. Busy with many windows, external displays or animations."),
        ("mds_stores", "Spotlight indexing. Busy after big file changes or updates, then settles."),
        ("mdworker", "Spotlight reading files to index them. Settles on its own."),
        ("mds", "Spotlight's coordinator. Busy while indexing."),
        ("photoanalysisd", "Photos analysing your library for faces and memories, usually while the Mac is idle."),
        ("mediaanalysisd", "Analysing photos and videos for search. Runs mostly while idle."),
        ("backupd", "Time Machine making a backup."),
        ("softwareupdated", "Checking for or preparing a macOS update."),
        ("cloudd", "iCloud syncing."),
        ("bird", "iCloud Drive syncing files."),
        ("fileproviderd", "Syncing files for iCloud Drive or other cloud storage."),
        ("com.apple.WebKit.WebContent", "A Safari tab or a web view in an app. Each heavy page has its own."),
        ("Google Chrome Helper", "Chrome tabs and extensions; each runs as its own helper."),
        ("Google Chrome Helper (Renderer)", "A Chrome tab or extension."),
        ("SourceKitService", "Xcode's code completion and indexing."),
        ("XCBBuildService", "Xcode building a project."),
        ("node", "A Node.js program: a dev server, a build, or a tool run from a terminal or an app."),
        ("com.docker.backend", "Docker's engine. It keeps memory for its virtual machine while Docker is open."),
        ("com.docker.virtualization", "Docker's virtual machine, sized in Docker's settings."),
        ("Electron", "An app built on Electron, which bundles its own browser."),
        ("coreaudiod", "Sound. Busy while audio plays or apps use the microphone."),
        ("trustd", "Checking certificates and app signatures."),
        ("syspolicyd", "Checking apps before they open."),
        ("corespotlightd", "Apps adding their content to Spotlight."),
        ("ollama", "Running a local AI model, which uses a lot of memory while loaded."),
    ]

    public static func note(for name: String) -> String? {
        if let exact = notes.first(where: { $0.0 == name }) { return exact.1 }
        if name.hasPrefix("mdworker") { return note(for: "mdworker") }
        if name.hasSuffix("Helper (Renderer)") || name.hasSuffix("Helper (GPU)") {
            return "A tab, extension or graphics helper of a browser or Electron app."
        }
        return nil
    }
}

public enum ProcessSampler {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(1, info.denom)))
    }()

    /// Reads every process this user may read. Root processes are counted as unreadable.
    public static func snapshot() -> ProcessSnapshot {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return ProcessSnapshot(time: now, samples: [:], unreadable: 0) }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var samples: [Int32: ProcessSample] = [:]
        var unreadable = 0
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            var info = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard ok == 0 else { unreadable += 1; continue }
            let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            let path = pathLen > 0 ? String(decoding: pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
            var name = (path as NSString).lastPathComponent
            if name.isEmpty {
                var nameBuf = [CChar](repeating: 0, count: 256)
                proc_name(pid, &nameBuf, UInt32(nameBuf.count))
                name = String(decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            let ticks = info.ri_user_time + info.ri_system_time
            samples[pid] = ProcessSample(pid: pid, name: name, path: path,
                                         cpuNanos: ticks &* timebase.numer / timebase.denom,
                                         footprint: Int64(info.ri_phys_footprint),
                                         energyNJ: info.ri_energy_nj,
                                         wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
        }
        return ProcessSnapshot(time: now, samples: samples, unreadable: unreadable)
    }
}
