import AppKit
import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// Free Up Memory: pressure now, a plan of what holds memory and can stop, then measured
/// before and after. Opened from Performance and the menu bar panel. Every stop is polite and
/// confirmed; apps are never ticked for the user.
@MainActor @Observable
final class FreeMemoryStore {
    enum Phase: Equatable { case planning, ready, running, finished }

    var isPresented = false
    private(set) var phase: Phase = .planning
    private(set) var items: [MemoryReliefItem] = []
    var selection = MemoryReliefSelection([])
    private(set) var now: MemoryStats?
    private(set) var current: MemoryReliefItem?
    private(set) var outcome: MemoryReliefOutcome?
    private var task: Task<Void, Never>?
    private let context = ScanContext.live()

    /// Screenshot and demo helper (DEBUG): a made-up plan and fake actions, so nothing real stops.
    private var demo: Bool {
        #if DEBUG
        AppSettings.args.contains { $0.hasPrefix("--free-memory-demo") }
        #else
        false
        #endif
    }

    /// Only choosing what to stop is a sheet; the run and its result show on the window.
    var sheetPresented: Bool { isPresented && (phase == .planning || phase == .ready) }
    var onStage: Bool { isPresented && (phase == .running || phase == .finished) }

    func open(projectRoots: [URL]) {
        isPresented = true
        plan(projectRoots: projectRoots)
    }

    func close() {
        task?.cancel()
        isPresented = false
    }

    func plan(projectRoots: [URL]) {
        task?.cancel()
        outcome = nil
        current = nil
        now = SystemSampler.memory()
        animate(.smooth) { phase = .planning }
        if demo {
            showDemoPlan()
            return
        }
        let xcrun = context.xcrunPath
        task = Task { [weak self] in
            let (items, stats) = await MemoryPlanning.live(projectRoots: projectRoots, xcrunPath: xcrun)
            guard let self, !Task.isCancelled else { return }
            self.now = stats
            self.items = items
            self.selection = MemoryReliefSelection(items)
            animate(.smooth) { self.phase = .ready }
        }
    }

    func run() {
        let items = items
        let selection = selection
        let actions: any MemoryReliefActions = demo ? DemoActions() : LiveMemoryReliefActions(xcrunPath: context.xcrunPath)
        animate(.smooth) { phase = .running }
        task = Task { [weak self] in
            let outcome = await MemoryRelief.run(items, selection: selection, actions: actions, settle: .seconds(2)) { item in
                Task { @MainActor in self?.current = item }
            }
            guard let self else { return }
            self.outcome = outcome
            self.now = outcome.after
            Stats.shared.record(.memoryFreed, bytes: outcome.totalReleased, count: outcome.done)
            animate(.smooth) { self.phase = .finished }
        }
    }

    var chosen: [MemoryReliefItem] { selection.chosen(items) }

    private func showDemoPlan() {
        var input = MemoryReliefPlanner.Inputs()
        input.simulators = [
            SimulatorDevice(udid: "D1", name: "iPhone 17 Pro", runtime: "iOS 27.0", deviceType: "", state: "Booted",
                            isAvailable: true, diskSize: 0, lastUsed: nil, memory: 2_310_000_000),
            SimulatorDevice(udid: "D2", name: "iPad Air", runtime: "iPadOS 27.0", deviceType: "", state: "Booted",
                            isAvailable: true, diskSize: 0, lastUsed: nil, memory: 1_640_000_000),
        ]
        input.simulatorCPU = ["D1": 0.004, "D2": 0.22]
        input.devProcesses = [DevProcess(row: ProcessRow(pid: 48213, ppid: 1, name: "node", started: 0), kind: .orphan, tool: "node",
                                         command: "node", ports: [], workingDirectory: nil, project: "web-shop", app: nil,
                                         appIsOpen: false, memory: 912_000_000, evidence: [])]
        input.apps = [HeavyApp(pid: 501, name: "Safari", bundleID: "com.apple.Safari", memory: 3_420_000_000),
                      HeavyApp(pid: 502, name: "Xcode", bundleID: "com.apple.dt.Xcode", memory: 2_870_000_000),
                      HeavyApp(pid: 503, name: "Slack", bundleID: "com.example.chat", memory: 840_000_000)]
        input.fileCache = 5_200_000_000
        input.purgeAvailable = true
        items = MemoryReliefPlanner.plan(input)
        selection = MemoryReliefSelection(items)
        now = DemoActions.stats(used: 26_400_000_000, cached: 5_200_000_000, pressure: .warning)
        animate(.smooth) { phase = .ready }
        if AppSettings.args.contains("--free-memory-demo=finished") { run() }
    }
}

