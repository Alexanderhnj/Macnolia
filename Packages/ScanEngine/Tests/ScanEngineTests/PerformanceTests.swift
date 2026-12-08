import Foundation
import Testing
@testable import ScanEngine

@Suite("System figures")
struct SystemFigureTests {
    @Test func cpuLoadBetweenTwoReadings() {
        let a = CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
        let b = CPUTicks(user: 160, system: 70, idle: 1070, nice: 20)
        let load = CPULoad.between(a, b)
        #expect(abs(load.user - 0.25) < 1e-9)
        #expect(abs(load.system - 0.0625) < 1e-9)
        #expect(CPULoad.between(b, b).total == 0)
        // A counter that went backwards (wrapped) counts as nothing rather than a huge number.
        #expect(CPULoad.between(b, a).total == 0)
    }

    @Test(arguments: [(1, MemoryPressure.normal), (2, .warning), (4, .critical), (0, .unknown), (3, .unknown), (-1, .unknown)])
    func memoryPressureMapping(level: Int, expected: MemoryPressure) {
        #expect(MemoryPressure(sysctlLevel: level) == expected)
    }

    @Test func memoryIsCountedLikeActivityMonitor() {
        var p = VMPages()
        p.internal = 1000
        p.purgeable = 100
        p.wired = 200
        p.compressed = 300
        p.external = 400
        p.free = 5000
        let m = MemoryStats(pages: p, pageSize: 16384, total: 16 << 30, swapUsed: 1 << 30, swapTotal: 2 << 30, pressure: .warning)
        #expect(m.app == 900 * 16384)
        #expect(m.wired == 200 * 16384)
        #expect(m.compressed == 300 * 16384)
        #expect(m.cached == 500 * 16384)
        #expect(m.used == (900 + 200 + 300) * 16384)
        // Free pages are not "used": macOS keeps them for caching.
        #expect(m.used < m.total)
    }

    @Test func batteryFromRegistry() {
        #expect(BatteryHealth.from(properties: ["CycleCount": 0, "MaxCapacity": 0, "DesignCapacity": 0]) == nil)
        #expect(BatteryHealth.from(properties: ["BatteryInstalled": false, "DesignCapacity": 5000, "AppleRawMaxCapacity": 4000]) == nil)
        let b = BatteryHealth.from(properties: ["BatteryInstalled": true, "CycleCount": 312, "DesignCapacity": 5000,
                                                "AppleRawMaxCapacity": 4500, "MaxCapacity": 100])
        #expect(b?.cycleCount == 312)
        #expect(abs((b?.health ?? 0) - 0.9) < 1e-9)
    }

    @Test func liveReadingsWork() {
        #expect(SystemSampler.cpuTicks() != nil)
        let m = SystemSampler.memory()
        #expect((m?.total ?? 0) > 0)
        #expect((m?.used ?? 0) > 0)
        #expect(SystemSampler.bootTime().map { $0 < Date() } == true)
        let snap = ProcessSampler.snapshot()
        #expect(snap.samples[getpid()] != nil)
    }
}

@Suite("Processes")
struct ProcessTests {
    func snap(_ t: UInt64, _ s: [ProcessSample]) -> ProcessSnapshot {
        ProcessSnapshot(time: t, samples: Dictionary(uniqueKeysWithValues: s.map { ($0.pid, $0) }), unreadable: 0)
    }

    @Test func usageBetweenSnapshots() {
        let a = snap(0, [ProcessSample(pid: 1, name: "a", path: "/bin/a", cpuNanos: 0, footprint: 10, energyNJ: 0, wakeups: 0)])
        let b = snap(2_000_000_000, [ProcessSample(pid: 1, name: "a", path: "/bin/a", cpuNanos: 1_000_000_000, footprint: 20,
                                                   energyNJ: 4_000_000_000, wakeups: 100)])
        let u = ProcessUsage.between(a, b).first
        #expect(u?.cpu == 50)
        #expect(u?.memory == 20)
        #expect(u?.power == 2)
        #expect(u?.wakeupsPerSecond == 50)
    }

