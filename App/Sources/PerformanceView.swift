import Charts
import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// Performance: what this Mac is doing right now, explained. Read-only.
struct PerformanceScreen: View {
    @Environment(PerformanceStore.self) private var store
    @Environment(FreeMemoryStore.self) private var freeMemory
    @Environment(DevStore.self) private var dev
    private let accent = AppModule.performance.accent

    var body: some View {
        @Bindable var store = store
        ScanStage(scanning: !store.checked) {
            ScanScene(module: .performance, motif: .bars, title: "Checking your Mac…",
                      detail: "Memory pressure, processor load, storage, heat and what starts at login.",
                      counters: [.init(label: "Processor", value: store.cpu.map { "\(Int(($0.total * 100).rounded()))%" } ?? "…"),
                                 .init(label: "Memory", value: store.memory?.pressure.title ?? "…"),
                                 .init(label: "Login items", value: store.backgroundLoaded ? "\(store.startupCount)" : "…")])
        } results: {
            VStack(alignment: .leading, spacing: 0) {
                ModuleHeader(module: .performance, info: info) {
                    GlassStatTile("CPU", value: store.cpu.map { "\(Int(($0.total * 100).rounded()))" } ?? "–", unit: "%",
                                  numeric: (store.cpu?.total ?? 0) * 100, symbol: "cpu.fill", tint: accent.color)
                    memoryTile("Memory used", store.memory?.used ?? 0, symbol: "memorychip.fill", tint: AccentHue.developer.color)
                    byteTile("Disk free", store.volume?.free ?? 0, symbol: "internaldrive.fill", tint: AccentHue.spaceMap.color)
                }
                .padding(.horizontal, Layout.page)
                .padding(.top, Spacing.s)
                SegmentedControl("Section", selection: $store.tab,
                                 segments: PerformanceStore.Tab.allCases.map { Segment($0, $0.rawValue) })
                .padding(.horizontal, Layout.page)
                .padding(.top, Layout.gutter)
                .padding(.bottom, Spacing.s)

                ScrollView {
                    Group {
                        switch store.tab {
                        case .overview: OverviewSection()
                        case .processes: ProcessesSection()
                        case .background: BackgroundSection()
                        case .storage: StorageSection()
                        case .maintenance: MaintenanceSection()
                        }
                    }
                    .padding(.horizontal, Layout.page)
                    .padding(.top, Spacing.s)
                    .padding(.bottom, Layout.page)
                    .transition(.opacity)
                }
                .scrollEdgeEffectStyle(.hard, for: .bottom)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if store.checked { FloatingActionBar {
                Button("Activity Monitor", systemImage: "waveform.path.ecg") { store.showInActivityMonitor() }
                    .buttonStyle(.action(.secondary, .large))
            } trailing: {
                Button("Free Up Memory…", systemImage: "memorychip") { freeMemory.open(projectRoots: dev.roots.projectRoots) }
                    .buttonStyle(.action(.primary, .large))
                    .help("See what holds memory and can stop, then choose")
            } }
        }
        .moduleAccent(accent)
        .ambience("performance", accent: accent, state: .done)
        .onAppear {
            if let arg = AppSettings.args.first(where: { $0.hasPrefix("--performance-tab=") }),
               let tab = PerformanceStore.Tab.allCases.first(where: { $0.rawValue.lowercased() == arg.split(separator: "=").last?.lowercased() }) {
                store.tab = tab
            }
            store.screenAppeared()
        }
        .task { await store.runCheck() }
        .onDisappear { store.screenDisappeared() }
        .animation(Motion.settle, value: store.tab)
        .sheet(isPresented: Binding(get: { freeMemory.sheetPresented },
                                    set: { if !$0, freeMemory.sheetPresented { freeMemory.close() } })) { FreeMemorySheet() }
        .task {
            #if DEBUG
            if AppSettings.args.contains(where: { $0.hasPrefix("--free-memory") }) {
                freeMemory.open(projectRoots: dev.roots.projectRoots)
            }
            #endif
        }
    }
}

private let info = """
    Sampled every 2 seconds while this screen is open; nothing is sampled when it is closed or \
    hidden.

    Free Up Memory lists what holds memory and can stop: idle simulators, orphaned dev \
    processes, the apps you choose and, with an administrator password, the inactive file \
    cache. Nothing stops until you confirm, apps are asked to quit the normal way, and the \
    result is measured. macOS also frees cached memory on its own the moment an app needs it.

    Maintenance tasks run one at a time, each after you confirm. Two need an administrator \
    password, which macOS asks for itself. \
    Login items added in System Settings and Apple's own agents in /System are not listed.

    "macOS can free" is purgeable space: caches, local snapshots and iCloud copies macOS removes \
    on its own when it needs room. "Used" never includes it.
    """

// MARK: Overview

private struct OverviewSection: View {
    @Environment(PerformanceStore.self) private var store
    @Environment(FreeMemoryStore.self) private var freeMemory
    @Environment(DevStore.self) private var dev
    @Environment(AppModel.self) private var app
    @State private var restartNote = false
    private let columns = Array(repeating: GridItem(.flexible(), spacing: Layout.gutter, alignment: .top), count: 3)