/// Reads what holds memory now: two process readings a moment apart (to tell idle simulators
/// from busy ones), simulators, dev processes, open apps with their helpers, and the file cache.
/// Read-only; shared by Free Up Memory, the Memory screen and Smart Scan.
enum MemoryPlanning {
    static func live(projectRoots: [URL], xcrunPath: String?) async -> ([MemoryReliefItem], MemoryStats?) {
        let interval: TimeInterval = 1.5
        let purgeAvailable = FileManager.default.isExecutableFile(atPath: "/usr/sbin/purge")
        let first = await Task.detached(priority: .userInitiated) { ProcessTable.live() }.value
        try? await Task.sleep(for: .seconds(interval))
        guard !Task.isCancelled else { return ([], nil) }
        let second = await Task.detached(priority: .userInitiated) { ProcessTable.live() }.value
        let cpu = await Task.detached(priority: .userInitiated) {
            MemoryRelief.simulatorCPU(first: first, second: second, interval: interval)
        }.value
        let sims = await SimulatorScanner(xcrunPath: xcrunPath).scan(table: second)
        struct OpenApp: Sendable { var pid: Int32; var name: String?; var bundleID: String?; var path: String? }
        let running = await MainActor.run {
            NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
                .map { OpenApp(pid: $0.processIdentifier, name: $0.localizedName, bundleID: $0.bundleIdentifier, path: $0.bundleURL?.path) }
        }
        let open = Set(running.compactMap(\.path))
        let procs = await DevProcessScanner(projectRoots: projectRoots, openApps: open).scan(table: second)
        let byApp = MemoryRelief.memoryByApp(second)
        var input = MemoryReliefPlanner.Inputs()
        input.simulators = sims?.devices ?? []
        input.simulatorCPU = cpu
        input.devProcesses = procs
        input.apps = running.compactMap { app in
            guard let path = app.path else { return nil }
            return HeavyApp(pid: app.pid, name: app.name ?? (path as NSString).lastPathComponent,
                            bundleID: app.bundleID, memory: byApp[path] ?? 0)
        }
        let stats = SystemSampler.memory()
        input.fileCache = stats?.cached ?? 0
        input.purgeAvailable = purgeAvailable
        return (MemoryReliefPlanner.plan(input), stats)
    }
}

/// The real stops: simctl shutdown, SIGTERM, an app's own Quit, and the system purge tool
/// behind the standard administrator prompt. Never used in tests.
struct LiveMemoryReliefActions: MemoryReliefActions {
    var xcrunPath: String?

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    func shutDownSimulator(udid: String) async throws {
        guard let xcrunPath else { throw Failure(description: "Xcode's simctl was not found") }
        try await SimulatorStopper(xcrunPath: xcrunPath).shutDown(udid: udid)
    }

    func quitProcess(_ row: ProcessRow) async -> Bool {
        let stopper = ProcessStopper()
        switch stopper.quit(row) {
        case .gone: return true
        case .changed, .refused: return false
        case .signalled:
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(500))
                if !stopper.isRunning(row) { return true }
            }
            return false
        }
    }

    func quitApp(pid: Int32, bundleID: String?) async -> Bool {
        let asked = await MainActor.run { () -> Bool in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            guard app.bundleIdentifier == bundleID else { return false }
            return app.terminate()
        }
        guard asked else { return await MainActor.run { NSRunningApplication(processIdentifier: pid) == nil } }
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(500))
            if await MainActor.run(body: { NSRunningApplication(processIdentifier: pid)?.isTerminated ?? true }) { return true }
        }
        return false
    }

    /// `purge` needs root. macOS shows its own administrator prompt; Macnolia never sees or
    /// keeps the password, and nothing runs setuid. The command is fixed text.
    func purgeFileCache() async throws {
        let message: String? = await MainActor.run {
            var error: NSDictionary?
            NSAppleScript(source: "do shell script \"/usr/sbin/purge\" with administrator privileges")?.executeAndReturnError(&error)
            return error.map { ($0[NSAppleScript.errorMessage] as? String) ?? "The purge did not run" }
        }
        if let message { throw Failure(description: message) }
    }

    func sampleMemory() async -> MemoryStats? { SystemSampler.memory() }
}

