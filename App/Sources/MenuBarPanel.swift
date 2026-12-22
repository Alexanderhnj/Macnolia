import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// The panel under the menu bar item: the Mac at a glance. One verdict, storage, the live
/// figures, and what the background monitor is doing. The same family as the main window: the
/// living backdrop with particles at the Subtle setting, glass cards, the same type and buttons.
struct MenuBarPanel: View {
    @Environment(MenuBarModel.self) private var model
    @Environment(AppModel.self) private var app
    @Environment(ScanStore.self) private var store
    @Environment(DevStore.self) private var dev
    /// The panel's own instance: the whole flow happens here, not in a window.
    @Environment(FreeMemoryStore.self) private var freeMemory
    @Environment(CleanStore.self) private var clean
    @Environment(CareStore.self) private var care
    @Environment(AppsStore.self) private var apps
    @Environment(ToolActions.self) private var tools
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Prefs.lastScanBytes) private var lastBytes = 0
    @AppStorage(Prefs.lastScanItems) private var lastItems = 0
    @AppStorage(Prefs.lowDiskThreshold) private var threshold = 0.10
    @AppStorage(Prefs.backgroundEffects) private var effects = ParticleDensity.full.rawValue
    @AppStorage(Prefs.generalEffect) private var generalEffect = GeneralEffect.automatic.rawValue
    @AppStorage(Prefs.autoClean) private var autoClean = CleanSchedule.off.rawValue
    @AppStorage(Prefs.notifications) private var notifications = true
    @State private var isOpen = false
    private let accent = AccentHue.brand

    var body: some View {
        // `threshold` is read so the panel redraws when the setting changes; the rule is the model's.
        let _ = threshold
        let health = model.health
        VStack(alignment: .leading, spacing: Spacing.m) {
            if freeMemory.isPresented {
                PanelMemoryView()
                    .transition(.opacity)
            } else {
                overview(health)
                    .transition(.opacity)
            }
        }
        .animation(Motion.settle, value: freeMemory.isPresented)
        .padding(Spacing.l)
        .frame(width: 320)
        .background { backdrop }
        .moduleAccent(accent)
        .onAppear {
            model.panelOpened(); isOpen = true
            #if DEBUG
            if AppSettings.args.contains("--panel-memory") { freeMemory.open(projectRoots: dev.roots.projectRoots) }
            #endif
        }
        .onDisappear { model.panelClosed(); isOpen = false }
    }

    // MARK: Overview

    @ViewBuilder private func overview(_ health: PerformanceHealth) -> some View {
        verdict(health)
        storage
        HStack(spacing: Spacing.m) {
            GlassStatTile("CPU", value: model.cpu.map { "\(Int(($0.total * 100).rounded()))" } ?? "–", unit: "%",
                          numeric: (model.cpu?.total ?? 0) * 100, symbol: "cpu.fill", tint: AccentHue.performance.color).filling()
            byteTile("Memory", model.memoryUsed, symbol: "memorychip.fill", tint: pressureColor(model.pressure)).filling()
                .help("In use of \(Formats.size(model.memoryTotal)). Pressure: \(model.pressure.title)")
        }
        status(health)

        // The two things to do from here. Memory leads when it is the problem.
        let memoryFirst = model.pressure == .warning || model.pressure == .critical
        VStack(spacing: Spacing.s) {
            Button { freeMemory.open(projectRoots: dev.roots.projectRoots) } label: {
                Label("Free Up Memory", systemImage: "memorychip").frame(maxWidth: .infinity)
            }
            .buttonStyle(.action(memoryFirst ? .primary : .secondary, .large))
            .help("Shows what holds memory right here, then stops what you tick")
            Button { cleanOrScan() } label: {
                Label(cleanTitle, systemImage: canClean ? "sparkles" : "sparkle.magnifyingglass").frame(maxWidth: .infinity)
            }
            .buttonStyle(.action(memoryFirst ? .secondary : .primary, .large))
            .disabled(store.phase == .scanning)
            .help(canClean ? "Cleans what rebuilds itself, in the main window" : "Looks for what can go. Nothing is removed yet")
        }

        HStack(spacing: Spacing.xs) {
            Button("Space Map", systemImage: "chart.pie") { open(.spaceMap) }
                .help("See what is using the disk")
            Button("Updates", systemImage: "arrow.triangle.2.circlepath") { open(.updater) }
                .help("Check apps for updates")
            Spacer()
            Button { open(.smartScan) } label: { Image(systemName: "macwindow") }
                .help("Open \(AppBrand.displayName)")
            Button { openSettings(); NSApp.activate() } label: { Image(systemName: "gearshape") }
                .help("Settings")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .help("Quit \(AppBrand.displayName), also from the menu bar")
        }
        .buttonStyle(.action(.tertiary, .small))
        watching
    }

    /// Fresh results in the window: clean them there. Otherwise scan first.
    private var canClean: Bool { store.phase == .done && !clean.eligible(store.selectedItems()).isEmpty }

    private var cleanTitle: String {
        if store.phase == .scanning { return "Scanning…" }
        return canClean ? "Clean \(Formats.size(store.selectedTotal().bytes))" : "Scan Now"
    }

    private func cleanOrScan() {
        open(.smartScan)
        if canClean {
            care.start(scan: store, clean: clean, tools: tools, apps: apps, projectRoots: dev.roots.projectRoots)
        } else {
            store.start()
        }
    }

    // MARK: Pieces

    /// The headline: how the Mac is doing, in the words Performance uses.
    private func verdict(_ health: PerformanceHealth) -> some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            ZStack {
                Circle().fill(levelColor(health.level, measured: health.measured).opacity(0.18))
                Image(systemName: health.measured ? levelSymbol(health.level) : "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(levelColor(health.level, measured: health.measured))
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(health.headline)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(health.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .animation(Motion.settle, value: health.headline)
    }

    /// Storage: the ring, what is free, and what the last scan found safe to free.
    private var storage: some View {
        let free = model.freeBytes
        let low = model.isLow
        return VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                DiskRing(fraction: 1 - model.freeFraction, low: low, accent: accent)
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 1) {
                    let parts = Formats.sizeParts(free)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(parts.value)
                            .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                            .contentTransition(.numericText(value: Double(free)))
                        Text(parts.unit + " free")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.secondaryText)
                    }
                    .animation(Motion.count, value: free)
                    Text("of \(Formats.size(model.volume?.total ?? 0)) on \(model.volume?.name ?? "this Mac")")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if low {
                    Badge("Low", symbol: "exclamationmark.triangle.fill", tint: .orange)
                        .help("Below \(Int((threshold > 0 ? threshold : 0.10) * 100))% free")
                }
            }
            Divider().opacity(0.5)
            Button { open(.smartScan) } label: {
                HStack(spacing: Spacing.s) {
                    Image(systemName: "sparkles").foregroundStyle(accent.color)
                    if let date = UserDefaults.standard.object(forKey: Prefs.lastScanDate) as? Date {
                        Text(lastBytes > 0 ? "\(Formats.size(Int64(lastBytes))) safe to free" : "Nothing to clean")
                            .fontWeight(.medium)
                            .help("From the last scan: \(Formats.count(lastItems, "item"))")
                        Spacer(minLength: 4)
                        Text(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                            .foregroundStyle(Palette.secondaryText).fixedSize()
                            .help(Formats.absolute(date))
                    } else {
                        Text("No scan yet").foregroundStyle(Palette.secondaryText)
                        Spacer(minLength: 0)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.tertiaryText)
                }
                .font(.system(size: 12))
                .lineLimit(1)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Home")
        }
        .padding(Spacing.m)
        .surface(.card, radius: 14)
    }

    /// One line per area the verdict is built from, each with its own light.
    private func status(_ health: PerformanceHealth) -> some View {
        VStack(spacing: 0) {
            ForEach(health.findings.filter { $0.area != .storage && $0.area != .processor }) { finding in
                Button { act(on: finding) } label: {
                    HStack(spacing: Spacing.s) {
                        Circle().fill(levelColor(finding.level, measured: true)).frame(width: 7, height: 7)
                        Text(title(finding.area))
                        Spacer(minLength: 4)
                        Text(finding.value).foregroundStyle(Palette.secondaryText).monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .frame(height: 26)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(finding.meaning)
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .surface(.card, radius: 14)
    }

    /// What Macnolia does while it sits here, in one honest line.
    private var watching: some View {
        let schedule = CleanSchedule(rawValue: autoClean) ?? .off
        return HStack(spacing: Spacing.s) {
            Image(systemName: notifications ? "bell.badge" : "bell.slash")
                .foregroundStyle(Palette.secondaryText)
            Text(watchingLine(schedule))
                .foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, Spacing.xs)
    }

    private func watchingLine(_ schedule: CleanSchedule) -> String {
        let clean = schedule == .off ? "" : " Cleans safe items \(schedule.rawValue.lowercased())."
        return (notifications ? "Watching quietly. You hear from it only when something needs you."
            : "Notifications are off.") + clean
    }

    private func title(_ area: PerformanceHealth.Area) -> String {
        switch area {
        case .memory: "Memory pressure"
        case .processor: "Processor"
        case .storage: "Storage"
        case .startup: "Starts at login"
        case .heat: model.battery == nil ? "Heat" : "Heat and battery"
        case .uptime: "Last restart"
        }
    }

    private func levelColor(_ level: PerformanceHealth.Level, measured: Bool) -> Color {
        guard measured else { return accent.color }
        return switch level {
        case .good: AccentHue.success.color
        case .watch: .orange
        case .act: .red
        }
    }

    private func levelSymbol(_ level: PerformanceHealth.Level) -> String {
        switch level {
        case .good: "checkmark"
        case .watch: "exclamationmark"
        case .act: "exclamationmark.triangle.fill"
        }
    }

    private func act(on finding: PerformanceHealth.Finding) {
        switch finding.area {
        case .memory: freeMemory.open(projectRoots: dev.roots.projectRoots)
        case .storage: open(.spaceMap)
        default: open(.performance)
        }
    }

    /// The main window's backdrop, quieter: the colour ground with particles at the Subtle
    /// density (or none when Background effects is Off). Animates only while the panel is open.
    private var backdrop: some View {
        let scanning = store.phase == .scanning
        return ParticleField(mode: scanning ? .scanning : .idle, accent: accent,
                             density: (ParticleDensity(rawValue: effects) ?? .full) == .off ? .off : .subtle,
                             style: (GeneralEffect(rawValue: generalEffect) ?? .automatic).particles, paused: !isOpen,
                             ground: scanning ? .scanning : .idle)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func open(_ module: AppModule) {
        app.selection = module
        AppDelegate.openMain = { openWindow(id: "main") }
        AppDelegate.showMain()
    }
}

struct DiskRing: View {
    /// Share of the disk in use, 0...1.
    let fraction: Double
    let low: Bool
    let accent: AccentHue

    var body: some View {
        ZStack {
            Circle().stroke(accent.color.opacity(0.16), lineWidth: 7)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(low ? AnyShapeStyle(Color.orange) : AnyShapeStyle(accent.color.gradient),
                        style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(Motion.settle, value: fraction)
            // A gauge, not a second number: the free space is written right beside it.
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(low ? AnyShapeStyle(Color.orange) : AnyShapeStyle(accent.color))
                .accessibilityLabel("\(Int((fraction * 100).rounded())) percent used")
        }
    }
}

/// The menu bar icon: a small gauge that fills in when something needs a look (disk low or
/// memory critical). It also hands the app delegate the way to open the main window.
struct MenuBarLabel: View {
    @Environment(MenuBarModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.lowDiskThreshold) private var threshold = 0.10

    var body: some View {
        let _ = threshold  // read so the icon redraws when the setting changes
        let attention = model.isLow || model.pressure == .critical
        Image(systemName: attention ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent")
            .symbolVariant(attention ? .fill : .none)
            .accessibilityLabel(attention ? "\(AppBrand.displayName): needs a look" : AppBrand.displayName)
            .onAppear { AppDelegate.openMain = { openWindow(id: "main") } }
    }
}
