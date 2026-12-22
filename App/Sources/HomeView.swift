import AppKit
import CleanerCore
import DesignSystem
import RemovalService
import ScanEngine
import SwiftUI

/// Home: one page that looks, shows one number and has one button. It checks the Mac by itself
/// when it opens (read-only), the magnolia opens as areas are checked, and Clean takes what
/// rebuilds itself. Everything else, each item with its reason, is one click away.
struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(ScanStore.self) private var store
    @Environment(Ambience.self) private var ambience
    @Environment(CleanStore.self) private var clean
    @Environment(CareStore.self) private var care
    @Environment(AppsStore.self) private var apps
    @Environment(ToolActions.self) private var tools
    @Environment(DevStore.self) private var dev
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(Prefs.scanOnOpen) private var scanOnOpen = true
    @State private var showsList = false
    @State private var burst = 0
    @State private var cheer = DoneLines.random()
    @State private var height: CGFloat = 760
    @Namespace private var glass
    private let accent = AccentHue.brand

    private enum Stage: Hashable { case idle, scanning, ready, cleaning, cleaned }

    private var stage: Stage {
        switch care.phase {
        case .running: return .cleaning
        case .finished: return .cleaned
        case .idle, .confirming: break
        }
        switch store.phase {
        case .idle: return .idle
        case .scanning: return .scanning
        case .done: return .ready
        }
    }

    var body: some View {
        ZStack {
            if showsList, stage == .ready {
                IncludedPage(back: { show(list: false) }, scanAgain: { scan(byHand: true) }, clean: cleanNow)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .move(edge: .trailing).combined(with: .opacity)))
            } else {
                overview
                    .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                            removal: .opacity))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .animation(AppSettings.reduceMotion ? .easeInOut(duration: 0.2) : Motion.morph, value: stage)
        .ambience(AppModule.smartScan.rawValue, accent: accent, state: store.backdropState,
                  calm: store.phase == .done && store.summary?.wasCancelled == true)
        .moduleAccent(accent)
        .onChange(of: store.items.count) { old, new in if store.phase == .scanning, new > old { ambience.spark() } }
        .onChange(of: clean.doneCount) { old, new in if stage == .cleaning, new > old { ambience.spark() } }
        .onChange(of: stage) { old, new in
            switch new {
            case .cleaning:
                showsList = false
                ambience.action(running: true)
            case .cleaned:
                cheer = DoneLines.random()
                burst += 1
                ambience.action(running: false)
            case .ready:
                if old == .scanning, readyBytes > 0 { burst += 1 }
            default: break
            }
        }
        // Going somewhere else leaves a finished result behind.
        .onDisappear { finish() }
        .sheet(isPresented: Binding(get: { care.sheetPresented }, set: { if !$0 { care.cancel() } })) { CareSheet() }
        .task { await begin() }
        .onChange(of: app.showOnboarding) { _, open in if !open { Task { await begin() } } }
        #if DEBUG
        .task(id: store.phase) { await playDemo() }
        #endif
    }

    // MARK: Starting

    /// Looks by itself when Home opens: it only reads, asks nothing and goes nowhere online.
    /// Off in Settings, in Low Power Mode, or while the first-run guide is open.
    private func begin() async {
        guard store.phase == .idle else { return }
        if app.started.contains(.smartScan) {
            app.started.remove(.smartScan)
            scan(byHand: false)
            return
        }
        guard scanOnOpen, !app.showOnboarding, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        #if DEBUG
        if AppSettings.args.contains("--no-autoscan") { return }
        #endif
        // The window and the splash come first.
        try? await Task.sleep(for: .milliseconds(app.splashing ? 1900 : 500))
        guard !Task.isCancelled, store.phase == .idle else { return }
        scan(byHand: false)
    }

    private func scan(byHand: Bool) {
        finish()
        showsList = false
        store.start()
        // Looking for app updates goes online, so only a scan you started does it.
        care.start(apps: apps, projectRoots: dev.roots.projectRoots, checkUpdates: byHand)
    }

    private func show(list: Bool) { withAnimation(Motion.settle) { showsList = list } }

    private func cleanNow() {
        care.start(scan: store, clean: clean, tools: tools, apps: apps, projectRoots: dev.roots.projectRoots)
    }

    private func finish() {
        guard care.phase == .finished else { return }
        care.close()
        clean.close()
        ambience.actionClosed()
    }

    // MARK: Figures

    /// What Clean frees on the disk: the ticked files, and the Trash once you added it.
    private var readyBytes: Int64 {
        let files = care.cleanupItems(store, clean).map(\.size.bytes).reduce(0, +)
        let trash = care.isOn(.trash, scan: store, clean: clean, apps: apps) ? (care.trashEntry(store)?.size.bytes ?? 0) : 0
        return files + trash
    }

    private var openness: Double {
        switch stage {
        case .idle: 0.30
        case .scanning: 0.12 + 0.76 * Double(store.finishedGroups) / Double(max(1, store.groups.count))
        case .ready, .cleaning, .cleaned: 1
        }
    }

    private var mood: MagnoliaMood {
        switch stage {
        case .scanning: .searching
        case .cleaning: .shedding
        default: .resting
        }
    }

    // MARK: Page

    private var overview: some View {
        // Room for the cards below the button at every window size.
        let tall = height > 860
        let flower = tall ? 300 : min(244, max(206, height * 0.30))
        return ScrollView {
            VStack(spacing: 0) {
                Magnolia(open: openness, size: flower, mood: mood, burst: burst)
                    .ambienceFocus()
                    .padding(.top, tall ? Spacing.xl : Spacing.s)
                    .padding(.bottom, tall ? Spacing.xl : Spacing.m)
                words
                    .frame(maxWidth: 620)
                    .backdropMask()
                if stage == .ready {
                    HomeExtras(showList: { show(list: true) })
                        .padding(.top, tall ? Spacing.xxl : Spacing.xl)
                        .transition(.opacity.combined(with: .offset(y: 16)))
                }
                if stage == .cleaned {
                    RunSummary()
                        .padding(.top, Spacing.xl)
                        .transition(.opacity.combined(with: .offset(y: 16)))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.xl)
            .frame(minHeight: max(0, height - 60), alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdge(.soft, for: .bottom)
        .edgeBar(edge: .bottom, spacing: 0) { if stage == .ready || stage == .idle { HomeFooter(scanAgain: { scan(byHand: true) }) } }
    }

    @ViewBuilder private var words: some View {
        VStack(spacing: Spacing.l) {
            switch stage {
            case .idle: idleWords
            case .scanning: scanningWords
            case .ready: readyWords
            case .cleaning: cleaningWords
            case .cleaned: cleanedWords
            }
        }
        // The old words leave before the new ones are read.
        .id(stage)
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)),
                                removal: .opacity.animation(.easeOut(duration: 0.12))))
    }

    private var idleWords: some View {
        Group {
            VStack(spacing: Spacing.s) {
                Text("A lighter Mac").font(Typography.heroTitle)
                Text("Finds what rebuilds itself and clears it. Your own files stay where they are.")
                    .font(Typography.heroSubtitle)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
            HeroButton("Look for Space", symbol: "sparkle.magnifyingglass", accent: accent) { scan(byHand: true) }
        }
    }

    private var scanningWords: some View {
        Group {
            RollingTotal(total: store.safeSoFar(), caption: "safe to clean so far", running: true)
            PetalProgress(groups: store.groups)
            HStack(spacing: Spacing.s) {
                Text(store.stepTitle.isEmpty ? "Getting ready" : store.stepTitle)
                    .font(Typography.capsule)
                    .foregroundStyle(Palette.secondaryText)
                    .contentTransition(.interpolate)
                    .lineLimit(1)
                Button("Stop") { store.cancel() }
                    .buttonStyle(.action(.tertiary, .small))
                    .keyboardShortcut(.cancelAction)
                    .help("Stop here and keep what was found")
            }
        }
    }

    @ViewBuilder private var readyWords: some View {
        let bytes = readyBytes
        if bytes >= Formats.cleanBelow {
            RollingTotal(total: ByteCount(bytes), caption: readyCaption)
                .animation(Motion.count, value: bytes)
            DiskPreview(freeing: bytes)
            VStack(spacing: Spacing.s) {
                HeroButton(care.preparing ? "One Moment" : "Clean", symbol: "sparkles", accent: accent) { cleanNow() }
                    .disabled(care.preparing || !hasWork)
                    .help("Each item is checked once more right before it goes")
                Button { show(list: true) } label: {
                    HStack(spacing: 4) {
                        Text("See what goes")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }
                }
                .buttonStyle(.action(.tertiary, .regular))
            }
        } else {
            VStack(spacing: Spacing.s) {
                Text("All clean")
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                Text(store.safe().contains(where: store.recommended) ? "Nothing is ticked right now." : "Nothing left here that rebuilds itself.")
                    .font(Typography.heroSubtitle)
                    .foregroundStyle(Palette.secondaryText)
            }
            if hasWork {
                HeroButton("Run", symbol: "sparkles", accent: accent) { cleanNow() }.disabled(care.preparing)
            }
            Button { show(list: true) } label: {
                HStack(spacing: 4) {
                    Text("See everything found")
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }
            }
            .buttonStyle(.action(.tertiary, .regular))
        }
    }

    private var hasWork: Bool {
        CarePart.allCases.contains { care.isOn($0, scan: store, clean: clean, apps: apps) }
    }

    private var readyCaption: String {
        let added = care.cleanupItems(store, clean).contains { $0.tier != .safe }
            || care.isOn(.trash, scan: store, clean: clean, apps: apps)
        return added ? "ready to clean, with what you added" : "ready to clean. All of it rebuilds itself"
    }

    private var cleaningWords: some View {
        Group {
            RollingTotal(total: ByteCount(clean.movedSoFar), caption: "freed so far", running: true)
            FlowProgressBar(value: care.progress(clean), accent: accent)
                .frame(width: 300)
            Text(care.workingLine(clean))
                .font(Typography.capsule)
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.interpolate)
                .frame(maxWidth: 440)
            Button("Stop", systemImage: "stop.fill") { clean.stop() }
                .buttonStyle(.action(.secondary, .regular))
                .disabled(clean.phase != .running)
                .help("Finishes the item in hand, then stops")
        }
    }

    private var cleanedWords: some View {
        Group {
            VStack(spacing: Spacing.xs) {
                Text(cheer)
                    .font(Typography.heroSubtitle)
                    .foregroundStyle(Palette.secondaryText)
                FlowCounter(bytes: care.outcome?.spaceFreed ?? 0, countsUp: true, size: 76)
                Text(care.outcomeLine)
                    .font(Typography.heroSubtitle)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
            DiskResult()
            HStack(spacing: Spacing.m) {
                if clean.receipt?.canPutBack == true {
                    Button("Put Back", systemImage: "arrow.uturn.backward") { clean.putBackAll { finish(); scan(byHand: false) } }
                        .buttonStyle(.action(.secondary, .large))
                        .help("Moves what this clean put in the Trash back where it was")
                }
                HeroButton("Done", symbol: "checkmark", accent: accent) { withAnimation(Motion.morph) { finish() } }
            }
        }
    }

    #if DEBUG
    /// Screenshot helpers, only with --demo-clean (nothing real runs): --home-clean presses Clean
    /// when the scan is done, --home-add adds the first two groups that wait for your OK, --home-list opens the list.
    private func playDemo() async {
        guard CleanStore.demoRun, store.phase == .done, care.phase == .idle else { return }
        try? await Task.sleep(for: .seconds(0.8))
        if AppSettings.args.contains("--home-add") {
            for c in store.categories(.review).prefix(2) { store.setAll(store.selectable(in: c), selected: true) }
        }
        if AppSettings.args.contains("--home-list") { show(list: true) }
        if AppSettings.args.contains("--home-clean") { cleanNow() }
    }
    #endif
}