    @Test func reusedPidIsNotCountedAsTheOldProcess() {
        let a = snap(0, [ProcessSample(pid: 7, name: "old", path: "/bin/old", cpuNanos: 0, footprint: 1)])
        let b = snap(1_000_000_000, [ProcessSample(pid: 7, name: "new", path: "/bin/new", cpuNanos: 5_000_000_000, footprint: 1)])
        #expect(ProcessUsage.between(a, b).first?.cpu == 0)
    }

    @Test func helpersGroupUnderTheirApp() {
        let usages = [
            ProcessUsage(pid: 1, name: "Browser", path: "/Applications/Browser.app/Contents/MacOS/Browser", cpu: 10, memory: 100),
            ProcessUsage(pid: 2, name: "Browser Helper (Renderer)",
                         path: "/Applications/Browser.app/Contents/Frameworks/B.framework/Helpers/Browser Helper (Renderer).app/Contents/MacOS/Browser Helper (Renderer)",
                         cpu: 30, memory: 300),
            ProcessUsage(pid: 3, name: "node", path: "/opt/homebrew/bin/node", cpu: 5, memory: 50),
        ]
        let groups = ProcessGroup.group(usages)
        let browser = groups.first { $0.key == "/Applications/Browser.app" }
        #expect(browser?.processes.count == 2)
        #expect(browser?.cpu == 40)
        #expect(browser?.memory == 400)
        #expect(browser?.isApp == true)
        #expect(groups.first { $0.name == "node" }?.isApp == false)
        #expect(groups.first { $0.name == "node" }?.note != nil)
        #expect(browser?.note != nil) // its renderer helper is explained
    }

    @Test func notesForKnownHelpers() {
        #expect(HeavyHelpers.note(for: "mds_stores") != nil)
        #expect(HeavyHelpers.note(for: "mdworker_shared") != nil)
        #expect(HeavyHelpers.note(for: "SomeRandomApp") == nil)
    }
}

