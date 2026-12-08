import AppKit
import Foundation
import Observation
import ScanEngine
import UserNotifications

/// The menu bar companion's figures, and the app's one source of free space (`FreeSpaceMonitor`).
/// Free space is read fresh right after anything is removed, when the app becomes active, every
/// few seconds while a window is visible, and every five minutes otherwise (for the low-disk
/// alert). CPU and memory are read every three seconds only while the panel is open.
@MainActor @Observable
final class MenuBarModel {
    private(set) var volume: VolumeInfo?
    private(set) var cpu: CPULoad?
    private(set) var pressure: MemoryPressure = .unknown
    private(set) var memoryUsed: Int64 = 0
    private(set) var memoryTotal: Int64 = 0
    private(set) var swapUsed: Int64 = 0
    private(set) var thermal: ThermalLevel = .nominal
    private(set) var battery: BatteryHealth?
    private let bootTime = SystemSampler.bootTime()

    private var diskLoop: Task<Void, Never>?
    let freeSpace = FreeSpaceMonitor()
    private var observers: [NSObjectProtocol] = []
    private var panelLoop: Task<Void, Never>?
    private var lastTicks: CPUTicks?

    static let diskInterval: Duration = .seconds(300)
    static let panelInterval: Duration = .seconds(3)

    /// Free space as Finder counts it: what macOS would free for an important write counts as
    /// free. The one figure every screen shows, and the one the low-disk notification uses.
    var freeBytes: Int64 { volume?.free ?? 0 }

    var freeFraction: Double {
        guard let v = volume, v.total > 0 else { return 0 }
        return Double(freeBytes) / Double(v.total)
    }

    /// Low on space by the notification's own rule (`LowDiskAlert`): under the threshold share
    /// of the disk and under its cap, so 10% of a 2 TB disk is not "low". The icon, the panel
    /// and the notification all use this.
    var isLow: Bool {
        guard let v = volume, v.total > 0 else { return false }
        let alert = LowDiskAlert(threshold: Self.threshold)
        return Double(freeBytes) < min(Double(v.total) * alert.threshold, Double(alert.cap))
    }

    private static var threshold: Double {
        let t = UserDefaults.standard.double(forKey: Prefs.lowDiskThreshold)
        return t > 0 ? t : 0.10
    }

    func start() {
        guard diskLoop == nil else { return }
        freeSpace.onChange = { [weak self] v in
            #if DEBUG
            if AppSettings.args.contains("--log-free") { NSLog("free-space: \(v.free) at \(Date.now)") }
            #endif
            self?.volume = v
            self?.checkAlert()
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .macnoliaDiskChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.freeSpace.changed() }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowsChanged() }
            },
            center.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowsChanged() }
            },
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowsChanged() }
            },
        ]
        windowsChanged()
        // The first window may not be on screen yet when this runs.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.windowsChanged()
        }
        diskLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.freeSpace.refresh()
                try? await Task.sleep(for: Self.diskInterval)
            }
        }
    }

    /// The light timer runs only while one of the app's windows can be seen.
    private func windowsChanged() {
        var visible = NSApp.occlusionState.contains(.visible)
            || NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
        #if DEBUG
        // Screenshot and test runs off screen behave as if seen.
        if AppSettings.args.contains("--effects-ignore-visibility") { visible = true }
        #endif
        if visible { freeSpace.windowVisible() } else { freeSpace.windowHidden() }
        #if DEBUG
        if AppSettings.args.contains("--log-free") { NSLog("free-space: window visible \(visible)") }
        #endif
    }

    func panelOpened() {
        checkDisk()
        freeSpace.windowVisible()
        panelLoop?.cancel()
        lastTicks = SystemSampler.cpuTicks()
        readMemory()
        battery = SystemSampler.battery()
        panelLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.panelInterval)
                guard let self, !Task.isCancelled else { return }
                if let t = SystemSampler.cpuTicks() {
                    if let last = self.lastTicks { self.cpu = CPULoad.between(last, t) }
                    self.lastTicks = t
                }
                self.readMemory()
            }
        }
    }

    func panelClosed() {
        windowsChanged()
        panelLoop?.cancel()
        panelLoop = nil
    }

    private func readMemory() {
        guard let m = SystemSampler.memory() else { return }
        pressure = m.pressure
        memoryUsed = m.used
        memoryTotal = m.total
        swapUsed = m.swapUsed
        thermal = SystemSampler.thermal()
    }

    /// The same verdict as Performance, from what the panel reads while it is open. What starts
    /// at login is left to the Performance screen, which lists it.
    var health: PerformanceHealth {
        var i = PerformanceHealth.Input()
        i.cpuBusy = cpu?.total
        i.pressure = pressure
        i.swapUsed = swapUsed
        i.diskFree = volume.map { $0.free }
        i.diskTotal = volume?.total
        i.thermal = thermal
        i.uptime = bootTime.map { Date.now.timeIntervalSince($0) }
        i.batteryHealth = battery?.health
        i.checkFinished = cpu != nil
        var health = PerformanceHealth.assess(i)
        health.findings.removeAll { $0.area == .startup }
        return health
    }

    /// Reads free space now.
    func checkDisk() {
        Task { await freeSpace.refresh() }
    }

    private func checkAlert() {
        guard let v = volume, !Prefs.alertsSuppressed else { return }
        let defaults = UserDefaults.standard
        let alert = LowDiskAlert(threshold: Self.threshold)
        let last = defaults.object(forKey: Prefs.lowDiskLastSent) as? Date
        // What macOS would free for an important write counts as free, as in Finder.
        let free = freeBytes
        guard alert.shouldNotify(free: free, total: v.total, lastSent: last, now: .now,
                                 enabled: defaults.bool(forKey: Prefs.notifications)) else { return }
        defaults.set(Date.now, forKey: Prefs.lowDiskLastSent)
        Self.post(free: free, total: v.total)
    }

    private static func post(free: Int64, total: Int64) {
        let percent = Int((Double(free) / Double(max(1, total)) * 100).rounded())
        Notifier.post(id: "low-disk", title: "Your disk is nearly full",
                      body: "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free (\(percent)%). Open \(AppBrand.displayName) to see what is using space.")
    }
}
