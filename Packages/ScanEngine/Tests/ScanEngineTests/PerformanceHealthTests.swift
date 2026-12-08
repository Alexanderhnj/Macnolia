import Testing
@testable import ScanEngine

@Suite("Performance health")
struct PerformanceHealthTests {
    func healthy() -> PerformanceHealth.Input {
        var i = PerformanceHealth.Input()
        i.cpuBusy = 0.12; i.pressure = .normal; i.diskFree = 200_000_000_000; i.diskTotal = 500_000_000_000
        i.uptime = 3 * 86_400; i.backgroundCount = 12; i.batteryHealth = 0.93
        return i
    }

    @Test func aHealthyMacSaysSo() {
        let h = PerformanceHealth.assess(healthy())
        #expect(h.level == .good)
        #expect(h.headline == "Running smoothly")
        #expect(h.findings.map(\.area) == PerformanceHealth.Area.allCases)
    }

    @Test func theWorstAreaLeadsTheHeadline() {
        var i = healthy()
        i.diskFree = 6_000_000_000
        i.uptime = 20 * 86_400
        let h = PerformanceHealth.assess(i)
        #expect(h.level == .act)
        #expect(h.headline == "Your disk is nearly full")
        #expect(h.findings.first { $0.area == .uptime }?.level == .watch)
    }

    @Test func fullLookingMemoryIsNotAProblem() {
        var i = healthy()
        i.pressure = .normal
        #expect(PerformanceHealth.assess(i).findings.first { $0.area == .memory }?.level == .good)
        i.pressure = .critical
        let h = PerformanceHealth.assess(i)
        #expect(h.headline == "Memory is the bottleneck")
        #expect(h.findings.first { $0.area == .memory }?.action == .freeMemory)
    }

    @Test func leftBehindLoginItemsAreFlagged() {
        var i = healthy()
        i.orphanCount = 2
        let f = PerformanceHealth.assess(i).findings.first { $0.area == .startup }
        #expect(f?.level == .watch)
        #expect(f?.value == "2 left behind")
    }

    @Test func withoutMemoryOrProcessorFiguresItNeverSaysSmooth() {
        var i = healthy()
        i.cpuBusy = nil
        var h = PerformanceHealth.assess(i)
        #expect(h.headline == "Measuring…")
        #expect(!h.measured)
        i.checkFinished = true
        h = PerformanceHealth.assess(i)
        #expect(h.headline == "Could not measure")
        #expect(h.findings.first { $0.area == .processor }?.value == "Not measured")
        i = healthy()
        i.pressure = nil
        i.checkFinished = true
        #expect(PerformanceHealth.assess(i).headline == "Could not measure")
        i.pressure = .unknown
        #expect(PerformanceHealth.assess(i).headline == "Could not measure")
        // A real problem still leads.
        i.diskFree = 6_000_000_000
        #expect(PerformanceHealth.assess(i).headline == "Your disk is nearly full")
        #expect(PerformanceHealth.assess(healthy()).measured)
    }

    @Test func startupCountsOnlyWhatStartsOnItsOwn() {
        func item(_ label: String, runAtLoad: Bool = false, keepAlive: Bool = false, loaded: Bool? = nil) -> BackgroundItem {
            BackgroundItem(kind: .appAgent, plistPath: "/Applications/A.app/Contents/Library/LaunchAgents/\(label).plist",
                           label: label, program: nil, runAtLoad: runAtLoad, keepAlive: keepAlive, associatedBundleIDs: [],
                           ownerName: "A", ownerPath: "/Applications/A.app", teamID: nil, programExists: true,
                           sameDeveloperApp: nil, loaded: loaded, pid: nil)
        }
        let items = [item("a.run", runAtLoad: true), item("a.alive", keepAlive: true), item("a.loaded", loaded: true),
                     item("a.unregistered", loaded: false), item("a.unknown")]
        #expect(BackgroundItems.startupCount(items) == 3)
    }
}