    var body: some View {
        let health = store.health
        VStack(alignment: .leading, spacing: Layout.gutter) {
            let lead = health.findings.first { $0.level == health.level && $0.action != .none }
            HealthHeadline(health: health, actionTitle: lead?.actionTitle ?? "") { act(lead?.action ?? .none) }
            LazyVGrid(columns: columns, spacing: Layout.gutter) {
                ForEach(health.findings) { f in
                    AreaCard(finding: f) { act(f.action) }
                }
            }
            topApps
        }
        .alert("Restart when it suits you", isPresented: $restartNote) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Save your work, then choose Apple menu > Restart. Macnolia never restarts your Mac for you.")
        }
    }

    private func act(_ action: PerformanceHealth.Action) {
        switch action {
        case .freeMemory: freeMemory.open(projectRoots: dev.roots.projectRoots)
        case .showProcesses: store.tab = .processes
        case .openSpaceMap: app.started.insert(.spaceMap); app.selection = .spaceMap
        case .showBackground: store.tab = .background
        case .showBattery:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
        case .restartAdvice: restartNote = true
        case .none: break
        }
    }

    private var topApps: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            SectionHeader("Busiest now")
            let top = store.groups.sorted { $0.cpu > $1.cpu }.prefix(5)
            if top.isEmpty {
                Text("Measuring…").font(.caption).foregroundStyle(Palette.secondaryText)
            } else {
                VStack(spacing: Layout.rowGap) { ForEach(Array(top)) { ProcessGroupRow(group: $0) } }
                    .padding(Spacing.xs)
                    .surface(.card)
            }
        }
    }
}

func pressureColor(_ p: MemoryPressure) -> Color {
    switch p {
    case .normal: .green
    case .warning: .orange
    case .critical: .red
    case .unknown: .secondary
    }
}

private struct StatCard<Content: View>: View {
    let title: String
    let symbol: String
    let accent: AccentHue
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Label(title, systemImage: symbol).font(Typography.sectionTitle).foregroundStyle(Palette.secondaryText)
            content
        }
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .solidCard(padding: Layout.cardPadding + 2)
    }
}

private struct Figure: View {
    let label: String
    let text: String
    init(label: String, value: Int64) { self.label = label; self.text = Formats.size(value) }
    init(label: String, text: String) { self.label = label; self.text = text }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10)).foregroundStyle(Palette.secondaryText)
            Text(text).font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .contentTransition(.numericText())
        }
    }
}

struct Sparkline: View {
    let points: [PerformanceStore.Point]
    let color: Color
    var maximum: Double

    var body: some View {
        Chart(points) { p in
            AreaMark(x: .value("Time", p.id), y: .value("Value", p.value))
                .foregroundStyle(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Time", p.id), y: .value("Value", p.value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.6))
                .interpolationMethod(.monotone)
        }
        .chartYScale(domain: 0...maximum)
        .chartXScale(domain: (points.last?.id ?? 0) - PerformanceStore.historyLength + 1 ... max(1, points.last?.id ?? 1))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 44)
        .animation(.smooth, value: points)
    }
}

extension TimeInterval {
    var durationText: String {
        let f = DateComponentsFormatter()
        f.allowedUnits = self >= 86400 ? [.day, .hour] : [.hour, .minute]
        f.unitsStyle = .abbreviated
        return f.string(from: self) ?? ""
    }
}

// MARK: Processes

private struct ProcessesSection: View {
    @Environment(PerformanceStore.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                SectionHeader("By app, helpers included")
                SegmentedControl("Sort", selection: $store.processSort,
                                 segments: PerformanceStore.ProcessSort.allCases.map { Segment($0, $0.rawValue) }, size: .small)
            }
            if !store.processesSampled {
                HStack { ProgressView().controlSize(.small); Text("Measuring…").foregroundStyle(Palette.secondaryText) }
                    .padding(Spacing.l)
            }
            LazyVStack(spacing: Layout.rowGap) {
                ForEach(store.sortedGroups()) { ProcessGroupRow(group: $0) }
            }
            .padding(Spacing.xs)
            .surface(.card)
            Text("\(Formats.count(store.unreadableProcesses, "system process", "system processes")) left out: measuring them needs administrator rights\(store.reportsEnergy ? "" : ". No energy figures per process on this Mac")")
                .font(.caption).foregroundStyle(Palette.secondaryText).fixedSize(horizontal: false, vertical: true)
                .padding(.top, Spacing.xs)
        }
    }
}

