import AppKit
import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// Memory: how full it is, where every gigabyte goes, which apps hold the most, and the honest
/// ways to free it. Read-only until you click Quit on an app or confirm Free Up Memory.
struct MemoryScreen: View {
    @Environment(PerformanceStore.self) private var store
    @Environment(FreeMemoryStore.self) private var freeMemory
    @Environment(DevStore.self) private var dev
    /// Shows the page even if the second sample is slow (a covered window is not sampled).
    @State private var waited = false
    private let accent = AppModule.memory.accent

    private var ready: Bool { (store.memory != nil && store.processesSampled) || waited }

    var body: some View {
        ScanStage(scanning: !ready) {
            ScanScene(module: .memory, motif: .bars, title: "Reading memory…",
                      detail: "How full it is, what holds it and what can let go.",
                      counters: [.init(label: "Pressure", value: store.memory?.pressure.title ?? "…"),
                                 .init(label: "In use", value: store.memory.map { Formats.memory($0.used) } ?? "…"),
                                 .init(label: "Apps", value: store.processesSampled ? "\(store.groups.filter(\.isApp).count)" : "…")])
        } results: {
            VStack(alignment: .leading, spacing: 0) {
                ModuleHeader(module: .memory, info: memoryInfo) {
                    let pressure = store.memory?.pressure ?? .unknown
                    GlassStatTile("Pressure", value: pressure == .unknown ? "–" : pressure.title, numeric: pressure.rank,
                                  symbol: "gauge.with.dots.needle.33percent", tint: pressureColor(pressure))
                    memoryTile("In use", store.memory?.used ?? 0, symbol: "memorychip.fill", tint: accent.color)
                    memoryTile("Swap", store.memory?.swapUsed ?? 0, symbol: "arrow.left.arrow.right", tint: AccentHue.spaceMap.color)
                }
                .padding(.horizontal, Layout.page)
                .padding(.top, Spacing.s)
                .padding(.bottom, Spacing.s)

                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.gutter) {
                        MemoryBreakdownCard()
                        MemoryAppsSection()
                    }
                    .padding(.horizontal, Layout.page)
                    .padding(.top, Spacing.s)
                    .padding(.bottom, Layout.page)
                }
                .scrollEdgeEffectStyle(.hard, for: .bottom)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if ready { FloatingActionBar {
                Button("Activity Monitor", systemImage: "waveform.path.ecg") { store.showInActivityMonitor() }
                    .buttonStyle(.action(.secondary, .large))
            } trailing: {
                Button("Free Up Memory…", systemImage: "memorychip") { freeMemory.open(projectRoots: dev.roots.projectRoots) }
                    .buttonStyle(.action(.primary, .large))
                    .help("See what holds memory and can stop, then choose")
            } }
        }
        .moduleAccent(accent)
        .ambience("memory", accent: accent, state: .done)
        .onAppear {
            store.screenAppeared()
            store.watchProcesses(true)
        }
        .onDisappear {
            store.watchProcesses(false)
            store.screenDisappeared()
        }
        .task {
            try? await Task.sleep(for: .seconds(6))
            waited = true
        }
        .sheet(isPresented: Binding(get: { freeMemory.sheetPresented },
                                    set: { if !$0, freeMemory.sheetPresented { freeMemory.close() } })) { FreeMemorySheet() }
        .animation(Motion.settle, value: ready)
    }
}

private let memoryInfo = """
    In use is what apps hold, what the system keeps for itself (wired) and what macOS has \
    squeezed (compressed). Cached is files kept in memory in case they are opened again: macOS \
    hands it back the moment an app needs room, so little free memory is normal.

    Quitting an app frees its memory for real. Free Up Memory also stops idle simulators and \
    leftover dev processes, and, with your administrator password, empties the file cache. That \
    only helps right before something big: macOS fills the cache again as you work.

    Sampled every 2 seconds while this screen is open; nothing is sampled when it is closed.
    """

extension MemoryPressure {
    /// For the rolling number in the Pressure tile.
    var rank: Double {
        switch self {
        case .normal: 1
        case .warning: 2
        case .critical: 3
        case .unknown: 0
        }
    }
}

// MARK: Breakdown

