import CleanerCore
import DesignSystem
import RemovalService
import ScanEngine
import SwiftUI

/// "More, if you want it": what a clean could also take but never takes by itself. Each card is
/// one decision in plain words with what it costs, and one press adds it to the number above.
struct HomeExtras: View {
    @Environment(ScanStore.self) private var store
    @Environment(CleanStore.self) private var clean
    @Environment(CareStore.self) private var care
    @Environment(AppsStore.self) private var apps
    var showList: () -> Void
    @State private var askingToQuit = false

    /// Below this a card is not worth a decision; the list still has it.
    private static let worthAsking: Int64 = 100_000_000
    private static let most = 4

    var body: some View {
        let cards = self.cards
        let shown = Array(cards.prefix(Self.most))
        let extra = steps
        VStack(spacing: Spacing.l) {
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.s + 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("More, if you want it").font(Typography.cardTitle)
                        Spacer(minLength: Spacing.s)
                        if cards.count > shown.count {
                            Button("\(cards.count - shown.count) more") { showList() }
                                .buttonStyle(.action(.tertiary, .small))
                        }
                    }
                    .padding(.horizontal, Spacing.xs)
                    .backdropMask()
                    // One row that always fills the width, two when the window is narrow.
                    ViewThatFits(in: .horizontal) {
                        let least = CGFloat(shown.count) * 206
                        row(shown).frame(minWidth: least, idealWidth: least, maxWidth: .infinity)
                        VStack(spacing: Spacing.m) {
                            row(Array(shown.prefix(2)))
                            if shown.count > 2 { row(Array(shown.dropFirst(2))) }
                        }
                    }
                }
            }
            if !extra.isEmpty {
                HStack(spacing: Spacing.s) { ForEach(extra) { StepPill(step: $0) } }
            }
        }
        .frame(maxWidth: 920)
        .confirmationDialog("Quit \(quitNames)?", isPresented: $askingToQuit, titleVisibility: .visible) {
            Button("Quit and Add") { for item in openAppItems where !CleanStore.demoRun { store.quitAndInclude(item) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each app quits the normal way and can ask you to save first. Its caches are then added to the clean.")
        }
    }

    private func row(_ cards: [Card]) -> some View {
        HStack(alignment: .top, spacing: Spacing.m) { ForEach(cards) { ExtraCard(card: $0) } }
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Cards

    struct Card: Identifiable {
        enum State { case off, on, busy }
        var id: String
        var symbol: String
        var accent: AccentHue
        var title: String
        var detail: String
        var bytes: Int64
        var state: State
        var verb = "Add"
        var press: () -> Void
    }

    private var cards: [Card] {
        var out: [Card] = []
        if let trash = care.trashEntry(store), trash.size.bytes >= Formats.cleanBelow {
            let on = care.isOn(.trash, scan: store, clean: clean, apps: apps)
            out.append(Card(id: "trash", symbol: "trash", accent: .uninstaller, title: "Empty the Trash",
                            detail: "Gone for good once it is emptied", bytes: trash.size.bytes, state: on ? .on : .off) {
                withAnimation(Motion.settle) { care.setTrash(!on) }
            })
        }
        let open = openAppItems
        let openBytes = store.bytes(open)
        if openBytes >= Self.worthAsking {
            let names = openApps
            out.append(Card(id: "open", symbol: "app.badge", accent: .performance,
                            title: names.count == 1 ? "Quit \(names[0])" : "Quit \(names.count) open apps",
                            detail: names.count == 1 ? "Its cache can go once it is closed" : Self.list(names),
                            bytes: openBytes, state: open.contains { store.quitting.contains($0.id) } ? .busy : .off, verb: "Quit and Add") {
                askingToQuit = true
            })
        }
        for c in store.categories(.review) {
            let items = clean.eligible(store.selectable(in: c))
            let bytes = store.bytes(items)
            guard bytes >= Self.worthAsking else { continue }
            let on = !items.isEmpty && items.allSatisfy(store.isSelected)
            out.append(Card(id: c.id, symbol: c.group.symbol, accent: c.group.accent, title: c.title, detail: c.cost,
                            bytes: bytes, state: on ? .on : .off) {
                withAnimation(Motion.settle) { store.setAll(items, selected: !on) }
            })
        }
        // What you added stays in view; the rest by size.
        return out.sorted { a, b in (a.bytes, a.id) > (b.bytes, b.id) }
    }

    /// Safe caches that only wait for their app to close.
    private var openAppItems: [ScanItem] {
        store.blocked().filter { $0.tier == .safe && store.canQuitToInclude($0) }
    }

    private var openApps: [String] {
        var sizes: [String: Int64] = [:]
        for item in openAppItems { sizes[ScanStore.appToQuit(item) ?? "", default: 0] += item.size.bytes }
        return sizes.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map(\.key)
    }

    private var quitNames: String { ListFormatter.localizedString(byJoining: openApps) }

    private static func list(_ names: [String]) -> String {
        names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " and \(names.count - 2) more keep caches open" : " keep caches open")
    }

    // MARK: Steps

    struct Step: Identifiable {
        var id: CarePart
        var title: String
        var on: Bool
        var toggle: () -> Void
    }

    /// Memory and updates, only when there is a reason to mention them.
    private var steps: [Step] {
        var out: [Step] = []
        func add(_ part: CarePart, _ title: String) {
            let on = care.isOn(part, scan: store, clean: clean, apps: apps)
            out.append(Step(id: part, title: title, on: on) {
                withAnimation(Motion.settle) { care.togglePart(part, scan: store, clean: clean, apps: apps) }
            })
        }
        let pressure = care.memoryNow?.pressure ?? .unknown
        if CareStore.checks(.memory), pressure == .warning || pressure == .critical || !care.tickedMemory.isEmpty, !care.memoryItems.isEmpty {
            add(.memory, "Free up memory")
        }
        if CareStore.checks(.updates), apps.checkedAt != nil {
            let n = care.tickedUpdates(apps).count
            if n > 0 { add(.updates, "Update \(Formats.count(n, "app"))") }
        }
        return out
    }
}