private struct ProcessGroupRow: View {
    @Environment(PerformanceStore.self) private var store
    let group: ProcessGroup

    var body: some View {
        HStack(spacing: Spacing.m) {
            if group.isApp {
                FileIcon(path: group.key, size: 28)
            } else {
                Image(systemName: "gearshape.2").font(.system(size: 16)).foregroundStyle(Palette.secondaryText).frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if group.processes.count > 1 {
                        Badge("\(group.processes.count)", symbol: "square.stack")
                    }
                }
                if let note = group.note {
                    Text(note).font(.system(size: 11)).foregroundStyle(Palette.secondaryText).lineLimit(2)
                }
            }
            Spacer(minLength: Spacing.m)
            metric(group.cpu.formatted(.number.precision(.fractionLength(1))) + " %", "CPU", width: 58)
            metric(ByteCount(group.memory).formatted, "Memory", width: 76)
            if store.reportsEnergy { metric(group.power >= 0.01 ? group.power.formatted(.number.precision(.fractionLength(2))) + " W" : "–", "Power", width: 60) }
            Menu {
                if group.isApp { Button("Reveal App in Finder") { store.reveal(group.key) } }
                else if group.key.hasPrefix("/") { Button("Reveal in Finder") { store.reveal(group.key) } }
                Button("Show in Activity Monitor") { store.showInActivityMonitor() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 8)
        .rowSurface()
    }

    private func metric(_ value: String, _ label: String, width: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value).font(.system(size: 12, weight: .medium).monospacedDigit())
            Text(label).font(.system(size: 9.5)).foregroundStyle(Palette.secondaryText)
        }
        .frame(width: width, alignment: .trailing)
    }
}

// MARK: Background items

private struct BackgroundSection: View {
    @Environment(PerformanceStore.self) private var store
    private let accent = AppModule.performance.accent

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            summary
            if store.loadingBackground && !store.backgroundLoaded {
                HStack { ProgressView().controlSize(.small); Text("Reading launch agents, daemons and app helpers…").foregroundStyle(Palette.secondaryText) }
                    .padding(Spacing.l)
            }
            let orphans = store.backgroundItems.filter(\.isOrphan)
            if !orphans.isEmpty {
                SectionHeader("Left behind", count: orphans.count)
                    .help("The program is gone and no installed app claims it")
                rows(orphans)
            }
            let rest = store.backgroundItems.filter { !$0.isOrphan }
            ForEach(kinds, id: \.self) { kind in
                let items = rest.filter { $0.kind == kind }
                if !items.isEmpty {
                    SectionHeader(Self.plural(kind), count: items.count)
                    rows(items)
                }
            }
        }
        .onAppear { store.loadBackground() }
    }

    private let kinds: [BackgroundItem.Kind] = [.userAgent, .allUsersAgent, .daemon, .appAgent, .appDaemon, .loginItemApp]

    static func plural(_ kind: BackgroundItem.Kind) -> String {
        switch kind {
        case .userAgent: "Your launch agents"
        case .allUsersAgent: "Launch agents (all users)"
        case .daemon: "Launch daemons (system)"
        case .appAgent: "Agents inside apps"
        case .appDaemon: "Daemons inside apps"
        case .loginItemApp: "Login item helpers"
        }
    }

    private var summary: some View {
        HStack(spacing: Spacing.m) {
            if store.backgroundLoaded {
                Badge(Formats.count(store.backgroundItems.count, "item"), symbol: "gearshape.2")
                Badge("\(store.orphanCount) left behind", tint: store.orphanCount > 0 ? .orange : nil)
                Badge("\(store.backgroundItems.filter { $0.pid != nil }.count) running", tint: .green)
                if !store.launchdAnswered {
                    Badge("Loaded state unknown", symbol: "questionmark")
                        .help("launchd did not answer")
                }
            }
            Spacer()
            Button("Login Items", systemImage: "arrow.up.forward.app") { store.openLoginItemsSettings() }
                .buttonStyle(.action(.secondary, .small))
                .help("Open Login Items in System Settings")
        }
    }

    private func rows(_ items: [BackgroundItem]) -> some View {
        VStack(spacing: Layout.rowGap) { ForEach(items) { BackgroundRow(item: $0) } }
            .padding(Spacing.xs)
            .surface(.card)
    }
}