@Suite("Background items")
struct BackgroundItemTests {
    func plist(_ dict: [String: Any], format: PropertyListSerialization.PropertyListFormat = .xml) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: dict, format: format, options: 0)
    }

    @Test func parsesProgramArgumentsAndKeepAlive() throws {
        let job = try LaunchdPlist.parse(plist(["Label": "com.acme.agent", "ProgramArguments": ["/opt/acme/agent", "--quiet"],
                                                "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false]]))
        #expect(job.label == "com.acme.agent")
        #expect(job.program == "/opt/acme/agent")
        #expect(job.runAtLoad)
        #expect(job.keepAlive)
        let binary = try LaunchdPlist.parse(plist(["Label": "x.y", "Program": "/bin/true"], format: .binary))
        #expect(binary.program == "/bin/true")
        #expect(!binary.runAtLoad)
    }

    @Test func refusesMalformedPlists() {
        #expect(throws: LaunchdPlistError.unreadable) { try LaunchdPlist.parse(Data("<plist><dict><key>Label".utf8)) }
        #expect(throws: LaunchdPlistError.unreadable) { try LaunchdPlist.parse(Data([0xFF, 0x00, 0x13])) }
        #expect(throws: LaunchdPlistError.notADictionary) { try LaunchdPlist.parse(try! PropertyListSerialization.data(fromPropertyList: ["a", "b"], format: .xml, options: 0)) }
        #expect(throws: LaunchdPlistError.noLabel) { try LaunchdPlist.parse(plist(["Program": "/bin/true"])) }
        #expect(throws: LaunchdPlistError.noLabel) { try LaunchdPlist.parse(plist(["Label": 42])) }
        #expect(throws: LaunchdPlistError.tooLarge) { try LaunchdPlist.parse(Data(count: LaunchdPlist.maxSize + 1)) }
        // Wrong types inside are ignored, not trusted.
        let odd = try? LaunchdPlist.parse(plist(["Label": "a.b", "ProgramArguments": [1, 2], "RunAtLoad": "yes"]))
        #expect(odd?.program == nil)
        #expect(odd?.runAtLoad == false)
    }

    @Test func findsOwnersAndOrphans() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let places = BackgroundItems.Places(home: root.appendingPathComponent("home"), root: root)
        let fm = FileManager.default
        for d in [places.userAgents, places.allUsersAgents, places.daemons] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let app = root.appendingPathComponent("Applications/Notes Plus.app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents/Library/LaunchAgents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: app.appendingPathComponent("Contents/MacOS/helper"))

        func write(_ dir: URL, _ name: String, _ dict: [String: Any]) throws { try plist(dict).write(to: dir.appendingPathComponent(name)) }
        // Program inside the app: owned.
        try write(places.userAgents, "com.acme.notes.helper.plist",
                  ["Label": "com.acme.notes.helper", "Program": app.path + "/Contents/MacOS/helper"])
        // Program gone, label names the app: still owned (by label), not an orphan.
        try write(places.allUsersAgents, "com.acme.notes.updater.plist",
                  ["Label": "com.acme.notes.updater", "Program": "/nonexistent/updater"])
        // Look-alike label of another vendor, program gone: an orphan, not the app's.
        try write(places.userAgents, "com.acme.notesplus.sync.plist",
                  ["Label": "com.acme.notesplus.sync", "Program": "/nonexistent/sync"])
        // Program gone and nobody claims it: orphan.
        try write(places.daemons, "org.gone.daemon.plist", ["Label": "org.gone.daemon", "Program": "/nonexistent/daemon"])
        // Malformed: skipped.
        try Data("not a plist".utf8).write(to: places.daemons.appendingPathComponent("broken.plist"))
        // Bundled agent (SMAppService) with a BundleProgram relative to the app.
        try write(app.appendingPathComponent("Contents/Library/LaunchAgents"), "com.acme.notes.agent.plist",
                  ["Label": "com.acme.notes.agent", "BundleProgram": "Contents/MacOS/helper"])

        let installed = [InstalledApp(path: app.path, name: "Notes Plus", bundleID: "com.acme.notes", teamID: "TEAM123")]
        let items = BackgroundItems.scan(places: places, apps: installed,
                                         loaded: ["com.acme.notes.helper": 4242, "com.acme.notes.agent": nil], teamOf: { _ in nil })
        func item(_ label: String) -> BackgroundItem? { items.first { $0.label == label } }
        #expect(items.count == 5)
        #expect(item("com.acme.notes.helper")?.ownerName == "Notes Plus")
        #expect(item("com.acme.notes.helper")?.pid == 4242)
        #expect(item("com.acme.notes.helper")?.loaded == true)
        #expect(item("com.acme.notes.updater")?.ownerName == "Notes Plus")
        #expect(item("com.acme.notes.updater")?.isOrphan == false)
        #expect(item("com.acme.notes.updater")?.loaded == false)
        #expect(item("com.acme.notesplus.sync")?.ownerName == nil)
        #expect(item("com.acme.notesplus.sync")?.isOrphan == true)
        #expect(item("org.gone.daemon")?.isOrphan == true)
        #expect(item("org.gone.daemon")?.kind == .daemon)
        #expect(item("org.gone.daemon")?.sameDeveloperApp == nil)
        let bundled = item("com.acme.notes.agent")
        #expect(bundled?.kind == .appAgent)
        #expect(bundled?.programExists == true)
        #expect(bundled?.loaded == true)
        #expect(bundled?.teamID == "TEAM123")
    }

    @Test func sameDeveloperHintForUnclaimedItems() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let places = BackgroundItems.Places(home: root, root: root)
        try FileManager.default.createDirectory(at: places.daemons, withIntermediateDirectories: true)
        try plist(["Label": "com.vendor.devicemanager", "Program": "/usr/bin/true"]).write(to: places.daemons.appendingPathComponent("d.plist"))
        let apps = [InstalledApp(path: "/Applications/Vendor Options.app", name: "Vendor Options", bundleID: "com.vendor.options", teamID: "VENDOR1")]
        let item = BackgroundItems.scan(places: places, apps: apps, loaded: [:], teamOf: { _ in "VENDOR1" }).first
        #expect(item?.ownerName == nil)
        #expect(item?.isOrphan == false)
        #expect(item?.sameDeveloperApp == "Vendor Options")
        let other = BackgroundItems.scan(places: places, apps: apps, loaded: [:], teamOf: { _ in "SOMEONE" }).first
        #expect(other?.sameDeveloperApp == nil)
    }

    @Test func unknownLoadStateStaysUnknown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let places = BackgroundItems.Places(home: root, root: root)
        try FileManager.default.createDirectory(at: places.userAgents, withIntermediateDirectories: true)
        try plist(["Label": "a.b", "Program": "/usr/bin/true"]).write(to: places.userAgents.appendingPathComponent("a.b.plist"))
        let items = BackgroundItems.scan(places: places, apps: [], loaded: nil, teamOf: { _ in nil })
        #expect(items.first?.loaded == nil)
        #expect(items.first?.isOrphan == false)
    }

    @Test func parsesLaunchctlList() {
        let text = "PID\tStatus\tLabel\n-\t0\tcom.apple.one\n123\t-9\tcom.acme.two\n\n456\t0\tweird label\twith tab\n"
        let m = BackgroundItems.parseLaunchctlList(text)
        #expect(m.count == 3)
        #expect(m["com.apple.one"] == .some(nil))
        #expect(m["com.acme.two"] == .some(123))
        #expect(m["weird label\twith tab"] == .some(456))
    }

    @Test func parsesLaunchctlPrintSystem() {
        let text = """
        system = {
        \ttype = system
        \tservices = {
        \t\t       0      - \tcom.apple.rpmuxd
        \t\t    1762      - \torg.chromium.chromoting.broker
        \t\t   31091   (pe) \tcom.apple.lskdd
        \t}
        \tendpoints = {
        \t\t0x14db33    M   A   com.macpaw.CleanMyMac-setapp.Agent
        \t}
        }
        """
        let m = BackgroundItems.parseLaunchctlPrint(text)
        #expect(m.count == 3)
        #expect(m["org.chromium.chromoting.broker"] == .some(1762))
        #expect(m["com.apple.rpmuxd"] == .some(nil))
        #expect(m["com.macpaw.CleanMyMac-setapp.Agent"] == nil)
    }

    @Test func launchctlIsReadOnly() {
        #expect(CommandRunner.isAllowed(executable: "/bin/launchctl", arguments: ["list"]))
        #expect(CommandRunner.isAllowed(executable: "/bin/launchctl", arguments: ["print", "system"]))
        for bad in [["load", "x.plist"], ["unload", "x.plist"], ["bootout", "gui/501/x"], ["disable", "gui/501/x"],
                    ["kickstart", "-k", "system/x"], ["remove", "x"], ["print", "system/x"], ["list", "x"]] {
            #expect(!CommandRunner.isAllowed(executable: "/bin/launchctl", arguments: bad))
        }
    }
}