/// Pressure in words, one bar of where the memory goes, and the last two minutes.
private struct MemoryBreakdownCard: View {
    @Environment(PerformanceStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private struct Slice: Identifiable {
        var id: String { label }
        let label: String
        let bytes: Int64
        let color: Color
        let help: String
    }

    var body: some View {
        let m = store.memory
        let pressure = m?.pressure ?? .unknown
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(alignment: .top, spacing: Spacing.l) {
                ZStack {
                    Circle().fill(pressureColor(pressure).opacity(0.14)).frame(width: 56, height: 56)
                    Image(systemName: symbol(pressure)).font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(pressureColor(pressure))
                        .contentTransition(.symbolEffect(.replace))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline(m)).font(.system(size: 20, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText())
                    Text(advice(pressure)).font(.callout).foregroundStyle(Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Spacing.m)
                if store.memoryHistory.count >= 5 {
                    VStack(alignment: .trailing, spacing: 2) {
                        Sparkline(points: store.memoryHistory, color: AppModule.memory.accent.color, maximum: 100)
                            .frame(width: 150)
                        Text("In use, last 2 minutes").font(.system(size: 10)).foregroundStyle(Palette.secondaryText)
                    }
                }
            }
            if let m, m.total > 0 {
                let slices = slices(m)
                GeometryReader { g in
                    let total = max(1, Double(m.total))
                    HStack(spacing: 1.5) {
                        ForEach(slices) { s in
                            Rectangle().fill(s.color)
                                .frame(width: max(0, g.size.width * Double(s.bytes) / total - 1.5))
                                .help("\(s.label): \(Formats.memory(s.bytes)). \(s.help)")
                        }
                    }
                    .clipShape(Capsule())
                    .animation(.smooth, value: m)
                }
                .frame(height: 10)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Spacing.l) { legend(slices) }
                    VStack(alignment: .leading, spacing: 4) { legend(slices) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .solidCard(padding: Layout.cardPadding + 4)
    }

    @ViewBuilder private func legend(_ slices: [Slice]) -> some View {
        ForEach(slices) { s in
            HStack(spacing: 5) {
                Circle().fill(s.color).frame(width: 8, height: 8)
                Text(s.label).font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                Text(Formats.memory(s.bytes)).font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
            }
            .fixedSize()
            .help(s.help)
        }
    }

    private func slices(_ m: MemoryStats) -> [Slice] {
        let accent = AppModule.memory.accent
        let free = max(0, m.total - m.app - m.wired - m.compressed - m.cached)
        return [
            Slice(label: "Apps", bytes: m.app, color: accent.color, help: "What open apps and their helpers hold"),
            Slice(label: "System", bytes: m.wired, color: accent.deep.opacity(scheme == .dark ? 0.95 : 0.8),
                  help: "Wired memory macOS keeps for itself; it cannot be freed"),
            Slice(label: "Compressed", bytes: m.compressed, color: Color.orange.opacity(0.75),
                  help: "Memory macOS squeezed to make room. A lot of it means memory is tight"),
            Slice(label: "Cached", bytes: m.cached, color: accent.color.opacity(0.35),
                  help: "Files kept in case they are opened again, handed back the moment an app needs room"),
            Slice(label: "Free", bytes: free, color: Color.primary.opacity(0.10), help: "Not used at all"),
        ]
    }

    private func headline(_ m: MemoryStats?) -> String {
        guard let m, m.total > 0 else { return "Not measured yet" }
        return "\(Formats.memory(m.used)) of \(Formats.memory(m.total)) in use"
    }

    private func advice(_ p: MemoryPressure) -> String {
        switch p {
        case .normal:
            "Pressure is normal. macOS keeps spare memory busy as a cache and gives it back the moment an app needs it, so nothing needs freeing."
        case .warning:
            "Memory is getting tight and macOS is compressing. Quitting an app you are not using frees the most."
        case .critical:
            "Memory is short and the Mac is swapping to disk. Quit an app you are not using, then use Free Up Memory."
        case .unknown:
            "Could not read memory pressure from macOS yet."
        }
    }

    private func symbol(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .critical: "exclamationmark.triangle.fill"
        case .unknown: "gauge.with.dots.needle.0percent"
        }
    }
}

// MARK: Apps

/// The apps and processes that hold the most memory, live. The list holds still while the
/// pointer is over it, so a row never moves under a click.
private struct MemoryAppsSection: View {
    @Environment(PerformanceStore.self) private var store
    @State private var hovering = false
    @State private var held: [ProcessGroup] = []
    @State private var asked: Set<String> = []

    private var live: [ProcessGroup] {
        Array(store.groups.sorted { $0.memory > $1.memory }.prefix(15))
    }

    var body: some View {
        let rows = hovering && !held.isEmpty ? held : live
        let total = max(1, store.memory?.total ?? 1)
        VStack(alignment: .leading, spacing: Spacing.s) {
            SectionHeader("What holds memory") {
                Text(hovering ? "Paused while the pointer is here" : "Updates every 2 seconds · apps with their helpers")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                    .contentTransition(.opacity)
            }
            if !store.processesSampled {
                HStack { ProgressView().controlSize(.small); Text("Measuring…").foregroundStyle(Palette.secondaryText) }
                    .padding(Spacing.l)
            }
            LazyVStack(spacing: Layout.rowGap) {
                ForEach(rows) { group in
                    MemoryAppRow(group: group, share: Double(group.memory) / Double(total),
                                 asked: asked.contains(group.key)) {
                        quit(group)
                    }
                }
            }
            .padding(Spacing.xs)
            .surface(.card)
            .onHover { inside in
                if inside { held = live }
                withAnimation(Motion.settle) { hovering = inside }
            }
            .animation(.smooth, value: rows.map(\.key))
            Text("Quit asks the app to close the normal way, so it can ask you to save. \(Formats.count(store.unreadableProcesses, "system process", "system processes")) left out: measuring them needs administrator rights.")
                .font(.caption).foregroundStyle(Palette.secondaryText).fixedSize(horizontal: false, vertical: true)
                .padding(.top, Spacing.xs)
        }
    }

    private func quit(_ group: ProcessGroup) {
        guard let app = MemoryAppRow.runningApp(group) else { return }
        app.terminate()
        asked.insert(group.key)
        // Forget the mark once the app is gone (or after a while, if it waits for a save).
        Task {
            for _ in 0..<40 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(500)) }
            asked.remove(group.key)
        }
    }
}

