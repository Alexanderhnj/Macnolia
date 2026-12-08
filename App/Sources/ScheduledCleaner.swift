import AppKit
import CleanerCore
import DesignSystem
import Observation
import RemovalService
import RuleCatalog
import ScanEngine
import UserNotifications

/// The automatic clean, off unless switched on in Settings. When it is due and the app (or its
/// menu bar item) is running, it scans with its own scan, takes only the Safe items Smart Scan
/// would tick by itself, and removes them through the same checks as a clean by hand: each path
/// is read again right before it goes, and a receipt is written. Your call items, own files,
/// simulators, tool commands and the Trash are never part of it.
@MainActor @Observable
final class ScheduledCleaner {
    private(set) var running = false
    private var timer: Timer?
    private var scan: ScanStore?

    static var schedule: CleanSchedule {
        CleanSchedule(rawValue: UserDefaults.standard.string(forKey: Prefs.autoClean) ?? "") ?? .off
    }

    static var lastRun: Date? { UserDefaults.standard.object(forKey: Prefs.autoCleanLast) as? Date }

    /// Checks now and then every 15 minutes. Cheap: a date comparison unless a clean is due.
    func start(main: ScanStore, clean: CleanStore) {
        guard timer == nil else { return }
        let check: @MainActor @Sendable () -> Void = { [weak self, weak main, weak clean] in
            guard let self, let main, let clean else { return }
            self.checkNow(main: main, clean: clean)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { _ in Task { @MainActor in check() } }
        Task {
            try? await Task.sleep(for: .seconds(45))  // never in the first moments after launch
            check()
        }
    }

    func checkNow(main: ScanStore, clean: CleanStore, force: Bool = false) {
        guard !running else { return }
        guard force || Self.schedule.isDue(last: Self.lastRun, now: .now) else { return }
        // Never while the person is scanning or cleaning themselves: try again at the next check.
        guard main.phase != .scanning, !clean.isPresented, clean.phase != .running else { return }
        running = true
        Task {
            let note = await run(main: main)
            UserDefaults.standard.set(Date.now, forKey: Prefs.autoCleanLast)
            UserDefaults.standard.set(note, forKey: Prefs.autoCleanNote)
            running = false
            scan = nil
        }
    }

    private func run(main: ScanStore) async -> String {
        let scan = ScanStore()
        self.scan = scan
        scan.start()
        guard scan.loadError == nil else { return "The scan could not start" }
        let deadline = ContinuousClock.now + .seconds(1800)
        while scan.phase != .done {
            if ContinuousClock.now > deadline { return "The scan took too long and was left" }
            try? await Task.sleep(for: .milliseconds(500))
        }
        let ticked = scan.items.filter { !scan.ignored.contains($0.id) && scan.recommended($0) }
        guard !ticked.isEmpty else { return "Nothing safe to clean was found" }

        if CleanStore.demoRun {
            return "Demo run: \(ticked.count) safe items (\(Formats.size(ticked.map(\.size).sum().bytes))) would go. Nothing was removed"
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let result: RemovalService.RunResult
        do {
            let catalog = try RuleCatalog.bundled()
            let plan = try RemovalPlan.build(from: ticked, catalog: catalog, policy: .stageA,
                                             deleteSafe: CleanStore.deleteSafeEnabled, deleteYourCall: false).plan
            guard !plan.items.isEmpty else { return "Nothing safe to clean was found" }
            let checker = Revalidator(home: home, catalog: catalog, policy: .stageA, runningBundleIDs: running)
            result = await Task.detached(priority: .utility) {
                RemovalService.run(plan, checker: checker, trasher: SystemTrash(), receipts: ReceiptStore.standard(home: home))
            }.value
        } catch {
            return "It did not run: \(error)"
        }

        let gone = result.results.filter {
            switch $0.outcome {
            case .trashed, .deleted, .alreadyGone: true
            default: false
            }
        }
        let moved = result.results.filter { $0.outcome.bytes > 0 }.count
        if moved > 0 { Stats.shared.record(.clean, bytes: result.bytesMoved, count: moved, module: "smartScan") }
        main.markCleaned(gone.map(\.item.id))
        DiskChange.post()
        let note = moved == 0 ? "Nothing needed cleaning"
            : "\(Formats.size(result.bytesMoved)) freed from \(moved) safe \(moved == 1 ? "item" : "items")"
        if moved > 0 { Self.notify(note) }
        return note
    }

    private static func notify(_ body: String) {
        guard UserDefaults.standard.bool(forKey: Prefs.notifications), !Prefs.alertsSuppressed else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = "\(AppBrand.displayName) cleaned up"
            content.body = body + ". The list is in Settings under Cleaning."
            try? await center.add(UNNotificationRequest(identifier: "auto-clean", content: content, trigger: nil))
        }
    }
}