@Suite("Low disk alert")
struct LowDiskAlertTests {
    let alert = LowDiskAlert(threshold: 0.10)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func warnsUnderThreshold() {
        #expect(alert.shouldNotify(free: 9, total: 100, lastSent: nil, now: now, enabled: true))
        #expect(!alert.shouldNotify(free: 10, total: 100, lastSent: nil, now: now, enabled: true))
        #expect(!alert.shouldNotify(free: 50, total: 100, lastSent: nil, now: now, enabled: true))
    }

    @Test func bigDisksWarnOnlyWhenReallyLow() {
        let tb2: Int64 = 2_000_000_000_000
        #expect(!alert.shouldNotify(free: 150_000_000_000, total: tb2, lastSent: nil, now: now, enabled: true))
        #expect(alert.shouldNotify(free: 15_000_000_000, total: tb2, lastSent: nil, now: now, enabled: true))
    }

    @Test func atMostOncePerDay() {
        #expect(!alert.shouldNotify(free: 5, total: 100, lastSent: now.addingTimeInterval(-3600), now: now, enabled: true))
        #expect(alert.shouldNotify(free: 5, total: 100, lastSent: now.addingTimeInterval(-25 * 3600), now: now, enabled: true))
        // A clock that went backwards does not silence alerts forever.
        #expect(alert.shouldNotify(free: 5, total: 100, lastSent: now.addingTimeInterval(3600), now: now, enabled: true))
    }

