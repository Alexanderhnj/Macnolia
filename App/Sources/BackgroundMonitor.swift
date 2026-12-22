import AppKit
import DesignSystem
import Observation
import ScanEngine

/// Watches the Mac while Macnolia sits in the menu bar, and speaks up only when something is
/// worth the interruption (`AttentionRules`): memory under pressure for minutes, or a real
/// amount of safe junk built up. It reads one memory figure a minute and, at most once a week,
/// runs the quiet read-only scan Home does. It never removes anything; that is `ScheduledCleaner`,
/// and only when the person switched it on.
@MainActor @Observable
final class BackgroundMonitor {
    private(set) var quietScanning = false
    private var loop: Task<Void, Never>?
    private var criticalMinutes = 0
    private var scan: ScanStore?
    private let rules = AttentionRules()
    private let started = Date.now

    func start(menuBar: MenuBarModel, main: ScanStore, clean: CleanStore, scheduled: ScheduledCleaner) {
        guard loop == nil else { return }
        #if DEBUG
        // Test builds share the installed app's settings: they stay quiet unless asked.
        guard AppSettings.args.contains("--monitor") else { return }
        #endif
        loop = Task { [weak self, weak menuBar, weak main, weak clean, weak scheduled] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, let menuBar, let main, let clean, let scheduled else { return }
                self.tick(menuBar: menuBar, main: main, clean: clean, scheduled: scheduled)
            }
        }
    }

    private func tick(menuBar: MenuBarModel, main: ScanStore, clean: CleanStore, scheduled: ScheduledCleaner) {
        let defaults = UserDefaults.standard
        let now = Date.now

        // Memory: only when pressure stays critical.
        let pressure = SystemSampler.memory()?.pressure ?? .unknown
        criticalMinutes = pressure == .critical ? criticalMinutes + 1 : 0
        if rules.memory(criticalMinutes: criticalMinutes, lastSent: defaults.object(forKey: Prefs.memoryAlertLast) as? Date,
                        now: now, enabled: Notifier.enabled) {
            defaults.set(now, forKey: Prefs.memoryAlertLast)
            Notifier.post(id: "memory-pressure", title: "Memory is the bottleneck",
                          body: "Apps have been waiting for memory for a few minutes. Open \(AppBrand.displayName) to see what holds it.")
        }

        // Junk: a quiet scan when the last one is old. With automatic cleaning on, that does it.
        guard ScheduledCleaner.schedule == .off, !quietScanning, !scheduled.running,
              now.timeIntervalSince(started) > 600 else { return }
        let busy = main.phase == .scanning || clean.isPresented || clean.phase == .running
        guard rules.quietScanDue(lastScan: defaults.object(forKey: Prefs.lastScanDate) as? Date,
                                 lastAttempt: defaults.object(forKey: Prefs.quietScanLast) as? Date, now: now,
                                 lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, busy: busy) else { return }
        defaults.set(now, forKey: Prefs.quietScanLast)
        quietScanning = true
        Task {
            await quietScan()
            quietScanning = false
            scan = nil
            let safe = Int64(defaults.integer(forKey: Prefs.lastScanBytes))
            if rules.junk(safeBytes: safe, diskLow: menuBar.isLow, lastSent: defaults.object(forKey: Prefs.junkAlertLast) as? Date,
                          now: .now, enabled: Notifier.enabled) {
                defaults.set(Date.now, forKey: Prefs.junkAlertLast)
                Notifier.post(id: "junk-ready", title: "\(Formats.size(safe)) can be freed safely",
                              body: "Caches and leftovers that rebuild on their own. Open \(AppBrand.displayName) to review and clean them.")
            }
        }
    }

    /// Home's scan with its own store, so the window's results are left as they are. Reading
    /// only: the scan saves "safe to free" for the menu bar panel and removes nothing.
    private func quietScan() async {
        let scan = ScanStore()
        self.scan = scan
        scan.start()
        guard scan.loadError == nil else { return }
        let deadline = ContinuousClock.now + .seconds(1800)
        while scan.phase != .done, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
