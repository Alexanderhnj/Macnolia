import CleanerCore
import DesignSystem
import RemovalService
import ScanEngine
import SwiftUI

/// Smart Scan, System Junk and Developer & AI share one screen; the two modules
/// show a filtered view of the same scan.
struct ScanScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(ScanStore.self) private var store
    @Environment(Ambience.self) private var ambience
    @Environment(MenuBarModel.self) private var disk
    @Environment(CleanStore.self) private var clean
    @Environment(FreeMemoryStore.self) private var freeMemory
    @Environment(CareStore.self) private var care
    @Environment(AppsStore.self) private var apps
    @Environment(DevStore.self) private var dev
    /// The category open in Smart Scan's detail, or nil for the overview.
    @State private var category: ScanCategory?
    @State private var narrow = false
    @State private var veryNarrow = false
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(Prefs.lastScanBytes) private var lastBytes = 0
    @AppStorage(Prefs.lastScanItems) private var lastItems = 0
    let module: AppModule
    @Namespace private var glass

    private var accent: AccentHue { module.accent }
    private var filter: ScanModule? {
        switch module {
        case .systemJunk: .systemJunk
        case .developerAI: .developerAI
        default: nil
        }
    }

    var body: some View {
        @Bindable var store = store
        ZStack {

            if store.phase == .done {
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: Spacing.xxl) {
                        Color.clear.frame(height: 0).id("top")
                        if let category {
                            ScanCategoryDetail(category: category, backTitle: module.title) { closeCategory() }
                                .padding(.top, Spacing.l)
                                .transition(.opacity)
                        } else {
                            hero
                            if module == .smartScan {
                                CarePlanSection {
                                    withAnimation(Motion.settle) { proxy.scrollTo("tier.safe", anchor: .top) }
                                }
                            }
                            if store.visible(filter).isEmpty && store.ignoredItems(filter).isEmpty {
                                StateView(.empty, symbol: module.symbol, accent: accent, title: "Nothing to clean here")
                            } else {
                                ScanOverview(module: filter, open: openCategory)
                            }
                            footnote
                        }
                        Color.clear.frame(height: 0).id("end")
                    }
                    .frame(maxWidth: Spacing.contentWidth)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Spacing.xl)
                    .padding(.top, Spacing.xxl)
                    .padding(.bottom, Spacing.xxl)
                }
                .scrollEdgeEffectStyle(.hard, for: .bottom)
                .onChange(of: category) { proxy.scrollTo("top", anchor: .top) }
                #if DEBUG
                // Screenshot helpers: --open-category=safe.xcode opens a category, --scroll-to-list shows the Safe cards.
                .task {
                    try? await Task.sleep(for: .seconds(1))
                    if let arg = AppSettings.args.first(where: { $0.hasPrefix("--open-category=") }) {
                        category = ScanCategory(id: String(arg.dropFirst("--open-category=".count)))
                    } else if AppSettings.args.contains("--scroll-to-list") {
                        proxy.scrollTo("tier.safe", anchor: .top)
                    } else if AppSettings.args.contains("--scroll-to-end") {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
                #endif
                }
                .transition(.opacity)
            } else {
                VStack(spacing: Spacing.xxl) {
                    Spacer(minLength: 0)
                    hero
                    if store.phase == .scanning { GroupProgressGrid(groups: shownGroups) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spacing.xl)
            }
        }
        // The screen's width, measured outside the bar so the bar's content never feeds back into it.
        .onGeometryChange(for: Bool.self) { $0.size.width < 980 } action: { narrow = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.width < 800 } action: { veryNarrow = $0 }
        .safeAreaBar(edge: .bottom, spacing: 0) { actionBar }
        .ambience(module.rawValue, accent: accent, state: store.backdropState,
                  calm: store.phase == .done && store.summary?.wasCancelled == true)
        .onChange(of: store.items.count) { old, new in
            if store.phase == .scanning, new > old { ambience.spark() }
            // A category that a clean emptied closes on its own.
            if let category, store.items(in: category).isEmpty { closeCategory() }
        }
        .onChange(of: store.phase) { _, phase in
            if phase != .done { category = nil }
        }
        .inspector(isPresented: Binding(get: { store.focused != nil && store.phase == .done },
                                        set: { if !$0 { store.focused = nil } })) {
            if let item = store.item(store.focused) {
                ItemInspector(item: item)
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 400)
            }
        }
        .moduleAccent(accent)
        // Only the confirmation is a sheet; the clean itself and its summary run on the window.
        .sheet(isPresented: Binding(get: { clean.isPresented && clean.phase == .confirming },
                                    set: { if !$0, clean.phase == .confirming { clean.close() } })) {
            CleanSheet(accent: accent)
        }
        .sheet(isPresented: Binding(get: { care.sheetPresented && module == .smartScan },
                                    set: { if !$0 { care.cancel() } })) {
            CareSheet()
        }
        .sheet(isPresented: Binding(get: { freeMemory.sheetPresented && module == .smartScan },
                                    set: { if !$0, freeMemory.sheetPresented { freeMemory.close() } })) {
            FreeMemorySheet()
        }
        #if DEBUG
        // Screenshot helper: open the confirmation (it only lists; nothing moves) after --autoscan.
        // With --demo-clean --demo-auto it also ticks the two largest Your call items and plays the
        // made-up run, which never touches a file.
        // --care-confirm opens Smart Scan's plan once memory and updates are read; --care-review=memory
        // opens one part's list. Both only list.
        .onChange(of: store.phase) { _, phase in
            guard phase == .done, module == .smartScan else { return }
            let review = AppSettings.args.first { $0.hasPrefix("--care-review=") }.flatMap { CarePart(rawValue: String($0.dropFirst("--care-review=".count))) }
            guard review != nil || AppSettings.args.contains("--care-confirm") else { return }
            Task {
                for _ in 0..<200 where care.memoryChecking || apps.checking || apps.phase != .done { try? await Task.sleep(for: .milliseconds(150)) }
                try? await Task.sleep(for: .seconds(1))
                if let review { care.debugReview = review } else {
                    care.prepare(scan: store, clean: clean, apps: apps, projectRoots: dev.roots.projectRoots)
                }
            }
        }
        .onChange(of: store.phase) { _, phase in
            guard phase == .done, AppSettings.args.contains("--open-clean-sheet") else { return }
            let demoAuto = CleanStore.demoRun && AppSettings.args.contains("--demo-auto")
            if demoAuto || (CleanStore.demoRun && AppSettings.args.contains("--demo-review")) { store.setAll(Array(clean.eligible(store.review(filter)).sorted { $0.size > $1.size }.prefix(2)), selected: true) }
            clean.prepare(store.selectedItems(filter))
            if demoAuto { Task { try? await Task.sleep(for: .seconds(1)); clean.runDemo() } }
        }
        #endif
        .task {
            // The landing in front of this screen was the user's start.
            if store.phase == .idle, app.started.contains(module) {
                startScan()
                app.started.remove(module)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--autoscan"), store.phase == .idle {
                try? await Task.sleep(for: .seconds(1.2))
                startScan()
            }
        }
    }

    /// Smart Scan also checks memory, updates and the rest of its plan beside the files.
    private func startScan() {
        store.start()
        if module == .smartScan { care.start(apps: apps, projectRoots: dev.roots.projectRoots) }
    }

    private func openCategory(_ c: ScanCategory) {
        withAnimation(Motion.settle) { category = c }
    }

    private func closeCategory() {
        withAnimation(Motion.settle) { category = nil }
    }

    private var shownGroups: [RuleGroup] {
        guard let filter else { return store.groups }
        return store.groups.filter { $0.module == filter }
    }

    // MARK: Hero

    private var title: String { module.title }

    @ViewBuilder private var hero: some View {
        VStack(spacing: Spacing.xl) {
            switch store.phase {
            case .idle:
                VStack(spacing: Spacing.s) {
                    Text(title).font(Typography.heroTitle)
                    Text(idleLine)
                        .font(Typography.heroSubtitle)
                        .foregroundStyle(Palette.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .transition(.blurReplace)
            case .scanning:
                RollingTotal(total: store.safeSoFar(filter), caption: "safe to clean so far")
                    .transition(.blurReplace)
            case .done:
                RollingTotal(total: ByteCount(doneBytes), caption: doneCaption, cleanBelow: true)
                    .transition(.blurReplace)
            }

            ZStack {
                if store.phase == .idle {
                    ScanHalo(accent: accent)
                        .frame(width: 260, height: 260)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                // The one deliberate morph in the app: Scan button, then progress, then the result.
                GlassEffectContainer(spacing: Spacing.xl) {
                    switch store.phase {
                    case .idle: scanButton
                    case .scanning: progressCapsule
                    case .done: summaryCapsule
                    }
                }
            }
            if store.phase == .idle {
                HStack(spacing: Spacing.s + 2) {
                    if lastBytes > 0 {
                        byteTile("Safe last time", Int64(lastBytes), symbol: "clock.arrow.circlepath", tint: accent.color)
                    }
                    byteTile("Free right now", disk.freeBytes, symbol: "internaldrive.fill",
                             tint: AccentHue.spaceMap.color)
                    if lastItems > 0 {
                        countTile("Items last time", lastItems, symbol: "list.bullet", tint: AccentHue.systemJunk.color)
                    }
                }
                .fixedSize()
                .transition(.blurReplace)
            }
        }
        .animation(AppSettings.reduceMotion ? .easeInOut(duration: 0.2) : Motion.morph, value: store.phase)
    }

    private var idleLine: String {
        switch module {
        case .systemJunk: "App caches, logs and leftovers that rebuild on their own."
        case .developerAI: "Build files, package caches and AI app data you can rebuild."
        default: "Cleans up, frees memory, tunes up and updates in one run. You see every step first."
        }
    }

    /// What the button frees on the disk: ticked files, and for Smart Scan the Trash when ticked.
    private var doneBytes: Int64 {
        let files = clean.eligible(store.selectedItems(filter)).map(\.size.bytes).reduce(0, +)
        guard module == .smartScan else { return files }
        let cleanup = care.isOn(.cleanup, scan: store, clean: clean, apps: apps) ? files : 0
        let trash = care.isOn(.trash, scan: store, clean: clean, apps: apps) ? (care.trashEntry(store)?.size.bytes ?? 0) : 0
        return cleanup + trash
    }

    private var doneCaption: String {
        let ready = clean.eligible(store.selectedItems(filter)).count
        if module == .smartScan {
            let files = care.isOn(.cleanup, scan: store, clean: clean, apps: apps) ? ready : 0
            let steps = care.stepCount(scan: store, clean: clean, apps: apps)
            var parts: [String] = []
            if files > 0 { parts.append(Formats.count(files, "item")) }
            if steps > 0 { parts.append(Formats.count(steps, "more step")) }
            return parts.isEmpty ? "Nothing ticked" : "Run frees now · " + parts.joined(separator: " · ")
        }
        return ready == 0 ? "Nothing ticked" : "Clean frees now · " + Formats.count(ready, "item")
    }

    private var scanButton: some View {
        Button {
            startScan()
        } label: {
            VStack(spacing: Spacing.xs) {
                Image(systemName: module == .smartScan ? "sparkle.magnifyingglass" : module.symbol)
                    .font(.system(size: 34, weight: .medium))
                Text("Scan").font(Typography.button)
            }
            .foregroundStyle(.white)
            .shadow(color: accent.deep.opacity(0.4), radius: 6, y: 2)
            .frame(width: 148, height: 148)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(accent.prominent(colorScheme).opacity(0.85)).interactive(), in: .circle)
        .glassEffectID("primary", in: glass)
        .ambienceFocus()
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel("Start scan")
    }

    private var progressCapsule: some View {
        HStack(spacing: Spacing.m) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.stepTitle)
                    .font(Typography.cardTitle)
                    .contentTransition(.interpolate)
                    .lineLimit(1)
                Text("\(store.finishedGroups) of \(store.groups.count) areas checked")
                    .font(Typography.cardDetail)
                    .foregroundStyle(Palette.secondaryText)
                    .contentTransition(.numericText(value: Double(store.finishedGroups)))
            }
            .frame(width: 300, alignment: .leading)
            Button {
                store.cancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.secondaryText)
            .help("Stop scanning and keep what was found")
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Stop scanning")
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.m + 2)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("primary", in: glass)
        .ambienceFocus()
    }

    private var summaryCapsule: some View {
        HStack(spacing: Spacing.m) {
            let cancelled = store.summary?.wasCancelled == true
            Image(systemName: cancelled ? "pause.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(cancelled ? Palette.tier(.review) : AccentHue.success.color)
            Text(cancelled ? "Stopped early" : "Checked in \(Formats.duration(.milliseconds(Int(store.checkedSeconds * 1000))))")
                .font(Typography.capsule)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.m)
        .fixedSize()
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("primary", in: glass)
    }

    @ViewBuilder private var footnote: some View {
        if let d = store.summary?.diagnostics {
            VStack(spacing: 4) {
                if !d.protectedHits.isEmpty {
                    Text("\(Formats.count(d.protectedHits.count, "match", "matches")) in protected places left out")
                }
                if !d.accessIssues.isEmpty {
                    Text("\(Formats.count(d.accessIssues.count, "place")) unreadable"
                         + (app.fullDiskAccess == .granted ? "" : " without Full Disk Access"))
                }
            }
            .font(Typography.cardDetail)
            .foregroundStyle(Palette.tertiaryText)
            .multilineTextAlignment(.center)
        }
    }

    // MARK: Action bar

    private var actionBar: some View {
        // In a narrow window the secondary buttons, then the Full Disk Access chip, keep their
        // icons and lose their titles (which move to the hover help). The choice follows the
        // screen's width, which never depends on what is in the bar, so layout cannot flip back
        // and forth the way a ViewThatFits or a measured bar here does.
        let done = store.phase == .done
        let iconButtons = done && narrow
        let iconStatus = done && veryNarrow
        return FloatingActionBar {
            HStack(spacing: Spacing.s) {
                if !CleanStore.movingEnabled { CleaningOffBadge() } else { CheckedFirstBadge() }
                if app.fullDiskAccess == .granted {
                    FooterChip(iconStatus ? "" : "Full Disk Access on", symbol: "checkmark.shield", symbolTint: AccentHue.success.color)
                        .help("Full Disk Access on")
                } else {
                    // Off is something to fix, so it is a real button that opens the guide.
                    Button { app.showOnboarding = true } label: {
                        Label { if !iconStatus { Text("Allow Full Disk Access") } } icon: { Image(systemName: "lock.shield") }
                    }
                    .buttonStyle(.action(.secondary, .large))
                    .help("Some caches stay hidden until Full Disk Access is on")
                    .accessibilityLabel("Allow Full Disk Access")
                }
            }
        } trailing: {
            if done {
                HStack(spacing: Spacing.s) {
                    Button { store.exportReport() } label: {
                        Label { if !iconButtons { Text("Export Report") } } icon: { Image(systemName: "square.and.arrow.up") }
                    }
                    .help("Export a Markdown report of this scan")
                    .accessibilityLabel("Export Report")
                    Button { startScan() } label: {
                        Label { if !iconButtons { Text("Scan Again") } } icon: { Image(systemName: "arrow.clockwise") }
                    }
                    .help("Scan Again")
                    .accessibilityLabel("Scan Again")
                }
                .buttonStyle(.action(.secondary, .large))
                if module == .smartScan { runButton } else { cleanButton }
            }
        }
        .animation(Motion.settle, value: store.phase)
    }

    /// Smart Scan's one button: shows the whole plan (files, Trash, memory, maintenance,
    /// updates) once, then runs it.
    @ViewBuilder private var runButton: some View {
        let on = CarePart.allCases.filter { care.isOn($0, scan: store, clean: clean, apps: apps) }
        Button(care.preparing ? "Checking…" : "Run", systemImage: "sparkles") {
            care.prepare(scan: store, clean: clean, apps: apps, projectRoots: dev.roots.projectRoots)
        }
        .buttonStyle(.action(.primary, .large))
        .disabled(on.isEmpty || care.preparing || care.phase == .running)
        .help(on.isEmpty ? "Tick a part of the plan to run it" : "Review the plan before anything happens: " + on.map(\.title).joined(separator: ", "))
    }

    /// Ticked Safe and Your call items go to the Trash (Your call only when you tick it).
    @ViewBuilder private var cleanButton: some View {
        let ticked = store.selectedItems(filter)
        let ready = clean.eligible(ticked)
        // Safe items and simulators are removed for good, so the button says Clean; Your call alone goes to the Trash.
        let cleans = CleanStore.deleteSafeEnabled
            && (ready.isEmpty || ready.contains { $0.tier == .safe || StagePolicy.simctlRuleIDs.contains($0.ruleID) })
        Button(cleans ? "Clean" : "Move to Trash", systemImage: cleans ? "sparkles" : "trash") { clean.prepare(ticked) }
            .buttonStyle(.action(.primary, .large))
            .disabled(ready.isEmpty)
            .help(ready.isEmpty ? "Tick what you want to clean"
                  : "Review \(Formats.count(ready.count, "item")) before they go")
    }

}