    @Test func offOrNonsenseNeverWarns() {
        #expect(!alert.shouldNotify(free: 1, total: 100, lastSent: nil, now: now, enabled: false))
        #expect(!alert.shouldNotify(free: 1, total: 0, lastSent: nil, now: now, enabled: true))
        #expect(!alert.shouldNotify(free: -1, total: 100, lastSent: nil, now: now, enabled: true))
    }

    @Test func maintenanceTasksAreExplained() {
        #expect(MaintenanceTask.all.count == 4)
        for t in MaintenanceTask.all { #expect(!t.what.isEmpty && !t.helps.isEmpty && !t.cost.isEmpty) }
    }
}

/// Prints what this Mac looks like. Run with LIVE_PERF_REPORT=1; skipped otherwise.
@Suite("Live performance report")
struct LivePerformanceReport {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_PERF_REPORT"] != nil))
    func report() async throws {
        let clock = ContinuousClock()
        var t = clock.now
        let a = ProcessSampler.snapshot()
        let snapTime = clock.now - t
        try await Task.sleep(for: .seconds(3))
        let b = ProcessSampler.snapshot()
        let groups = ProcessGroup.group(ProcessUsage.between(a, b))
        print("PERF snapshot \(snapTime), readable \(b.samples.count), unreadable \(b.unreadable)")
        for g in groups.sorted(by: { $0.cpu > $1.cpu }).prefix(8) {
            print("PERF cpu \(String(format: "%.1f", g.cpu))% \(g.name) x\(g.processes.count) mem \(g.memory >> 20) MB power \(String(format: "%.2f", g.power)) W")
        }
        for g in groups.sorted(by: { $0.memory > $1.memory }).prefix(8) {
            print("PERF mem \(g.memory >> 20) MB \(g.name) x\(g.processes.count)")
        }
        if let m = SystemSampler.memory() {
            print("PERF memory pressure \(m.pressure) used \(m.used >> 20) MB of \(m.total >> 20) MB, compressed \(m.compressed >> 20) MB, swap \(m.swapUsed >> 20)/\(m.swapTotal >> 20) MB")
        }
        print("PERF thermal \(SystemSampler.thermal()) battery \(String(describing: SystemSampler.battery()))")
        t = clock.now
        let loaded = await BackgroundItems.loadedJobs()
        let apps = AppInventory.scan()
        let items = BackgroundItems.scan(places: .init(home: URL(fileURLWithPath: NSHomeDirectory())), apps: apps, loaded: loaded)
        print("PERF background \(items.count) items in \(clock.now - t), loaded labels \(loaded?.count ?? -1)")
        var byKind: [String: Int] = [:]
        for i in items { byKind[i.kind.title, default: 0] += 1 }
        print("PERF kinds \(byKind)")
        print("PERF running \(items.filter { $0.pid != nil }.count), loaded \(items.filter { $0.loaded == true }.count)")
        for i in items where i.isOrphan { print("PERF orphan \(i.label) program=\(i.program ?? "-") kind=\(i.kind)") }
        for i in items where !i.isOrphan && i.ownerPath == nil { print("PERF unowned \(i.label) team=\(i.teamID ?? "-")") }
        let snaps = await VolumeInfo.localSnapshots()
        print("PERF snapshots \(snaps.count): \(snaps.map(\.name).prefix(5))")
    }
}