// MARK: - Pieces

/// The page's one big button.
struct HeroButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled
    let title: String
    let symbol: String
    let accent: AccentHue
    var action: () -> Void
    @State private var hovered = false

    init(_ title: String, symbol: String, accent: AccentHue, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.accent = accent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, Spacing.xxl)
                .frame(minWidth: 172)
                .frame(height: 50)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .background(Capsule().fill(accent.prominent(colorScheme).gradient)
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
            .shadow(color: accent.color.opacity(hovered ? 0.55 : 0.32), radius: hovered ? 22 : 14, y: 6))
        .glass(.capsule, interactive: true)
        .scaleEffect(hovered && enabled ? 1.025 : 1)
        .opacity(enabled ? 1 : 0.5)
        .onHover { h in withAnimation(Motion.pop) { hovered = h } }
        .keyboardShortcut(.defaultAction)
    }
}

/// One petal per area the scan checks. Each fills with the area's colour when it is done.
struct PetalProgress: View {
    @Environment(ScanStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let groups: [RuleGroup]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(groups, id: \.self) { group in
                let state = store.progress[group]?.state ?? .waiting
                PetalMark()
                    .fill(state == .done ? AnyShapeStyle(LinearGradient(colors: [group.accent.color.opacity(0.55), group.accent.color], startPoint: .top, endPoint: .bottom))
                          : AnyShapeStyle(Color.primary.opacity(state == .running ? 0.28 : 0.11)))
                    .frame(width: 12, height: 18)
                    .scaleEffect(state == .running ? 1.18 : 1, anchor: .bottom)
                    .animation(reduceMotion ? nil : Motion.pop, value: state)
                    .help(group.title)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(store.finishedGroups) of \(groups.count) areas checked")
    }
}

/// The disk as one thin bar: what is used, what this clean gives back, and what is free.
struct DiskPreview: View {
    @Environment(MenuBarModel.self) private var disk
    let freeing: Int64