private struct BackgroundRow: View {
    @Environment(PerformanceStore.self) private var store
    let item: BackgroundItem

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            if let owner = item.ownerPath {
                FileIcon(path: owner, size: 28)
            } else {
                Image(systemName: item.isOrphan ? "questionmark.app.dashed" : "terminal")
                    .font(.system(size: 18)).foregroundStyle(item.isOrphan ? .orange : .secondary).frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.ownerName ?? item.label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if item.isOrphan { Chip(text: "App not found", tint: .orange) }
                    if item.runAtLoad { Chip(text: "At login") }
                    if item.keepAlive { Chip(text: "Kept running") }
                }
                if let sibling = item.sameDeveloperApp {
                    Text("No app claims it; signed by the developer of \(sibling)").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                }
                if item.ownerName != nil {
                    Text(item.label).font(.system(size: 11).monospaced()).foregroundStyle(Palette.secondaryText).lineLimit(1).truncationMode(.middle)
                }
                if let program = item.program {
                    Text(tildePath(program) + (item.programExists ? "" : "  (missing)"))
                        .font(.system(size: 10.5)).foregroundStyle(item.programExists ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange))
                        .lineLimit(1).truncationMode(.middle)
                }
                // The kind is the section header; only the signature is new here.
                Text(item.teamID.map { "Team \($0)" } ?? "Unsigned")
                    .font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText)
            }
            Spacer(minLength: Spacing.m)
            // Read-only: a state, not a switch. Turning items off arrives with phase 3.
            Text(state).font(.system(size: 11, weight: .medium)).foregroundStyle(item.pid != nil ? .green : .secondary)
            Button { store.reveal(item.plistPath) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.action(.tertiary, .small))
                .help("Reveal in Finder")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 9)
        .rowSurface()
    }

    private var state: String {
        if let pid = item.pid { return "Running · pid \(pid)" }
        switch item.loaded {
        case .some(true): return "Loaded, idle"
        case .some(false): return "Not loaded"
        case .none: return "Unknown"
        }
    }
}

private struct Chip: View {
    let text: String
    var tint: Color?
    var body: some View { Badge(text, tint: tint) }
}

// MARK: Storage

private struct StorageSection: View {
    @Environment(PerformanceStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let v = store.volume {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text(v.name).font(Typography.cardTitle)
                    Gauge(value: Double(v.used - v.purgeable), in: 0...Double(max(1, v.total))) { EmptyView() }
                        .gaugeStyle(.linearCapacity)
                        .tint(AppModule.performance.accent.color)
                    HStack(spacing: Spacing.l) {
                        Figure(label: "Total", value: v.total)
                        Figure(label: "Used", value: v.used - v.purgeable)
                        Figure(label: "Free", value: v.free)
                        Figure(label: "Of it, macOS frees", value: v.purgeable)
                    }
                }
                .solidCard()
            }
            SectionHeader("Local snapshots", count: store.snapshots.count)
            if store.snapshotsLoaded && store.snapshots.isEmpty {
                Text("None").font(.caption).foregroundStyle(Palette.secondaryText)
            }
            ForEach(store.snapshots, id: \.name) { s in
                HStack(alignment: .top, spacing: Spacing.m) {
                    Image(systemName: s.kind == .timeMachine ? "clock.arrow.circlepath" : "camera.aperture")
                        .foregroundStyle(Palette.secondaryText).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.date.map(Formats.absolute) ?? s.name)
                            .font(.system(size: 12.5, weight: .medium))
                        Text(s.explanation).font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                    }
                    Spacer()
                    Text("size needs admin").font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText)
                        .help("macOS shows snapshot sizes only to administrators (tmutil with sudo).")
                }
                .padding(.horizontal, Spacing.m).padding(.vertical, 8)
                .solidCard(padding: 0)
            }
        }
        .onAppear { store.loadSnapshots() }
    }
}

// MARK: Maintenance