private struct ExtraCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let card: HomeExtras.Card
    @State private var hovered = false

    var body: some View {
        let on = card.state == .on
        let parts = Formats.sizeParts(card.bytes)
        Button(action: card.press) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    SymbolBadge(symbol: card.symbol, accent: card.accent, size: 28)
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(parts.value).font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                        Text(parts.unit).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(Palette.secondaryText)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(card.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 29, alignment: .topLeading)
                }
                HStack(spacing: 5) {
                    if card.state == .busy {
                        FlowSpinner().frame(width: 13, height: 13)
                        Text("Waiting for it to close")
                    } else {
                        Image(systemName: on ? "checkmark.circle.fill" : "plus.circle.fill")
                            .contentTransition(.symbolEffect(.replace))
                        Text(on ? "Added" : card.verb)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? AccentHue.success.text(dark: colorScheme == .dark) : card.accent.text(dark: colorScheme == .dark))
            }
            .padding(Spacing.m + 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(.rect(cornerRadius: Radius.card))
        }
        .buttonStyle(.plain)
        .disabled(card.state == .busy)
        .glass(.rect(cornerRadius: Radius.card), tint: on ? AccentHue.success.color.opacity(colorScheme == .dark ? 0.16 : 0.14) : nil, interactive: true)
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(AccentHue.success.color.opacity(on ? 0.6 : 0), lineWidth: 1.5)
        }
        .scaleEffect(hovered ? 1.015 : 1)
        .onHover { h in withAnimation(Motion.pop) { hovered = h } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// A small step that is not about disk space, as a pill that switches on and off.
private struct StepPill: View {
    let step: HomeExtras.Step

    var body: some View {
        Button(action: step.toggle) {
            HStack(spacing: 7) {
                Image(systemName: step.on ? "checkmark.circle.fill" : step.id.symbol)
                    .foregroundStyle(step.on ? AccentHue.success.color : AccentHue.brand.color)
                    .contentTransition(.symbolEffect(.replace))
                Text(step.title)
            }
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, Spacing.m + 2)
            .frame(height: 32)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glass(.capsule, tint: step.on ? AccentHue.success.color.opacity(0.16) : nil, interactive: true)
        .help(step.id.blurb)
        .accessibilityAddTraits(step.on ? .isSelected : [])
    }
}

extension ScanCategory {
    /// What it costs to let the whole group go, in a few words.
    var cost: String {
        switch group {
        case .aiModels: "Downloads again if you need them"
        case .toolchains: "Your version manager installs them again"
        case .simulators: "Xcode can add them again. Apps inside go too"
        case .packageCaches: "The next install downloads again"
        case .projectBuilds, .worktrees: "The next build takes longer"
        case .browserAutomation: "The next test run downloads them again"
        case .xcode: "Xcode downloads or builds it again"
        case .containers: "Images download again when used"
        case .homebrew: "Homebrew downloads them again"
        case .aiApps: "Downloaded again when an app needs it"
        case .appCaches, .removedAppCaches, .logs, .updaters, .trash, .leftovers: "Not needed to run, slower the first time"
        }
    }
}

// MARK: - After a clean

/// What the run did, only as much as is worth a look: the steps when there were several, what was
/// left alone and why, and what went, folded away.
struct RunSummary: View {
    @Environment(CareStore.self) private var care
    @Environment(CleanStore.self) private var clean
    @State private var open: Set<String> = []

    private struct Area: Identifiable {
        var category: ScanCategory
        var bytes: Int64
        var id: String { category.id }
    }

    private var left: [RemovalService.ItemResult] {
        clean.results.filter {
            switch $0.outcome {
            case .trashed, .deleted, .alreadyGone: false
            case .partly, .skipped, .failed: true
            }
        }
    }

    private var areas: [Area] {
        var sums: [ScanCategory: Int64] = [:]
        for r in clean.results where r.outcome.bytes > 0 {
            sums[ScanCategory(group: clean.groupOf[r.item.id] ?? .appCaches, tier: r.item.tier), default: 0] += r.outcome.bytes
        }
        return sums.map { Area(category: $0.key, bytes: $0.value) }.sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        let steps = care.rows.count > 1 ? care.rows : []
        let left = left, areas = areas
        VStack(spacing: Spacing.s) {
            if !steps.isEmpty {
                VStack(spacing: 0) {
                    ForEach(steps) { row in
                        FlowRow(row.title, detail: care.rowNote[row.id] ?? row.detail, bytes: row.bytes, state: care.rowState[row.id] ?? .listed) {
                            SymbolBadge(symbol: row.symbol, accent: .brand, size: 30)
                        }
                    }
                }
                .padding(Spacing.xs)
                .surface(.card)
            }
            if !areas.isEmpty {
                fold("went", title: "What went", detail: areas.prefix(3).map(\.category.title).joined(separator: ", "), symbol: "sparkles") {
                    ForEach(areas) { a in
                        FlowRow(a.category.title, detail: a.category.blurb, bytes: a.bytes, state: .done) {
                            SymbolBadge(symbol: a.category.group.symbol, accent: a.category.group.accent, size: 28)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Show Receipt", systemImage: "doc.text") { clean.revealReceipt() }
                            .buttonStyle(.action(.tertiary, .small))
                            .disabled(clean.receipt == nil)
                    }
                    .padding(Spacing.s)
                }
            }
            if !left.isEmpty {
                fold("left", title: "\(Formats.count(left.count, "item")) left alone", detail: "Changed or in use since the scan", symbol: "hand.raised") {
                    ForEach(left, id: \.item.id) { r in
                        FlowRow(r.item.title, detail: Self.reason(r.outcome), bytes: r.item.size.bytes, state: .partly) {
                            if let image = OwnerIcon.image(for: r.item.ownerBundleID) {
                                Image(nsImage: image).resizable().frame(width: 24, height: 24)
                            } else {
                                SymbolBadge(symbol: "folder", accent: .frost, size: 28)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 560)
    }

    private static func reason(_ o: RemovalService.ItemOutcome) -> String {
        switch o {
        case .partly(let bytes, let why): "Freed \(Formats.size(bytes)). \(why.capitalizedFirst)"
        case .skipped(let why), .failed(let why): why.capitalizedFirst
        case .trashed, .deleted, .alreadyGone: ""
        }
    }

    private func fold(_ id: String, title: String, detail: String, symbol: String, @ViewBuilder content: () -> some View) -> some View {
        let isOpen = open.contains(id)
        return VStack(spacing: 0) {
            Button {
                withAnimation(Motion.settle) { if isOpen { open.remove(id) } else { open.insert(id) } }
            } label: {
                HStack(spacing: Spacing.m) {
                    Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(AccentHue.brand.color).frame(width: 28)
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(Palette.secondaryText).lineLimit(1)
                    Spacer(minLength: Spacing.s)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.tertiaryText)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s + 2)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen { content().transition(.opacity) }
        }
        .surface(.card)
    }
}