// MARK: - Pieces

/// Smart Scan's cleaning: every item checked again right before it goes; Safe items removed for
/// good, Your call items to the Trash.
struct CheckedFirstBadge: View {
    var body: some View {
        FooterChip("Checked first", symbol: "checkmark.shield", symbolTint: AccentHue.success.color)
            .help("Every item is checked again right before it goes. Safe items are removed for good: they rebuild on their own. Your call items go to the Trash, where they can be put back.")
    }
}

/// Hand-picked removals go only to the Trash, where they can be put back.
struct TrashOnlyBadge: View {
    var body: some View {
        FooterChip("Trash only", symbol: "arrow.uturn.backward.circle", symbolTint: AccentHue.success.color)
            .help("What you pick here goes to the Trash, where it can be put back. Free the space from the result when you are sure.")
    }
}

/// One chip per area being checked: waiting, running or done with what it found.
struct GroupProgressGrid: View {
    @Environment(ScanStore.self) private var store
    let groups: [RuleGroup]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 240), spacing: Spacing.s)], spacing: Spacing.s) {
            ForEach(groups, id: \.self) { group in
                let p = store.progress[group] ?? .init()
                HStack(spacing: Spacing.s) {
                    Image(systemName: group.symbol)
                        .foregroundStyle(p.state == .waiting ? AnyShapeStyle(.tertiary) : AnyShapeStyle(group.accent.color))
                        .frame(width: 18)
                    Text(group.title)
                        .font(Typography.cardDetail)
                        .lineLimit(1)
                        .foregroundStyle(p.state == .waiting ? .secondary : .primary)
                    Spacer(minLength: 4)
                    switch p.state {
                    case .waiting: EmptyView()
                    case .running: ProgressView().controlSize(.mini)
                    case .done:
                        let safe = store.safeSoFar(group: group)
                        Text(safe == .zero ? "–" : safe.formatted)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s)
                .surface(.card, radius: 100)
                .opacity(p.state == .waiting ? 0.6 : 1)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: 760)
        .animation(Motion.settle, value: store.progress)
    }
}

