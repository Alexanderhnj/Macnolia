import Foundation
import Testing
@testable import ScanEngine

@Suite("Home plan")
struct SmartCareTests {
    private func item(_ id: String, _ action: MemoryReliefItem.Action, preselected: Bool) -> MemoryReliefItem {
        MemoryReliefItem(id: id, section: .system, action: action, title: id, detail: "", bytes: 1, preselected: preselected, warning: nil)
    }

    @Test func memoryTicksIdleSimulatorsAndPurgeOnlyUnderPressure() {
        let items = [item("sim:A", .shutDownSimulator(udid: "A"), preselected: true),
                     item("app:1", .quitApp(pid: 1, bundleID: "x"), preselected: false),
                     item("purge", .purgeFileCache, preselected: false)]
        #expect(CareDefaults.memoryTicked(items, pressure: .normal) == ["sim:A"])
        #expect(CareDefaults.memoryTicked(items, pressure: .warning) == ["sim:A", "purge"])
        #expect(CareDefaults.memoryTicked(items, pressure: .critical) == ["sim:A", "purge"])
        #expect(!CareDefaults.memoryTicked(items, pressure: .critical).contains("app:1"))
    }

    @Test func updatesTickedOnlyWhenTheyInstallWithoutQuittingAnything() {
        #expect(CareDefaults.updateTicked(installsInPlace: true, isRunning: false))
        #expect(!CareDefaults.updateTicked(installsInPlace: true, isRunning: true))
        #expect(!CareDefaults.updateTicked(installsInPlace: false, isRunning: false))
    }

    @Test func onlyTheCleanupIsTickedForYou() {
        #expect(CareDefaults.partTicked(.cleanup, hasTickedInside: true))
        for part in CarePart.allCases {
            #expect(!CareDefaults.partTicked(part, hasTickedInside: false))
            if part != .cleanup { #expect(!CareDefaults.partTicked(part, hasTickedInside: true)) }
        }
    }

    @Test func maintenanceTickedByDefaultNeedsNoPassword() {
        for id in CareDefaults.maintenanceTicked {
            let task = MaintenanceTask.all.first { $0.id == id }
            #expect(task != nil)
            #expect(task?.adminScript == nil)
        }
    }

    @Test func oneAdminPromptHoldsOnlyFixedText() {
        let dns = MaintenanceTask.all.first { $0.id == "dns" }!
        let ql = MaintenanceTask.all.first { $0.id == "quicklook" }!
        #expect(MaintenanceTask.adminBatch([ql], purge: false) == nil)
        #expect(MaintenanceTask.adminBatch([], purge: true) == "/usr/sbin/purge")
        let both = MaintenanceTask.adminBatch([dns, ql], purge: true)
        #expect(both == dns.adminScript! + "; /usr/sbin/purge")
        // Nothing that could close AdminPrompt's quoted text.
        for c in ["\"", "\\", "$", "`"] { #expect(!(both ?? "").contains(c)) }
        #expect(MaintenanceTask.userTasks([dns, ql]).map(\.id) == ["quicklook"])
    }
}