/// Fake stops for the demo and screenshots: waits a moment, stops nothing.
struct DemoActions: MemoryReliefActions {
    static func stats(used: Int64, cached: Int64, pressure: MemoryPressure) -> MemoryStats {
        var p = VMPages()
        p.internal = UInt64(used / 16384)
        p.external = UInt64(cached / 16384)
        return MemoryStats(pages: p, pageSize: 16384, total: 32_000_000_000, swapUsed: 0, swapTotal: 0, pressure: pressure)
    }

    final class Counter: @unchecked Sendable {
        var n = 0
    }

    let samples = Counter()

    func shutDownSimulator(udid: String) async throws { try? await Task.sleep(for: .milliseconds(400)) }
    func quitProcess(_ row: ProcessRow) async -> Bool { try? await Task.sleep(for: .milliseconds(300)); return true }
    func quitApp(pid: Int32, bundleID: String?) async -> Bool { try? await Task.sleep(for: .milliseconds(300)); return true }
    func purgeFileCache() async throws {}

    func sampleMemory() async -> MemoryStats? {
        samples.n += 1
        return samples.n == 1 ? Self.stats(used: 26_400_000_000, cached: 5_200_000_000, pressure: .warning)
            : Self.stats(used: 22_900_000_000, cached: 5_100_000_000, pressure: .normal)
    }
}

// MARK: Sheet

struct FreeMemorySheet: View {
    @Environment(FreeMemoryStore.self) private var store
    @Environment(DevStore.self) private var dev
    @State private var confirming = false
    private let accent = AppModule.performance.accent

    private var stage: FlowStage {
        switch store.phase {
        case .planning, .ready: .confirm
        case .running: .working
        case .finished: .done
        }
    }

