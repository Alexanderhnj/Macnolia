import Foundation

/// One simulator device, with the memory it holds while booted.
public struct SimulatorDevice: Sendable, Identifiable, Hashable {
    public var id: String { udid }
    public var udid: String
    public var name: String
    public var runtime: String
    public var deviceType: String
    public var state: String
    public var isAvailable: Bool
    public var diskSize: Int64
    public var lastUsed: Date?
    /// Memory of the simulator's processes (0 when shut down).
    public var memory: Int64

    public var isBooted: Bool { state == "Booted" }

    public init(udid: String, name: String, runtime: String, deviceType: String, state: String, isAvailable: Bool,
                diskSize: Int64, lastUsed: Date?, memory: Int64) {
        self.udid = udid
        self.name = name
        self.runtime = runtime
        self.deviceType = deviceType
        self.state = state
        self.isAvailable = isAvailable
        self.diskSize = diskSize
        self.lastUsed = lastUsed
        self.memory = memory
    }
}

public struct SimulatorRuntime: Sendable, Identifiable, Hashable {
    public var id: String { identifier }
    public var identifier: String
    public var name: String
    public var build: String
    public var size: Int64
    public var lastUsed: Date?
    /// Devices that need this runtime and would stop working without it.
    public var dependents: [String]
    /// The runtime of the simulator SDK in the installed Xcode, which builds run against.
    public var matchesInstalledSDK: Bool = false

    /// Why removing it is not offered, or nil.
    public var protectedReason: String? {
        if !dependents.isEmpty { return "Needed by \(dependents.count) simulator\(dependents.count == 1 ? "" : "s")" }
        if matchesInstalledSDK { return "The installed Xcode builds for this runtime" }
        return nil
    }

    /// Whether `name` ("iOS 26.1") is the runtime of an SDK version ("26.1", "26.1.1").
    static func matches(name: String, sdkVersion: String) -> Bool {
        guard name.hasPrefix("iOS ") else { return false }
        let a = name.dropFirst(4).split(separator: ".").prefix(2)
        let b = sdkVersion.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".").prefix(2)
        return !a.isEmpty && a.elementsEqual(b)
    }
}

public struct SimulatorReport: Sendable {
    public var devices: [SimulatorDevice]
    public var runtimes: [SimulatorRuntime]

    public var booted: [SimulatorDevice] { devices.filter(\.isBooted) }
    public var bootedMemory: Int64 { booted.reduce(0) { $0 + $1.memory } }
    public var deviceDisk: Int64 { devices.reduce(0) { $0 + $1.diskSize } }
    public var runtimeDisk: Int64 { runtimes.reduce(0) { $0 + $1.size } }

    public init(devices: [SimulatorDevice], runtimes: [SimulatorRuntime]) {
        self.devices = devices
        self.runtimes = runtimes
    }

    /// Assembles the report from simctl's JSON and a process table.
    public static func make(devicesJSON: String, runtimesJSON: String, table: ProcessTable,
                            launchdSimArgs: [Int32: [String]], sdkVersion: String? = nil) -> SimulatorReport {
        let memory = memoryByDevice(table: table, launchdSimArgs: launchdSimArgs)
        let devices = Providers.parseDevices(devicesJSON).map { d in
            SimulatorDevice(udid: d.udid, name: d.name, runtime: d.runtime, deviceType: d.deviceType, state: d.state,
                            isAvailable: d.isAvailable, diskSize: d.dataSize ?? 0, lastUsed: d.lastUsed,
                            memory: d.state == "Booted" ? memory[d.udid] ?? 0 : 0)
        }
        let runtimes = Providers.parseRuntimes(runtimesJSON).map { r in
            SimulatorRuntime(identifier: r.identifier, name: r.name, build: r.build, size: r.size, lastUsed: r.lastUsed,
                             dependents: devices.filter { $0.runtime == r.name }.map(\.name).sorted(),
                             matchesInstalledSDK: sdkVersion.map { SimulatorRuntime.matches(name: r.name, sdkVersion: $0) } ?? false)
        }
        return SimulatorReport(devices: devices, runtimes: runtimes)
    }

    /// Each booted simulator runs under its own launchd_sim, whose arguments name the device
    /// folder. Its memory is that launchd_sim and everything started under it.
    public static func memoryByDevice(table: ProcessTable, launchdSimArgs: [Int32: [String]]) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for (pid, args) in launchdSimArgs {
            guard let udid = udid(inArguments: args) else { continue }
            out[udid, default: 0] += table.family(of: pid).reduce(0) { $0 + $1.footprint }
        }
        return out
    }

    static func udid(inArguments args: [String]) -> String? {
        for arg in args {
            guard let r = arg.range(of: "/Devices/") else { continue }
            let rest = arg[r.upperBound...].prefix(36)
            if UUID(uuidString: String(rest)) != nil { return String(rest) }
        }
        return nil
    }
}

/// What each simulator plan does. All of them go through simctl (RemovalService's
/// SimulatorRemover), each checked again on a fresh read right before it runs.
public enum SimulatorPlan: Sendable, Hashable {
    case shutDown(SimulatorDevice)
    case erase(SimulatorDevice)
    case removeDevice(SimulatorDevice)
    case removeRuntime(SimulatorRuntime)

    /// Disk returned (estimates: erase keeps the device's empty skeleton).
    public var disk: Int64 {
        switch self {
        case .shutDown: 0
        case .erase(let d): max(0, d.diskSize - Self.emptyDeviceSize)
        case .removeDevice(let d): d.diskSize
        case .removeRuntime(let r): r.size
        }
    }

    /// Memory returned.
    public var memory: Int64 {
        switch self {
        case .shutDown(let d), .erase(let d), .removeDevice(let d): d.isBooted ? d.memory : 0
        case .removeRuntime: 0
        }
    }

    public var command: String {
        switch self {
        case .shutDown(let d): "xcrun simctl shutdown \(d.udid)"
        case .erase(let d): "xcrun simctl erase \(d.udid)"
        case .removeDevice(let d): "xcrun simctl delete \(d.udid)"
        case .removeRuntime(let r): "xcrun simctl runtime delete \(r.identifier)"
        }
    }

    /// Devices that stop working (removing a runtime).
    public var breaks: [String] {
        if case .removeRuntime(let r) = self { return r.dependents }
        return []
    }

    /// A freshly erased device still keeps about this much.
    static let emptyDeviceSize: Int64 = 250_000_000
}

/// Reads simulators through simctl (read-only) and the process table.
public struct SimulatorScanner: Sendable {
    public var xcrunPath: String?
    public var runner: CommandRunner

    public init(xcrunPath: String?, runner: CommandRunner = CommandRunner()) {
        self.xcrunPath = xcrunPath
        self.runner = runner
    }

    public func scan(table: ProcessTable = .live()) async -> SimulatorReport? {
        guard let xcrun = xcrunPath,
              let devices = try? await runner.run(xcrun, ["simctl", "list", "-j", "devices"]) else { return nil }
        let runtimes = (try? await runner.run(xcrun, ["simctl", "runtime", "list", "-j"])) ?? "{}"
        let sdk = try? await runner.run(xcrun, ["--sdk", "iphonesimulator", "--show-sdk-version"])
        var args: [Int32: [String]] = [:]
        for row in table.rows.values where row.name == "launchd_sim" {
            args[row.pid] = ProcessTable.arguments(of: row.pid)
        }
        return SimulatorReport.make(devicesJSON: devices, runtimesJSON: runtimes, table: table, launchdSimArgs: args, sdkVersion: sdk)
    }
}