private struct MaintenanceSection: View {
    @Environment(ToolActions.self) private var tools
    @State private var confirm: MaintenanceTask?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("For one specific problem each. None makes a healthy Mac faster.")
                .font(Typography.cardDetail).foregroundStyle(Palette.secondaryText)
            ForEach(MaintenanceTask.all) { task in
                HStack(alignment: .top, spacing: Spacing.m) {
                    SymbolBadge(symbol: task.symbol, accent: AppModule.performance.accent, size: 26)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.title).font(Typography.cardTitle)
                        Text(task.what).font(.system(size: 12))
                        Label(task.helps, systemImage: "checkmark.circle").font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                        Label(task.cost, systemImage: "exclamationmark.circle").font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                        switch tools.state(task.id) {
                        case .done(let text):
                            Label(text, systemImage: "checkmark.circle.fill").font(.system(size: 11.5, weight: .medium)).foregroundStyle(AccentHue.success.color)
                        case .failed(let text):
                            Label(text, systemImage: "xmark.circle.fill").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.red)
                        default: EmptyView()
                        }
                    }
                    Spacer()
                    if tools.state(task.id) == .running {
                        ProgressView().controlSize(.small).accessibilityLabel("Running")
                    } else {
                        Button("Run…", systemImage: "play.fill") { confirm = task }
                            .buttonStyle(.action(.secondary, .small))
                            .help(task.adminScript == nil ? "Asks first, then runs" : "Asks first. macOS then asks for your administrator password")
                    }
                }
                .solidCard()
            }
        }
        .confirmationDialog(confirm.map { "\($0.title)?" } ?? "", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible, presenting: confirm) { task in
            Button("Run") { tools.run(task) }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text(task.cost + (task.adminScript == nil ? "" : " macOS asks for your password in its own dialog. Macnolia never sees it."))
        }
    }
}

// MARK: Health pieces

private extension PerformanceHealth.Level {
    var color: Color {
        switch self {
        case .good: AccentHue.success.color
        case .watch: .orange
        case .act: .red
        }
    }
    var title: String {
        switch self {
        case .good: "Good"
        case .watch: "Worth a look"
        case .act: "Needs attention"
        }
    }
    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .watch: "exclamationmark.circle.fill"
        case .act: "exclamationmark.triangle.fill"
        }
    }
}

private extension PerformanceHealth.Area {
    var title: String {
        switch self {
        case .memory: "Memory"
        case .processor: "Processor"
        case .storage: "Storage"
        case .startup: "Login & Background"
        case .heat: "Heat & Battery"
        case .uptime: "Since Restart"
        }
    }
    var symbol: String {
        switch self {
        case .memory: "memorychip"
        case .processor: "cpu"
        case .storage: "internaldrive"
        case .startup: "power"
        case .heat: "thermometer.medium"
        case .uptime: "clock.arrow.circlepath"
        }
    }
}

/// One state for the whole Mac, with the one thing worth doing.
private struct HealthHeadline: View {
    let health: PerformanceHealth
    let actionTitle: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    /// Not measured yet: a neutral mark, never the green "good" one.
    private var unmeasured: Bool { !health.measured && health.level == .good }
    private var tint: Color { unmeasured ? Palette.secondaryText : health.level.color }
    private var symbol: String { unmeasured ? "gauge.with.dots.needle.0percent" : health.level.symbol }

    var body: some View {
        HStack(spacing: Spacing.l) {
            ZStack {
                Circle().fill(tint.opacity(0.14)).frame(width: 64, height: 64)
                    .scaleEffect(pulse ? 1.08 : 1)
                Image(systemName: symbol).font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(health.headline).font(.system(size: 22, weight: .semibold, design: .rounded))
                    .contentTransition(.opacity)
                Text(health.summary).font(.callout).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.m)
            if health.level != .good, !actionTitle.isEmpty {
                Button(actionTitle, systemImage: "arrow.right", action: action)
                    .buttonStyle(.action(.secondary, .regular))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .solidCard(padding: Layout.cardPadding + 4)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One area: status, figure, what it means, one action. All cards share one height.
private struct AreaCard: View {
    let finding: PerformanceHealth.Finding
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Label(finding.area.title, systemImage: finding.area.symbol)
                    .font(Typography.sectionTitle).foregroundStyle(Palette.secondaryText)
                Spacer()
                Image(systemName: finding.level.symbol).foregroundStyle(finding.level.color)
                    .help(finding.level.title)
            }
            Text(finding.value).font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(finding.meaning).font(.caption).foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if finding.action != .none {
                Button(finding.actionTitle, action: action)
                    .buttonStyle(.action(.tertiary, .small))
            } else {
                Text(" ").font(.caption).hidden()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
        .solidCard(padding: Layout.cardPadding + 2)
        .overlay(alignment: .top) {
            Capsule().fill(finding.level.color.opacity(finding.level == .good ? 0.35 : 0.8))
                .frame(height: 3).padding(.horizontal, 22)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(finding.area.title): \(finding.value), \(finding.level.title). \(finding.meaning)")
    }
}
