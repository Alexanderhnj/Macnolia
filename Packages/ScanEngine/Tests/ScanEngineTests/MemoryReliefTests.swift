import Foundation
import Testing
@testable import ScanEngine

@Suite("Free Up Memory")
struct MemoryReliefTests {
    private func sim(_ udid: String, booted: Bool = true, memory: Int64 = 2_000_000_000) -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: "iPhone \(udid)", runtime: "iOS 27.0", deviceType: "iPhone", state: booted ? "Booted" : "Shutdown",
                        isAvailable: true, diskSize: 0, lastUsed: nil, memory: booted ? memory : 0)
    }

    private func proc(_ pid: Int32, _ kind: DevProcess.Kind, memory: Int64 = 400_000_000) -> DevProcess {
        DevProcess(row: ProcessRow(pid: pid, ppid: 1, name: "node", started: 1), kind: kind, tool: "node", command: "node",
                   ports: [], workingDirectory: nil, project: "web", app: nil, appIsOpen: false, memory: memory, evidence: [])
    }

    private func stats(used: Int64, cached: Int64 = 0, pressure: MemoryPressure = .warning) -> MemoryStats {
        var p = VMPages()
        p.internal = UInt64(used / 16384)
        p.external = UInt64(cached / 16384)
        return MemoryStats(pages: p, pageSize: 16384, total: 32 << 30, swapUsed: 0, swapTotal: 0, pressure: pressure)
    }

    private func inputs() -> MemoryReliefPlanner.Inputs {
        var i = MemoryReliefPlanner.Inputs()
        i.simulators = [sim("A"), sim("B"), sim("C", booted: false)]
        i.simulatorCPU = ["A": 0.01, "B": 0.40]
        i.devProcesses = [proc(10, .orphan), proc(11, .server), proc(12, .idle)]
        i.apps = [HeavyApp(pid: 20, name: "Browser", bundleID: "com.example.browser", memory: 3_000_000_000),
                  HeavyApp(pid: 21, name: "Small", bundleID: "com.example.small", memory: 50_000_000),
                  HeavyApp(pid: 22, name: "Finder", bundleID: "com.apple.finder", memory: 900_000_000),
                  HeavyApp(pid: 99, name: "Macnolia", bundleID: "app.macnolia", memory: 500_000_000)]
        i.fileCache = 4_000_000_000
        i.purgeAvailable = true
        i.ownPID = 99
        return i
    }

    @Test func onlyIdleSimulatorsStartTicked() {
        let items = MemoryReliefPlanner.plan(inputs())
        let ticked = Set(items.filter(\.preselected).map(\.id))
        #expect(ticked == ["sim:A"])
        // An orphaned dev process is offered but is the person's call: never ticked, and the
        // confirmation names what quitting it costs.
        let orphan = items.first { $0.id == "proc:10" }
        #expect(orphan?.preselected == false)
        #expect(orphan?.warning != nil)
        // Apps and the purge are never ticked for the user.
        #expect(items.filter { $0.section == .apps || $0.section == .system }.allSatisfy { !$0.preselected })
    }

    @Test func offersOnlyWhatIsSafeToStop() {
        let ids = MemoryReliefPlanner.plan(inputs()).map(\.id)
        #expect(!ids.contains("sim:C"))          // already shut down
        #expect(!ids.contains("proc:11"))        // a server the user may be using
        #expect(!ids.contains("proc:12"))
        #expect(!ids.contains("app:21"))         // too small to matter
        #expect(!ids.contains("app:22"))         // Finder
        #expect(!ids.contains("app:99"))         // Macnolia itself
        #expect(ids.contains("app:20"))
        #expect(ids.contains("purge"))
    }

    @Test func appsAndBusySimulatorsCarryAWarning() {
        let items = MemoryReliefPlanner.plan(inputs())
        #expect(items.first { $0.id == "app:20" }?.warning?.contains("unsaved") == true)
        #expect(items.first { $0.id == "sim:B" }?.warning != nil)
        #expect(items.first { $0.id == "sim:A" }?.warning == nil)
    }

    @Test func noPurgeWithoutTheTool() {
        var i = inputs()
        i.purgeAvailable = false
        #expect(!MemoryReliefPlanner.plan(i).contains { $0.id == "purge" })
    }

    @Test func selectionAddsUpTheTickedItems() {
        let items = MemoryReliefPlanner.plan(inputs())
        var s = MemoryReliefSelection(items)
        #expect(s.bytes(items) == 2_000_000_000)
        s.toggle("app:20")
        #expect(s.bytes(items) == 5_000_000_000)
        s.toggle("sim:A")
        #expect(s.bytes(items) == 3_000_000_000)
    }

    @Test func runsOnlyTheTickedItemsInOrderAndMeasures() async {
        let items = MemoryReliefPlanner.plan(inputs())
        var s = MemoryReliefSelection(items)
        s.toggle("purge")
        s.toggle("app:20")
        s.toggle("proc:10")
        let fake = FakeActions(samples: [stats(used: 20 << 30, cached: 4 << 30), stats(used: 16 << 30, cached: 1 << 30, pressure: .normal)],
                               appQuits: false)
        let outcome = await MemoryRelief.run(items, selection: s, actions: fake, settle: .zero)
        #expect(await fake.log == ["sim A", "proc 10", "app 20", "purge"])
        #expect(outcome.freed == 4 << 30)
        #expect(outcome.cacheReleased == 3 << 30)
        #expect(outcome.totalReleased == 7 << 30)
        #expect(outcome.before?.pressure == .warning)
        #expect(outcome.after?.pressure == .normal)
        // The app was asked and did not quit (a save dialog): reported, never forced.
        #expect(outcome.results.first { $0.item.id == "app:20" }?.result == .stillRunning)
        #expect(outcome.done == 3)
    }

    @Test func nothingTickedStopsNothing() async {
        let items = MemoryReliefPlanner.plan(inputs())
        var s = MemoryReliefSelection(items)
        s.toggle("sim:A")
        let fake = FakeActions(samples: [stats(used: 1 << 30)], appQuits: true)
        let outcome = await MemoryRelief.run(items, selection: s, actions: fake, settle: .zero)
        #expect(await fake.log.isEmpty)
        #expect(outcome.results.isEmpty)
    }

    @Test func aFailedShutdownIsReported() async {
        let items = MemoryReliefPlanner.plan(inputs())
        let fake = FakeActions(samples: [stats(used: 1 << 30)], appQuits: true, simulatorFails: true)
        let outcome = await MemoryRelief.run(items, selection: MemoryReliefSelection(items), actions: fake, settle: .zero)
        if case .failed = outcome.results.first?.result {} else { Issue.record("expected a failure") }
        #expect(outcome.results.count == 1)
    }

    @Test func aPurgeOnlyRunReportsTheReleasedCache() async {
        let items = MemoryReliefPlanner.plan(inputs())
        var s = MemoryReliefSelection(items)
        s.toggle("sim:A")
        s.toggle("purge")
        let fake = FakeActions(samples: [stats(used: 20 << 30, cached: 4 << 30), stats(used: 20 << 30, cached: 1 << 30)], appQuits: true)
        let outcome = await MemoryRelief.run(items, selection: s, actions: fake, settle: .zero)
        #expect(outcome.freed == 0)
        #expect(outcome.totalReleased == 3 << 30)
    }

    @Test func simulatorCPUComesFromItsOwnProcesses() {
        let first = ProcessTable(rows: [ProcessRow(pid: 100, ppid: 1, name: "launchd_sim", started: 0, cpuSeconds: 1),
                                        ProcessRow(pid: 101, ppid: 100, name: "SpringBoard", started: 0, cpuSeconds: 10),
                                        ProcessRow(pid: 300, ppid: 1, name: "Other", started: 0, cpuSeconds: 5)])
        let second = ProcessTable(rows: [ProcessRow(pid: 100, ppid: 1, name: "launchd_sim", started: 0, cpuSeconds: 1),
                                         ProcessRow(pid: 101, ppid: 100, name: "SpringBoard", started: 0, cpuSeconds: 11),
                                         ProcessRow(pid: 300, ppid: 1, name: "Other", started: 0, cpuSeconds: 50)])
        let udid = "11111111-2222-3333-4444-555555555555"
        let cpu = MemoryRelief.simulatorCPU(first: first, second: second, interval: 2,
                                            launchdSimArgs: [100: ["/Users/me/Library/Developer/CoreSimulator/Devices/\(udid)/data/var/run/launchd_bootstrap.plist"]])
        #expect(cpu[udid] == 0.5)
    }
}

private actor FakeActions: MemoryReliefActions {
    var log: [String] = []
    var samples: [MemoryStats]
    let appQuits: Bool
    let simulatorFails: Bool

    struct Failure: Error {}

    init(samples: [MemoryStats], appQuits: Bool, simulatorFails: Bool = false) {
        self.samples = samples
        self.appQuits = appQuits
        self.simulatorFails = simulatorFails
    }

    func shutDownSimulator(udid: String) async throws {
        if simulatorFails { throw Failure() }
        log.append("sim \(udid)")
    }

    func quitProcess(_ row: ProcessRow) async -> Bool { log.append("proc \(row.pid)"); return true }
    func quitApp(pid: Int32, bundleID: String?) async -> Bool { log.append("app \(pid)"); return appQuits }
    func purgeFileCache() async throws { log.append("purge") }

    func sampleMemory() async -> MemoryStats? {
        samples.count > 1 ? samples.removeFirst() : samples.first
    }
}