    var body: some View {
        FlowSheet(stage: stage, accent: accent, symbol: "memorychip", title: title, subtitle: subtitle,
                  total: total, totalCaption: totalCaption) {
            rows
        } note: {
            note
        } leading: {
            if let m = store.now, stage != .done { PressurePill(pressure: m.pressure) }
        } trailing: {
            trailing
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button("Stop \(Formats.count(store.chosen.count, "item"))") { store.run() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    // MARK: Words

    private var title: String {
        switch store.phase {
        case .planning: "Looking at what holds memory"
        case .ready: store.items.isEmpty ? "Nothing to stop" : "Free Up Memory"
        case .running: "Stopping what you ticked"
        case .finished: "Memory freed"
        }
    }

    private var subtitle: String {
        switch store.phase {
        case .planning: return "Two quick readings of running processes, a moment apart."
        case .ready:
            if store.items.isEmpty { return "macOS uses free memory as cache and hands it back the moment an app needs it." }
            if let m = store.now { return "\(Formats.size(m.used)) of \(Formats.size(m.total)) in use. Apps are never ticked for you." }
            return "Apps are never ticked for you."
        case .running: return store.current.map { "\($0.title)…" } ?? "Starting…"
        case .finished:
            guard let b = store.outcome?.before, let a = store.outcome?.after else { return "Measured before and after." }
            var text = "\(Formats.size(b.used)) in use before, \(Formats.size(a.used)) after."
            if let o = store.outcome, o.cacheReleased > 0 {
                text += " File cache released: \(Formats.size(o.cacheReleased))."
            }
            return text + " Measured, not estimated."
        }
    }

    private var total: Int64 {
        switch store.phase {
        // Memory in use freed plus file cache released, so a purge-only run does not read zero.
        case .finished: store.outcome?.totalReleased ?? 0
        default: store.selection.bytes(store.items)
        }
    }

    private var totalCaption: String {
        switch store.phase {
        case .finished:
            if let o = store.outcome, o.cacheReleased > 0 {
                "freed: \(Formats.size(o.freed)) in use, \(Formats.size(o.cacheReleased)) file cache"
            } else {
                "of memory freed"
            }
        case .running: "being freed"
        default: "ticked to free"
        }
    }

    // MARK: Rows

    @ViewBuilder private var rows: some View {
        switch store.phase {
        case .planning:
            FlowRow("Reading memory use", detail: "Simulators, dev processes, apps and the file cache", bytes: nil, state: .working) {
                SymbolBadge(symbol: "memorychip", accent: accent, size: 30)
            }
        case .ready where store.items.isEmpty:
            FlowRow("No idle simulators, orphaned dev processes or heavy apps", detail: "Nothing here needs stopping", bytes: nil, state: .done) {
                SymbolBadge(symbol: "checkmark", accent: .success, size: 30)
            }
        case .ready, .running:
            ForEach(Array(MemoryReliefItem.Section.allCases.enumerated()), id: \.element) { index, section in
                let list = store.items.filter { $0.section == section }
                if !list.isEmpty {
                    Text(section.title)
                        .font(Typography.sectionTitle)
                        .foregroundStyle(FlowText.detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Spacing.m)
                        .padding(.top, index == 0 ? Spacing.xs : Spacing.m)
                        .padding(.bottom, Spacing.xxs)
                    ForEach(list) { row($0) }
                }
            }
        case .finished:
            ForEach(store.outcome?.results ?? [], id: \.item.id) { r in
                FlowRow(r.item.title, detail: label(r.result), bytes: r.item.bytes, state: state(r.result)) {
                    SymbolBadge(symbol: symbol(r.item.section), accent: accent, size: 30)
                }
            }
        }
    }

    private func row(_ item: MemoryReliefItem) -> some View {
        @Bindable var store = store
        let on = store.selection.ids.contains(item.id)
        let running = store.phase == .running
        let rowState: FlowRowState = !running ? .listed : (store.current?.id == item.id ? .working : (on ? .waiting : .listed))
        return FlowRow(item.title, detail: on && item.warning != nil ? "\(item.detail). \(item.warning ?? "")" : item.detail,
                       bytes: item.bytes, state: rowState) {
            HStack(spacing: Spacing.s) {
                TickBox(on: on, label: "Include \(item.title)") { store.selection.toggle(item.id) }
                    .disabled(running)
                SymbolBadge(symbol: symbol(item.section), accent: accent, size: 30)
            }
        }
        .opacity(running && !on ? 0.55 : 1)
    }

    private func symbol(_ s: MemoryReliefItem.Section) -> String {
        switch s {
        case .simulators: "iphone.gen3"
        case .devProcesses: "terminal"
        case .apps: "app"
        case .system: "internaldrive"
        }
    }

    private func state(_ r: MemoryReliefOutcome.Result) -> FlowRowState {
        switch r {
        case .done: .done
        case .stillRunning: .partly
        case .failed: .failed
        }
    }

    private func label(_ r: MemoryReliefOutcome.Result) -> String {
        switch r {
        case .done: "Stopped"
        case .stillRunning: "Still open, maybe waiting for you to save"
        case .failed(let why): why
        }
    }

    @ViewBuilder private var note: some View {
        switch stage {
        case .confirm:
            FlowNote("Each one is asked to quit the normal way and can ask you to save. Nothing is forced, and nothing on disk changes.",
                     symbol: "hand.raised", tint: AccentHue.success.color)
        case .working:
            FlowNote("Waiting for each one to close by itself.", symbol: "hourglass")
        case .done:
            FlowNote("macOS refills free memory with cache over time; that is normal and fast to hand back.",
                     symbol: "info.circle")
        }
    }

    @ViewBuilder private var trailing: some View {
        switch store.phase {
        case .finished:
            Button("Look Again") { store.plan(projectRoots: dev.roots.projectRoots) }
                .buttonStyle(.action(.secondary, .large))
            Button("Done") { store.close() }
                .buttonStyle(.action(.primary, .large))
                .keyboardShortcut(.defaultAction)
        default:
            Button("Cancel") { store.close() }
                .buttonStyle(.action(.secondary, .large))
                .keyboardShortcut(.cancelAction)
            Button("Free Up Memory", systemImage: "memorychip") { confirming = true }
                .buttonStyle(.action(.primary, .large))
                .disabled(store.phase != .ready || store.chosen.isEmpty)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var confirmTitle: String { "Stop \(Formats.count(store.chosen.count, "item"))?" }

    private var confirmMessage: String {
        let names = store.chosen.map { item -> String in
            switch item.action {
            case .shutDownSimulator: item.title.replacingOccurrences(of: "Shut down ", with: "") + " (simulator)"
            case .quitProcess, .quitApp: item.title.replacingOccurrences(of: "Quit ", with: "")
            case .purgeFileCache: "the inactive file cache"
            }
        }
        var text = "This stops: " + names.joined(separator: ", ") + "."
        let warnings = store.chosen.compactMap(\.warning)
        if !warnings.isEmpty { text += "\n\n" + warnings.joined(separator: "\n") }
        return text
    }
}

private struct PressurePill: View {
    let pressure: MemoryPressure
    var body: some View {
        Label("Pressure: \(pressure.title)", systemImage: "gauge.with.dots.needle.33percent")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(pressureColor(pressure))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(pressureColor(pressure).opacity(0.14), in: .capsule)
    }
}