/// The big rolling number.
struct RollingTotal: View {
    var total: ByteCount
    var caption: String
    /// Reads "Clean" under 1 MB (for finished results, not a count still going up).
    var cleanBelow = false

    var body: some View {
        let parts = cleanBelow ? Formats.sizePartsOrClean(total.bytes)
            : total.bytes == 0 ? (value: "0", unit: "bytes") : total.parts
        VStack(spacing: Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Text(parts.value)
                    .font(Typography.heroNumber)
                    .contentTransition(.numericText(value: Double(total.bytes)))
                Text(parts.unit)
                    .font(Typography.heroUnit)
                    .foregroundStyle(Palette.secondaryText)
                    .contentTransition(.interpolate)
            }
            Text(caption)
                .font(Typography.heroSubtitle)
                .foregroundStyle(Palette.secondaryText)
                .contentTransition(.interpolate)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Two slow rings and a glow around the Scan button: the centre of the home screen. The rings
/// turn with Core Animation, which runs in the window server: no app CPU per frame.
private struct ScanHalo: View {
    let accent: AccentHue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.color.opacity(dark ? 0.45 : 0.32), accent.color.opacity(0)],
                                     center: .center, startRadius: 60, endRadius: 190))
                .frame(width: 380, height: 380)
            SpinningRings(hue: accent.hue, saturation: accent.saturation, dark: dark, spinning: !reduceMotion)
                .frame(width: 270, height: 270)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SpinningRings: NSViewRepresentable {
    var hue: Double
    var saturation: Double
    var dark: Bool
    var spinning: Bool

    func makeNSView(context: Context) -> RingsView { RingsView() }

    func updateNSView(_ view: RingsView, context: Context) {
        view.configure(.init(hue: hue, saturation: saturation, dark: dark, spinning: spinning))
    }
}