private struct MemoryAppRow: View {
    @Environment(PerformanceStore.self) private var store
    let group: ProcessGroup
    let share: Double
    let asked: Bool
    let quit: () -> Void

    /// Apps you could quit yourself from the Dock: not Finder, not this app, nothing in /System.
    static func runningApp(_ group: ProcessGroup) -> NSRunningApplication? {
        guard group.isApp, !group.key.hasPrefix("/System/") else { return nil }
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.path == group.key && $0.activationPolicy == .regular
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                && $0.bundleIdentifier != "com.apple.finder"
        }
    }

    private var heavy: Bool { share >= 0.2 }

    var body: some View {
        HStack(spacing: Spacing.m) {
            if group.isApp {
                FileIcon(path: group.key, size: 28)
            } else {
                Image(systemName: "gearshape.2").font(.system(size: 16)).foregroundStyle(Palette.secondaryText).frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(group.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if group.processes.count > 1 {
                        Badge("\(group.processes.count)", symbol: "square.stack")
                            .help("\(group.processes.count) processes, helpers included")
                    }
                    if heavy { Badge("Uses a lot", symbol: "exclamationmark.circle", tint: .orange) }
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule().fill(heavy ? Color.orange : AppModule.memory.accent.color)
                            .frame(width: max(3, g.size.width * min(1, share)))
                    }
                }
                .frame(height: 4)
                .frame(maxWidth: 260)
            }
            Spacer(minLength: Spacing.m)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Formats.memory(group.memory)).font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
                Text(share.formatted(.percent.precision(.fractionLength(0))) + " of memory")
                    .font(.system(size: 9.5)).foregroundStyle(Palette.secondaryText)
            }
            .frame(width: 92, alignment: .trailing)
            Group {
                if asked {
                    Text("Asked to quit").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                } else if Self.runningApp(group) != nil {
                    Button("Quit", action: quit)
                        .buttonStyle(.action(.secondary, .small))
                        .help("Ask \(group.name) to quit, the same as ⌘Q. It can still ask you to save.")
                } else {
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
                    .help("Not an app you quit from the Dock")
                }
            }
            .frame(width: 84, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 8)
        .rowSurface()
        .accessibilityElement(children: .combine)
    }
}
