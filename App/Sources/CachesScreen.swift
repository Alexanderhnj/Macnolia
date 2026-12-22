import CleanerCore
import DesignSystem
import RemovalService
import ScanEngine
import SwiftUI

/// Dev's Caches & Toolchains: the developer part of the scan Home makes, with its own figure,
/// list and Clean button.
struct CachesScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(ScanStore.self) private var store
    @Environment(Ambience.self) private var ambience
    @Environment(CleanStore.self) private var clean
    @State private var narrow = false
    private let module = AppModule.developerAI
    private let filter = ScanModule.developerAI
    private var accent: AccentHue { module.accent }

    var body: some View {
        ZStack {
            if store.phase == .done {
                ScrollView {
                    VStack(spacing: Spacing.xxl) {
                        RollingTotal(total: store.selectedReady(filter, clean), caption: caption, cleanBelow: true)
                        if store.visible(filter).isEmpty && store.ignoredItems(filter).isEmpty {
                            StateView(.empty, symbol: module.symbol, accent: accent, title: "Nothing to clean here")
                        } else {
                            FoundList(module: filter)
                        }
                    }
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Spacing.xl)
                    .padding(.vertical, Spacing.xxl)
                }
                .scrollEdge(.hard, for: .bottom)
                .transition(.opacity)
            } else {
                VStack(spacing: Spacing.xl) {
                    Spacer(minLength: 0)
                    ModuleEmblem(symbol: module.symbol, accent: accent, size: 84, active: true).ambienceFocus()
                    RollingTotal(total: store.safeSoFar(filter), caption: "safe to clean so far", running: true)
                    Text(store.stepTitle.isEmpty ? "Getting ready" : store.stepTitle)
                        .font(Typography.capsule)
                        .foregroundStyle(Palette.secondaryText)
                        .contentTransition(.interpolate)
                    GroupProgressGrid(groups: store.groups.filter { $0.module == filter })
                    Button("Stop") { store.cancel() }
                        .buttonStyle(.action(.tertiary, .small))
                        .keyboardShortcut(.cancelAction)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spacing.xl)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 900 } action: { narrow = $0 }
        .edgeBar(edge: .bottom, spacing: 0) { if store.phase == .done { actionBar } }
        .ambience(module.rawValue, accent: accent, state: store.backdropState,
                  calm: store.phase == .done && store.summary?.wasCancelled == true)
        .onChange(of: store.items.count) { old, new in if store.phase == .scanning, new > old { ambience.spark() } }
        .itemInspector()
        .moduleAccent(accent)
        // Only the confirmation is a sheet; the clean itself and its summary run on the window.
        .sheet(isPresented: Binding(get: { clean.isPresented && clean.phase == .confirming },
                                    set: { if !$0, clean.phase == .confirming { clean.close() } })) {
            CleanSheet(accent: accent)
        }
        .task {
            // The landing in front of this screen was the start.
            if store.phase == .idle, app.started.contains(module) {
                store.start()
                app.started.remove(module)
            }
        }
        #if DEBUG
        // Screenshot helper: --open-clean-sheet opens the confirmation after a scan; with
        // --demo-clean --demo-auto it plays the made-up run, which never touches a file.
        .onChange(of: store.phase) { _, phase in
            guard phase == .done, AppSettings.args.contains("--open-clean-sheet") else { return }
            clean.prepare(store.selectedItems(filter))
            if CleanStore.demoRun, AppSettings.args.contains("--demo-auto") {
                Task { try? await Task.sleep(for: .seconds(1)); clean.runDemo() }
            }
        }
        #endif
    }

    private var caption: String {
        let ready = clean.eligible(store.selectedItems(filter)).count
        return ready == 0 ? "Nothing ticked" : "ready to clean · " + Formats.count(ready, "item")
    }

    private var actionBar: some View {
        let ticked = store.selectedItems(filter)
        let ready = clean.eligible(ticked)
        // Safe items and simulators are removed for good, so the button says Clean; Your call alone may go to the Trash.
        let cleans = CleanStore.deleteSafeEnabled
            && (ready.isEmpty || ready.contains { $0.tier == .safe || StagePolicy.simctlRuleIDs.contains($0.ruleID) })
        return FloatingActionBar {
            if !CleanStore.movingEnabled { CleaningOffBadge() } else { CheckedFirstBadge() }
        } trailing: {
            HStack(spacing: Spacing.s) {
                Button { store.exportReport() } label: {
                    Label { if !narrow { Text("Export Report") } } icon: { Image(systemName: "square.and.arrow.up") }
                }
                .help("Export a Markdown report of this scan")
                .accessibilityLabel("Export Report")
                Button { store.start() } label: {
                    Label { if !narrow { Text("Scan Again") } } icon: { Image(systemName: "arrow.clockwise") }
                }
                .help("Scan Again")
                .accessibilityLabel("Scan Again")
            }
            .buttonStyle(.action(.secondary, .large))
            Button(cleans ? "Clean" : "Move to Trash", systemImage: cleans ? "sparkles" : "trash") { clean.prepare(ticked) }
                .buttonStyle(.action(.primary, .large))
                .disabled(ready.isEmpty)
                .help(ready.isEmpty ? "Tick what you want to clean" : "Review \(Formats.count(ready.count, "item")) before they go")
        }
    }
}

private extension ScanStore {
    /// What the ticked items a clean can take add up to.
    func selectedReady(_ module: ScanModule, _ clean: CleanStore) -> ByteCount { clean.eligible(selectedItems(module)).map(\.size).sum() }
}

// MARK: - Pieces

/// How a clean works: every item checked again right before it goes; Safe items removed for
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
    /// Still going up: the figure runs through the values in between, so it can be read all along.
    var running = false

    var body: some View {
        let parts = cleanBelow ? Formats.sizePartsOrClean(total.bytes)
            : total.bytes == 0 ? (value: "0", unit: "bytes") : total.parts
        VStack(spacing: Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                if running {
                    RunningFigure(bytes: Double(total.bytes))
                        .animation(.smooth(duration: 0.7), value: total.bytes)
                } else {
                    Text(parts.value)
                        .font(Typography.heroNumber)
                        .contentTransition(.numericText(value: Double(total.bytes)))
                    Text(parts.unit)
                        .font(Typography.heroUnit)
                        .foregroundStyle(Palette.secondaryText)
                        .contentTransition(.interpolate)
                }
            }
            Text(caption)
                .font(Typography.heroSubtitle)
                .foregroundStyle(Palette.secondaryText)
                .contentTransition(.interpolate)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A size that counts through every value on its way. Always the same number of decimals, so the
/// digits stand still while they change.
private struct RunningFigure: View, Animatable {
    var bytes: Double
    nonisolated var animatableData: Double {
        get { bytes }
        set { bytes = newValue }
    }

    var body: some View {
        let (amount, decimals, unit) = bytes >= 1e9 ? (bytes / 1e9, 2, "GB") : (bytes / 1e6, 0, "MB")
        Text(amount.formatted(.number.precision(.fractionLength(decimals)))).font(Typography.heroNumber)
        Text(unit).font(Typography.heroUnit).foregroundStyle(Palette.secondaryText)
    }
}
