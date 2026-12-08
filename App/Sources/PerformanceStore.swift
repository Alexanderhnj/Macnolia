import AppKit
import CleanerCore
import Foundation
import Observation
import ScanEngine

/// Performance: live figures about this Mac, the busiest apps, what runs in the background.
/// Observe and explain only: nothing is quit, unloaded or changed from here.
@MainActor @Observable
final class PerformanceStore {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", processes = "Processes", background = "Background", storage = "Storage", maintenance = "Maintenance"
        var id: String { rawValue }
    }

    struct Point: Identifiable, Equatable {
        var id: Int
        var value: Double
    }

    enum ProcessSort: String, CaseIterable, Identifiable {
        case cpu = "CPU", memory = "Memory", energy = "Energy"
        var id: String { rawValue }
    }

    var tab: Tab = .overview
    /// The short check ran this session: the result shows straight away after that.
    var checked = false

    var health: PerformanceHealth {
        var i = PerformanceHealth.Input()
        i.cpuBusy = cpu?.total
        i.pressure = memory?.pressure
        i.swapUsed = memory?.swapUsed ?? 0
        i.diskFree = volume.map { $0.free }
        i.diskTotal = volume?.total
        i.thermal = thermal
        i.uptime = bootTime.map { Date.now.timeIntervalSince($0) }
        i.backgroundCount = backgroundLoaded ? startupCount : nil
        i.orphanCount = orphanCount
        i.batteryHealth = battery?.health
        i.checkFinished = checked
        return PerformanceHealth.assess(i)
    }

    /// The short check: two samples, the background list, then the result.
    func runCheck() async {
        guard !checked else { return }
        let started = ContinuousClock.now
        volume = VolumeInfo.read(for: URL(fileURLWithPath: NSHomeDirectory()))
        loadBackground()
        while ContinuousClock.now - started < .seconds(8) {
            if cpu != nil, memory != nil, backgroundLoaded, ContinuousClock.now - started > .milliseconds(2600) { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        checked = true
    }
    var processSort: ProcessSort = .cpu

    // Overview
    private(set) var cpu: CPULoad?
    private(set) var memory: MemoryStats?
    private(set) var volume: VolumeInfo?
    private(set) var thermal: ThermalLevel = .nominal
    private(set) var bootTime: Date?
    private(set) var battery: BatteryHealth?
    private(set) var cpuHistory: [Point] = []
    private(set) var memoryHistory: [Point] = []
    private var tick = 0
    private var lastTicks: CPUTicks?

    // Processes
    private(set) var groups: [ProcessGroup] = []
    private(set) var unreadableProcesses = 0
    private var lastSnapshot: ProcessSnapshot?
    private(set) var processesSampled = false

    // Background
    private(set) var backgroundItems: [BackgroundItem] = []
    private(set) var backgroundLoaded = false
    private(set) var loadingBackground = false
    private(set) var launchdAnswered = true
    private(set) var backgroundDuration: Duration?

    // Storage
    private(set) var snapshots: [LocalSnapshot] = []
    private(set) var snapshotsLoaded = false

    static let historyLength = 60
    static let interval: Duration = .seconds(2)

    private var loop: Task<Void, Never>?
    private var visibleScreens = 0

    // MARK: Sampling (only while the screen is on show)

    func screenAppeared() {
        visibleScreens += 1
        guard loop == nil else { return }
        battery = SystemSampler.battery()
        bootTime = SystemSampler.bootTime()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if Self.windowIsVisible { self.sample() }
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    /// Screens that need the per-app list whatever tab Performance shows (Memory).
    private var processWatchers = 0
    func watchProcesses(_ on: Bool) { processWatchers = max(0, processWatchers + (on ? 1 : -1)) }

    func screenDisappeared() {
        visibleScreens = max(0, visibleScreens - 1)
        guard visibleScreens == 0 else { return }
        loop?.cancel()
        loop = nil
        lastSnapshot = nil
        lastTicks = nil
    }

    static var windowIsVisible: Bool { WindowPresence.mainWindowVisible }

    private func sample() {
        if let t = SystemSampler.cpuTicks() {
            if let last = lastTicks { cpu = CPULoad.between(last, t) }
            lastTicks = t
        }
        memory = SystemSampler.memory()
        thermal = SystemSampler.thermal()
        if tick % 5 == 0 { volume = VolumeInfo.read(for: URL(fileURLWithPath: NSHomeDirectory())) }
        tick += 1
        if let cpu { push(&cpuHistory, cpu.total * 100) }
        if let m = memory, m.total > 0 { push(&memoryHistory, Double(m.used) / Double(m.total) * 100) }
        if tab == .processes || tab == .overview || processWatchers > 0 { sampleProcesses() }
    }

    private func push(_ history: inout [Point], _ value: Double) {
        history.append(Point(id: tick, value: value))
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    private func sampleProcesses() {
        let previous = lastSnapshot
        Task.detached(priority: .utility) { [weak self] in
            let snap = ProcessSampler.snapshot()
            let groups = previous.map { ProcessGroup.group(ProcessUsage.between($0, snap)) }
            await MainActor.run {
                guard let self else { return }
                self.lastSnapshot = snap
                self.unreadableProcesses = snap.unreadable
                if let groups {
                    animate(.smooth) {
                        self.groups = groups
                        self.processesSampled = true
                    }
                }
            }
        }
    }

    func sortedGroups(limit: Int = 40) -> [ProcessGroup] {
        let sorted: [ProcessGroup] = switch processSort {
        case .cpu: groups.sorted { $0.cpu > $1.cpu }
        case .memory: groups.sorted { $0.memory > $1.memory }
        case .energy: groups.sorted { ($0.power, $0.cpu) > ($1.power, $1.cpu) }
        }
        return Array(sorted.prefix(limit))
    }

    var reportsEnergy: Bool { groups.contains { $0.power > 0 } }

    // MARK: Background items

    func loadBackground(force: Bool = false) {
        guard force || !backgroundLoaded, !loadingBackground else { return }
        loadingBackground = true
        Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let loaded = await BackgroundItems.loadedJobs()
            let items = await Task.detached(priority: .userInitiated) { () -> [BackgroundItem] in
                let apps = AppInventory.scan()
                let home = URL(fileURLWithPath: NSHomeDirectory())
                return BackgroundItems.scan(places: .init(home: home), apps: apps, loaded: loaded)
                    .sorted { ($0.isOrphan ? 0 : 1, $0.ownerName ?? $0.label) < ($1.isOrphan ? 0 : 1, $1.ownerName ?? $1.label) }
            }.value
            guard let self else { return }
            self.backgroundDuration = clock.now - start
            animate(.smooth) {
                self.backgroundItems = items
                self.launchdAnswered = loaded != nil
                self.backgroundLoaded = true
                self.loadingBackground = false
            }
        }
    }

    var orphanCount: Int { backgroundItems.filter(\.isOrphan).count }
    /// Only what starts on its own (loaded, RunAtLoad or KeepAlive), not every plist found.
    var startupCount: Int { BackgroundItems.startupCount(backgroundItems) }

    func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Storage

    func loadSnapshots() {
        guard !snapshotsLoaded else { return }
        volume = VolumeInfo.read(for: URL(fileURLWithPath: NSHomeDirectory()))
        Task { [weak self] in
            let s = await VolumeInfo.localSnapshots()
            self?.snapshots = s.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            self?.snapshotsLoaded = true
        }
    }

    // MARK: Looking (read-only)

    func showInActivityMonitor() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                                           configuration: .init())
    }

    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
}