    var body: some View {
        if let v = disk.volume, v.total > 0 {
            VStack(spacing: 6) {
                DiskBar(total: v.total, free: disk.freeBytes, marked: min(freeing, v.total - disk.freeBytes))
                HStack {
                    Text("\(Formats.size(disk.freeBytes)) free now")
                    Spacer()
                    Text("\(Formats.size(disk.freeBytes + freeing)) after")
                        .fontWeight(.semibold)
                        .contentTransition(.numericText(value: Double(freeing)))
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Palette.secondaryText)
            }
            .frame(width: 340)
            .animation(Motion.settle, value: freeing)
            .accessibilityElement(children: .combine)
        }
    }
}

/// After a clean: where free space was and where it is.
private struct DiskResult: View {
    @Environment(CleanStore.self) private var clean
    @Environment(CareStore.self) private var care
    @Environment(MenuBarModel.self) private var disk

    var body: some View {
        let freed = care.outcome?.spaceFreed ?? 0
        if let v = disk.volume, v.total > 0, freed > 0 {
            let after = clean.freeAfter ?? disk.freeBytes
            let before = clean.freeBefore ?? after
            VStack(spacing: 6) {
                DiskBar(total: v.total, free: before, marked: max(0, min(after - before, freed)), done: true)
                Text(CleanStore.freeSpaceLine(before: before, after: after, removed: freed) ?? "")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
                if clean.snapshotsHolding {
                    Text("A Time Machine snapshot still holds some of it. macOS lets go of that on its own, usually within a day.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 340)
        }
    }
}

struct DiskBar: View {
    let total: Int64, free: Int64, marked: Int64
    var done = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let t = CGFloat(max(1, total))
            let used = max(0, total - free)
            let keep = max(0, w * CGFloat(max(0, used - marked)) / t)
            let mark = marked > 0 ? max(5, w * CGFloat(marked) / t) : 0
            HStack(spacing: 2) {
                Capsule().fill(Color.primary.opacity(0.26)).frame(width: keep)
                if marked > 0 {
                    Capsule()
                        .fill((done ? AccentHue.success : AccentHue.brand).color.gradient)
                        .frame(width: mark)
                        .shadow(color: (done ? AccentHue.success : AccentHue.brand).color.opacity(0.6), radius: 5)
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
        .frame(height: 8)
    }
}

/// The quiet line at the bottom: when it looked, a way to look again, and the one thing that
/// would let it find more.
private struct HomeFooter: View {
    @Environment(AppModel.self) private var app
    @Environment(ScanStore.self) private var store
    @State private var stats = Stats.shared
    var scanAgain: () -> Void

    var body: some View {
        HStack(spacing: Spacing.m) {
            if store.phase == .done {
                let stopped = store.summary?.wasCancelled == true
                HStack(spacing: 6) {
                    Image(systemName: stopped ? "pause.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(stopped ? Palette.tier(.review) : AccentHue.success.color)
                    Text(stopped ? "Stopped early" : "Checked in \(Formats.duration(.milliseconds(Int(store.checkedSeconds * 1000))))")
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryText)
                Button("Scan Again", systemImage: "arrow.clockwise", action: scanAgain)
                    .buttonStyle(.action(.tertiary, .small))
                    .keyboardShortcut("r")
            }
            Spacer(minLength: 0)
            if app.fullDiskAccess != .granted {
                Button { app.showOnboarding = true } label: { Label("Find More With Full Disk Access", systemImage: "lock.open") }
                    .buttonStyle(.action(.tertiary, .small))
                    .help("Safari, Mail and sandboxed apps keep caches macOS hides until you allow it")
            } else if stats.spaceFreed > 0 {
                Text("\(Formats.size(stats.spaceFreed)) freed so far")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
                    .help("Everything Macnolia has cleaned on this Mac. More in Settings, Stats")
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.m)
    }
}