final class RingsView: NSView {
    private let inner = CAGradientLayer()
    private let innerMask = CAShapeLayer()
    private let dashed = CAShapeLayer()
    private let dots = CALayer()
    struct Look: Equatable {
        var hue: Double, saturation: Double, dark: Bool, spinning: Bool
    }

    private var configured: Look?
    private var laidOut: CGRect = .null

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(inner)
        layer?.addSublayer(dashed)
        layer?.addSublayer(dots)
        inner.type = .conic
        inner.startPoint = CGPoint(x: 0.5, y: 0.5)
        inner.endPoint = CGPoint(x: 0.5, y: 0)
        inner.mask = innerMask
        innerMask.fillColor = nil
        innerMask.strokeColor = NSColor.black.cgColor
        innerMask.lineWidth = 1.5
        innerMask.lineCap = .round
        dashed.fillColor = nil
        dashed.lineWidth = 1
        dashed.lineDashPattern = [2, 7]
        for _ in 0..<3 {
            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: 5, height: 5)
            dot.cornerRadius = 2.5
            dot.shadowRadius = 4
            dot.shadowOpacity = 1
            dot.shadowOffset = .zero
            dots.addSublayer(dot)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ look: Look) {
        guard look != configured else { return }
        configured = look
        let color = NSColor(hue: look.hue, saturation: look.saturation, brightness: 0.92, alpha: 1)
        let secondary = NSColor(hue: (look.hue + 0.06).truncatingRemainder(dividingBy: 1), saturation: look.saturation,
                                brightness: 0.92, alpha: 1)
        let dashOpacity = look.dark ? 0.32 : 0.28
        let spinning = look.spinning
        inner.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.75).cgColor,
                        secondary.withAlphaComponent(0).cgColor]
        dashed.strokeColor = color.withAlphaComponent(dashOpacity).cgColor
        for case let dot in dots.sublayers ?? [] {
            dot.backgroundColor = color.cgColor
            dot.shadowColor = color.cgColor
        }
        for (l, dir) in [(inner as CALayer, 1.0), (dashed, -1.0), (dots, -1.0)] {
            l.removeAnimation(forKey: "spin")
            guard spinning else { continue }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = dir * 2 * Double.pi
            spin.duration = 40
            spin.repeatCount = .infinity
            l.add(spin, forKey: "spin")
        }
    }

    override func layout() {
        super.layout()
        guard bounds != laidOut else { return }
        laidOut = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        let center = CGPoint(x: b.midX, y: b.midY)
        for l in [inner as CALayer, dashed, dots] {
            l.bounds = b
            l.position = center
        }
        let innerSide: CGFloat = 196, outerSide: CGFloat = 250
        innerMask.frame = b
        innerMask.path = CGPath(ellipseIn: CGRect(x: center.x - innerSide / 2 + 0.75, y: center.y - innerSide / 2 + 0.75,
                                                  width: innerSide - 1.5, height: innerSide - 1.5), transform: nil)
        dashed.path = CGPath(ellipseIn: CGRect(x: center.x - outerSide / 2 + 0.5, y: center.y - outerSide / 2 + 0.5,
                                               width: outerSide - 1, height: outerSide - 1), transform: nil)
        for (i, dot) in (dots.sublayers ?? []).enumerated() {
            let a = Double(i) * 2 * .pi / 3 + .pi / 2
            dot.position = CGPoint(x: center.x + cos(a) * outerSide / 2, y: center.y + sin(a) * outerSide / 2)
        }
        CATransaction.commit()
    }
}
