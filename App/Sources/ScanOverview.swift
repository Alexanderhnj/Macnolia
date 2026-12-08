import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

// MARK: - Categories

/// One card on the Smart Scan overview: one rule group's items that carry one label.
/// A group with both Safe and Your call items shows up once in each section.
struct ScanCategory: Identifiable, Hashable {
    let group: RuleGroup
    let tier: SafetyTier
    var id: String { "\(tier.rawValue).\(group.rawValue)" }

    init(group: RuleGroup, tier: SafetyTier) {
        self.group = group
        self.tier = tier
    }

    /// The card's name. A group with cards in both sections gets two names, so the two never read the same.
    var title: String {
        switch (group, tier) {
        case (.simulators, .safe): "Simulator caches"
        case (.simulators, _): "Simulator devices"
        default: group.title
        }
    }

    var blurb: String {
        switch (group, tier) {
        case (.simulators, .safe): "Caches and unavailable simulators Xcode rebuilds by itself."
        case (.simulators, _): "Devices and runtimes Xcode can download again."
        default: group.blurb
        }
    }

    /// "safe.xcode" back into a category (used by the screenshot helper).
    init?(id: String) {
        let parts = id.split(separator: ".").map(String.init)
        guard parts.count == 2, let tier = SafetyTier(rawValue: parts[0]), let group = RuleGroup(rawValue: parts[1]) else { return nil }
        self.init(group: group, tier: tier)
    }
}

extension ScanStore {
    /// The cards for one section, largest first.
    func categories(_ tier: SafetyTier, _ module: ScanModule? = nil) -> [ScanCategory] {
        let items = tier == .safe ? safe(module) : review(module)
        return Dictionary(grouping: items, by: \.group)
            .map { (category: ScanCategory(group: $0.key, tier: tier), bytes: $0.value.map(\.size.bytes).reduce(0, +)) }
            .sorted { $0.bytes > $1.bytes }
            .map(\.category)
    }

    /// What a card can tick: the group's items with the card's label.
    func selectable(in category: ScanCategory) -> [ScanItem] {
        (category.tier == .safe ? safe() : review()).filter { $0.group == category.group }
    }

    /// Everything the detail screen lists: what can be ticked, then what waits on a condition.
    func items(in category: ScanCategory) -> [ScanItem] {
        let locked = blocked().filter { $0.group == category.group && $0.tier == category.tier }
        return selectable(in: category).sorted { $0.size > $1.size } + locked.sorted { $0.size > $1.size }
    }

    func bytes(_ items: [ScanItem]) -> Int64 { items.map(\.size.bytes).reduce(0, +) }

    /// Ticked, partly ticked (nil) or not.
    func tickState(_ items: [ScanItem]) -> Bool? {
        let on = items.filter(isSelected).count
        return on == 0 ? false : on == items.count ? true : nil
    }
}

extension RuleGroup {
    /// One plain sentence on what the group holds.
    var blurb: String {
        switch self {
        case .appCaches: "Files apps keep so they open faster. They fill up again as you use them."
        case .removedAppCaches: "Caches left behind by apps that are no longer on this Mac."
        case .logs: "Records of what apps and macOS did, and old crash reports."
        case .updaters: "Installers left behind after apps updated themselves."
        case .trash: "What is already in the Trash."
        case .leftovers: "Temporary files apps forgot to tidy up."
        case .xcode: "DerivedData, device support and archives Xcode makes as you build."
        case .simulators: "Simulator devices and runtimes Xcode can download again."
        case .packageCaches: "Downloads kept by npm, SwiftPM, Cargo, pip and other package tools."
        case .toolchains: "Language and SDK versions your version managers installed."
        case .homebrew: "Old downloads and versions Homebrew keeps around."
        case .containers: "Docker images, build cache and stopped containers."
        case .aiApps: "Caches and downloads kept by AI apps."
        case .aiModels: "Models downloaded for local AI. Big to download again."
        case .browserAutomation: "Browsers downloaded for testing tools like Playwright."
        case .projectBuilds: "Build output inside your projects, such as node_modules and .build."
        case .worktrees: "Extra working copies made by coding agents."
        }
    }
}

extension SafetyTier {
    /// The quiet note beside a tier's section header on the overview.
    var sectionNote: String {
        switch self {
        case .safe: "Rebuilds itself · ticked for you"
        case .review: "Costs a download or rebuild · never ticked for you"
        case .personal: "Left alone, with the reason"
        }
    }
}

// MARK: - Overview

/// Smart Scan's results: where the space is, what is safe right now, then the Safe, Your call
/// and Protected sections, and the screens that look after the rest.
struct ScanOverview: View {
    @Environment(ScanStore.self) private var store
    /// System Junk and Caches & Toolchains show their own part of the scan; nil for everything.
    var module: ScanModule? = nil
    var open: (ScanCategory) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            SpaceBreakdown(module: module, open: open)
            CategorySection(module: module, tier: .safe, open: open).id("tier.safe")
            CategorySection(module: module, tier: .review, open: open)
            ProtectedSection(module: module)
            SelfCleanSection(module: module)
            if module == nil {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    SectionHeader("More to check") { EmptyView() }
                    ScanAreaGrid(selected: .constant(.systemJunk), areas: [.apps, .largeOld])
                }
            }
            IgnoredList(module: module)
        }
        .animation(Motion.settle, value: store.selection)
    }
}

/// The found total split into one glass bar: each part is one card, coloured by its label.
/// Ticked space is solid; what stays is a pale tint of the same colour.
struct SpaceBreakdown: View {
    @Environment(ScanStore.self) private var store
    var module: ScanModule? = nil
    var open: (ScanCategory) -> Void

    var body: some View {
        let parts = (store.categories(.safe, module) + store.categories(.review, module)).map { c in
            (category: c, items: store.selectable(in: c))
        }
        let total = parts.map { store.bytes($0.items) }.reduce(0, +)
        VStack(alignment: .leading, spacing: Spacing.s + 2) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Text("Where the space is").font(Typography.cardTitle)
                Spacer(minLength: Spacing.s)
                Text("\(Formats.size(total)) found")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(FlowText.detail)
                    .contentTransition(.numericText(value: Double(total)))
            }
            GeometryReader { geo in
                let gap: CGFloat = 2, minW: CGFloat = 6
                let room = max(0, geo.size.width - gap * CGFloat(max(0, parts.count - 1)) - minW * CGFloat(parts.count))
                HStack(spacing: gap) {
                    ForEach(parts, id: \.category) { part in
                        let bytes = store.bytes(part.items)
                        BreakdownPart(category: part.category, bytes: bytes,
                                      ticked: store.bytes(part.items.filter(store.isSelected))) { open(part.category) }
                            .frame(width: minW + (total > 0 ? room * CGFloat(bytes) / CGFloat(total) : 0))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(.capsule)
            Text("Pale parts stay unless you tick them.")
                .font(Typography.cardDetail)
                .foregroundStyle(FlowText.faint)
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m + 2)
        .surface(.card)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Where the space is")
    }

}

private struct BreakdownPart: View {
    let category: ScanCategory
    let bytes: Int64
    let ticked: Int64
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            GeometryReader { geo in
                let tint = Palette.tier(category.tier)
                ZStack(alignment: .leading) {
                    Rectangle().fill(tint.opacity(hovered ? 0.5 : 0.32))
                    Rectangle().fill(tint)
                        .frame(width: bytes > 0 ? geo.size.width * CGFloat(ticked) / CGFloat(bytes) : 0)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("\(category.title) · \(Formats.size(bytes)) · \(category.tier.title)")
        .accessibilityLabel("\(category.title), \(Formats.size(bytes)), \(category.tier.title)")
        .accessibilityValue(ticked == 0 ? "Not ticked" : ticked == bytes ? "Ticked" : "Partly ticked")
    }
}

/// One label's cards under a section header.
private struct CategorySection: View {
    @Environment(ScanStore.self) private var store
    var module: ScanModule? = nil
    let tier: SafetyTier
    var open: (ScanCategory) -> Void

    var body: some View {
        let cards = store.categories(tier, module)
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s) {
                SectionHeader(tier.title, count: cards.count) {
                    Text(tier.sectionNote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(FlowText.faint)
                        .lineLimit(1)
                    Text(Formats.size(store.bytes(tier == .safe ? store.safe(module) : store.review(module))))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 232, maximum: 360), spacing: Spacing.m)], spacing: Spacing.m) {
                    ForEach(cards) { card in
                        CategoryCard(category: card) { open(card) }
                    }
                }
            }
        }
    }
}

/// One category: icon, name and a tick for all of it, a rolling size, a count, one sentence and
/// a way in. The card opens the detail; the tick only ticks.
struct CategoryCard: View {
    @Environment(ScanStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    let category: ScanCategory
    var open: () -> Void
    @State private var hovered = false

    var body: some View {
        let items = store.selectable(in: category)
        let bytes = store.bytes(items)
        let state = store.tickState(items)
        let tint = Palette.tier(category.tier)
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                SymbolBadge(symbol: category.group.symbol, accent: category.group.accent, size: 32)
                Text(category.title)
                    .font(Typography.cardTitle)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            // The tick sits by the size, so the name has the card's full width.
            let parts = Formats.sizeParts(bytes)
            HStack(alignment: .center, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(parts.value)
                        .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(bytes)))
                    Text(parts.unit)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(FlowText.detail)
                }
                Spacer(minLength: 0)
                TickBox(on: state, label: "Tick all of \(category.title)") {
                    store.setAll(items, selected: state != true)
                }
            }
            .animation(Motion.count, value: bytes)
            Text(Formats.count(items.count, "item"))
                .font(Typography.cardDetail)
                .foregroundStyle(FlowText.detail)
            Text(category.blurb)
                .font(Typography.cardDetail)
                .foregroundStyle(FlowText.detail)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
            Button(action: open) {
                HStack(spacing: Spacing.xs) {
                    Text("Review")
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(category.group.accent.text(dark: colorScheme == .dark))
            }
            .buttonStyle(.plain)
        }
        .padding(Spacing.m + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect(cornerRadius: Radius.card))
        .onTapGesture(perform: open)
        .glassEffect(.regular.tint(state != false ? tint.opacity(colorScheme == .dark ? 0.14 : 0.12) : nil).interactive(),
                     in: .rect(cornerRadius: Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(tint.opacity(state != false ? 0.55 : 0), lineWidth: 1.5)
        }
        .scaleEffect(hovered ? 1.01 : 1)
        .onHover { h in withAnimation(Motion.pop) { hovered = h } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(category.title), \(Formats.size(bytes)), \(category.tier.title)")
        .accessibilityAction(named: "Review", open)
    }
}

/// What the scan left alone, folded away with each reason.
private struct ProtectedSection: View {
    @Environment(ScanStore.self) private var store
    var module: ScanModule? = nil
    @State private var open = false
    @State private var showAll = false
    private let limit = 12

    var body: some View {
        let items = store.blocked(module).sorted { $0.size > $1.size }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s) {
                SectionHeader(SafetyTier.personal.title, count: items.count) {
                    Text(SafetyTier.personal.sectionNote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(FlowText.faint)
                    Text(Formats.size(store.bytes(items)))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                }
                VStack(spacing: 0) {
                    Button { withAnimation(Motion.settle) { open.toggle() } } label: {
                        HStack(spacing: Spacing.m) {
                            SymbolBadge(symbol: "lock.fill", accent: .init(hue: 0.60, saturation: 0.18), size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(Formats.count(items.count, "item")) left alone")
                                    .font(.system(size: 13, weight: .medium))
                                Text(groupsLine(items))
                                    .font(Typography.cardDetail)
                                    .foregroundStyle(FlowText.detail)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: Spacing.s)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(FlowText.faint)
                                .rotationEffect(.degrees(open ? 90 : 0))
                                .frame(width: 14)
                        }
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, Spacing.s)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                    if open {
                        let shown = showAll || items.count <= limit + 2 ? items : Array(items.prefix(limit))
                        Divider().opacity(0.5).padding(.horizontal, Spacing.m)
                        LazyVStack(spacing: Layout.rowGap) {
                            ForEach(shown) { DetailItemRow(item: $0, largest: items.first?.size.bytes ?? 1) }
                            if shown.count < items.count {
                                Button("Show All \(items.count)", systemImage: "chevron.down") { withAnimation(Motion.settle) { showAll = true } }
                                    .buttonStyle(.action(.tertiary, .small))
                                    .padding(.vertical, Spacing.xs)
                            }
                        }
                        .padding(.top, Spacing.xs)
                        .transition(.opacity)
                    }
                }
                .padding(Spacing.xs)
                .surface(.card)
            }
        }
    }

    private func groupsLine(_ items: [ScanItem]) -> String {
        var seen: [String] = []
        for item in items where !seen.contains(item.group.title) { seen.append(item.group.title) }
        let named = seen.prefix(3).joined(separator: ", ")
        return seen.count > 3 ? named + " and \(seen.count - 3) more" : named
    }
}

/// What only its own tool can remove, folded away: each with its command or place. Never
/// ticked and never part of a Clean; each has its own Run button that shows the command first.
private struct SelfCleanSection: View {
    @Environment(ScanStore.self) private var store
    var module: ScanModule? = nil
    @State private var open = AppSettings.args.contains("--self-clean-open")

    var body: some View {
        // In Smart Scan the Trash has its own card in the plan.
        let items = store.selfClean(module).filter { module != nil || !CareStore.checks(.trash) || $0.ruleID != "system.trash" }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s) {
                SectionHeader("Cleaned by their own tool", count: items.count) {
                    Text("One click each, after you confirm")
                        .font(.system(size: 11.5))
                        .foregroundStyle(FlowText.faint)
                        .lineLimit(1)
                    Text(Formats.size(store.bytes(items)))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                }
                VStack(spacing: 0) {
                    Button { withAnimation(Motion.settle) { open.toggle() } } label: {
                        HStack(spacing: Spacing.m) {
                            SymbolBadge(symbol: "terminal", accent: .init(hue: 0.60, saturation: 0.18), size: 30)
                            Text(ListFormatter.localizedString(byJoining: items.prefix(4).map(\.title)))
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: Spacing.s)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(FlowText.faint)
                                .rotationEffect(.degrees(open ? 90 : 0))
                                .frame(width: 14)
                        }
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, Spacing.s)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                    if open {
                        Divider().opacity(0.5).padding(.horizontal, Spacing.m)
                        LazyVStack(spacing: Layout.rowGap) {
                            ForEach(items) { SelfCleanRow(item: $0) }
                        }
                        .padding(.top, Spacing.xs)
                        .transition(.opacity)
                    }
                }
                .padding(Spacing.xs)
                .surface(.card)
            }
        }
    }
}

/// One thing its own tool cleans: what it is, the command or place, its size, and a button
/// that runs the command (or empties the Trash) after a confirmation.
private struct SelfCleanRow: View {
    @Environment(ScanStore.self) private var store
    @Environment(ToolActions.self) private var tools
    let item: ScanItem
    @State private var confirming = false

    var body: some View {
        HStack(spacing: Spacing.m) {
            OwnerBadge(item: item, size: 26)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(how)
                    .font(.system(size: 11.5, design: showsCommand ? .monospaced : .default))
                    .foregroundStyle(failed ? AnyShapeStyle(.red) : AnyShapeStyle(FlowText.detail))
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            Spacer(minLength: Spacing.s)
            SizeText(item.size.bytes, dimmed: true)
                .frame(width: SizeColumn.width, alignment: .trailing)
            action
                .frame(width: 92, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 1)
        .contextMenu {
            Button("Reveal in Finder", systemImage: "folder") { store.revealInFinder(item) }
            if let command = item.method.command, !isTrash {
                Button("Copy Command", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            }
        }
        .help(Formats.path(item.url.path))
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            if isTrash {
                Button("Empty Trash", role: .destructive) { tools.emptyTrash(for: item, store: store) }
            } else if let cleanup {
                Button("Run Command") { tools.run(cleanup, for: item, store: store) }
            }
            Button("Cancel", role: .cancel) { tools.forgetTrashListing() }
        } message: {
            Text(confirmMessage)
        }
    }

    @ViewBuilder private var action: some View {
        if tools.state(item.id) == .running {
            ProgressView().controlSize(.small)
                .accessibilityLabel("Running")
        } else if isTrash {
            Button("Empty…") {
                Task {
                    await tools.listTrash()
                    confirming = true
                }
            }
            .buttonStyle(.action(.secondary, .small))
            .help("Shows what is in the Trash and asks before anything is deleted")
        } else if cleanup != nil {
            Button("Run…") { confirming = true }
                .buttonStyle(.action(.secondary, .small))
                .help("Shows the exact command and asks before it runs")
        }
    }

    private var isTrash: Bool { item.ruleID == "system.trash" }
    private var cleanup: ToolCleanup? { ToolCleanup.forRule(item.ruleID) }
    private var failed: Bool { if case .failed = tools.state(item.id) { true } else { false } }
    private var showsCommand: Bool { tools.state(item.id) == nil && !isTrash && item.method.command?.contains(" ") == true }

    private var how: String {
        switch tools.state(item.id) {
        case .running: return isTrash ? "Emptying the Trash" : "Running \(cleanup?.display ?? "")"
        case .done(let text), .failed(let text): return text
        case nil: break
        }
        guard let command = item.method.command else { return Formats.path(item.url.path) }
        if isTrash { return "Everything in the Trash, deleted for good" }
        return cleanup?.display ?? command
    }

    private var confirmTitle: String {
        if isTrash {
            guard let listing = tools.trash, listing.readable else { return "Macnolia cannot look inside the Trash" }
            let count = listing.entries.count
            return count == 0 ? "The Trash is already empty"
                : "Delete \(count) \(count == 1 ? "item" : "items") in the Trash for good?"
        }
        return "Run \(cleanup?.display ?? "")?"
    }

    private var confirmMessage: String {
        if isTrash {
            guard let listing = tools.trash, listing.readable else {
                return "Turn on Full Disk Access for Macnolia in System Settings, or empty the Trash in Finder."
            }
            if listing.entries.isEmpty { return "There is nothing to delete." }
            let names = ListFormatter.localizedString(byJoining: listing.entries.prefix(3).map(\.name))
            let more = listing.entries.count > 3 ? " and \(listing.entries.count - 3) more" : ""
            return "\(Formats.size(listing.bytes)): \(names)\(more). This cannot be undone, and Put Back will not work afterwards."
        }
        return (cleanup?.cost ?? "") + " Macnolia runs exactly this command and nothing else."
    }
}

// MARK: - Category detail

/// Every item in one category, each one explained: what it is, how it comes back, when it was
/// last changed and how big it is.
struct ScanCategoryDetail: View {
    @Environment(ScanStore.self) private var store
    let category: ScanCategory
    /// The screen the back button returns to.
    var backTitle = "Smart Scan"
    var back: () -> Void
    @State private var sort: ItemSort = .size
    @State private var search = ""

    enum ItemSort: String, CaseIterable { case size = "Size", name = "Name", changed = "Changed" }

    /// What the list shows: the search applied, then the sort, with locked items always last.
    private func shown(_ all: [ScanItem]) -> [ScanItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let hits = q.isEmpty ? all : all.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.url.path.localizedCaseInsensitiveContains(q)
        }
        func order(_ a: ScanItem, _ b: ScanItem) -> Bool {
            switch sort {
            case .size: a.size > b.size
            case .name: a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .changed: (a.lastUsed ?? .distantFuture) < (b.lastUsed ?? .distantFuture)
            }
        }
        return hits.filter(\.isSelectable).sorted(by: order) + hits.filter { !$0.isSelectable }.sorted(by: order)
    }

    var body: some View {
        let all = store.items(in: category)
        let items = shown(all)
        let selectable = all.filter(\.isSelectable)
        let ticked = selectable.filter(store.isSelected)
        VStack(alignment: .leading, spacing: Spacing.l) {
            Button(backTitle, systemImage: "chevron.left", action: back)
                .buttonStyle(.action(.secondary, .regular))
                .keyboardShortcut("[", modifiers: .command)
                .help("Back to all of Smart Scan (⌘[)")
            header(bytes: store.bytes(selectable), count: selectable.count)
            VStack(alignment: .leading, spacing: Spacing.s) {
                if all.count > 1 {
                    HStack(spacing: Spacing.m) {
                        SegmentedControl("Sort", selection: $sort, segments: ItemSort.allCases.map { Segment($0, $0.rawValue) },
                                         size: .small)
                        Spacer(minLength: Spacing.s)
                        TextField("Search", text: $search)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(maxWidth: 200)
                    }
                }
                // The count matches the header's: what can be ticked. Locked rows are counted apart.
                SectionHeader("Items", count: selectable.count) {
                    let locked = all.count - selectable.count
                    Text("\(ticked.count) of \(selectable.count) ticked · \(Formats.size(store.bytes(ticked)))"
                         + (locked > 0 ? " · \(locked) locked" : ""))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(FlowText.faint)
                    let allOn = !selectable.isEmpty && ticked.count == selectable.count
                    Button(allOn ? "Untick All" : "Tick All") { store.setAll(selectable, selected: !allOn) }
                        .buttonStyle(.action(.tertiary, .small))
                        .disabled(selectable.isEmpty)
                }
                if items.isEmpty {
                    Text("Nothing matches “\(search)”")
                        .font(Typography.cardDetail)
                        .foregroundStyle(FlowText.detail)
                        .padding(Spacing.m)
                } else {
                    LazyVStack(spacing: Layout.rowGap) {
                        ForEach(items) { DetailItemRow(item: $0, largest: all.map(\.size.bytes).max() ?? 1) }
                    }
                    .padding(Spacing.xs)
                    .surface(.card)
                }
            }
        }
        .animation(Motion.settle, value: store.selection)
    }

    private func header(bytes: Int64, count: Int) -> some View {
        HStack(alignment: .center, spacing: Spacing.l) {
            SymbolBadge(symbol: category.group.symbol, accent: category.group.accent, size: 48)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(spacing: Spacing.s) {
                    Text(category.title).font(Typography.screenTitle)
                    TierBadge(tier: category.tier)
                }
                Text(category.blurb)
                    .font(.system(size: 13))
                    .foregroundStyle(FlowText.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.m)
            VStack(alignment: .trailing, spacing: 2) {
                let parts = Formats.sizeParts(bytes)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(parts.value)
                        .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(bytes)))
                    Text(parts.unit)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(FlowText.detail)
                }
                Text(Formats.count(count, "item"))
                    .font(Typography.cardDetail)
                    .foregroundStyle(FlowText.detail)
            }
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The standard explained row: tick, icon, name and label, one sentence on what it is, how it
/// comes back, when it last changed, and its size over a thin bar.
struct DetailItemRow: View {
    @Environment(ScanStore.self) private var store
    let item: ScanItem
    /// The largest size in the list, for the bar under the size.
    let largest: Int64
    @State private var hovered = false

    @ViewBuilder private var comesBack: some View {
        if !item.recreates.isEmpty {
            Label("Comes back: \(firstSentence(item.recreates))", systemImage: "arrow.clockwise")
        }
    }

    @ViewBuilder private var changed: some View {
        if let date = item.lastUsed {
            Label("Changed \(Formats.relative(date))", systemImage: "clock")
                .help(Formats.absolute(date))
                .lineLimit(1)
        }
    }

    var body: some View {
        let focused = store.focused == item.id
        let selected = store.isSelected(item)
        HStack(spacing: Spacing.m) {
            tick
            OwnerBadge(item: item, size: 26)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Spacing.s) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    TierBadge(tier: item.isSelectable ? item.tier : .personal)
                }
                if let blocked = item.blocked {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").foregroundStyle(Palette.tier(.review))
                        Text(blocked.label).foregroundStyle(FlowText.detail)
                    }
                    .font(Typography.cardDetail)
                    .lineLimit(1)
                } else {
                    Text(firstSentence(item.why).isEmpty ? item.detail : firstSentence(item.why))
                        .font(Typography.cardDetail)
                        .foregroundStyle(FlowText.detail)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Side by side when they fit; otherwise each on its own line, whole.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Spacing.m) { comesBack.lineLimit(1); changed }
                    VStack(alignment: .leading, spacing: 2) {
                        changed
                        comesBack.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(FlowText.faint)
                .labelStyle(SmallIconLabel())
            }
            Spacer(minLength: Spacing.s)
            QuitAndIncludeButton(item: item)
            VStack(alignment: .trailing, spacing: 6) {
                SizeText(item.size.bytes, dimmed: !item.isSelectable)
                Capsule().fill(Color.primary.opacity(0.08))
                    .frame(width: 60, height: 3)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Palette.tier(item.isSelectable ? item.tier : .personal))
                            .frame(width: max(3, 60 * CGFloat(item.size.bytes) / CGFloat(max(largest, 1))), height: 3)
                    }
            }
            .frame(width: SizeColumn.width, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 1)
        .surface(.row, selected: focused || selected, hovered: hovered)
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .onTapGesture { store.focused = focused ? nil : item.id }
        .contextMenu {
            Button("Reveal in Finder", systemImage: "folder") { store.revealInFinder(item) }
            Button("Copy Path", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
            Divider()
            Button("Ignore", systemImage: "eye.slash") { store.ignore(item) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .help(Formats.path(item.url.path))
    }

    @ViewBuilder private var tick: some View {
        if item.isSelectable {
            TickBox(on: store.isSelected(item), label: "Include \(item.title)") { store.toggle(item) }
        } else {
            Image(systemName: "lock")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FlowText.faint)
                .frame(width: 17)
                .accessibilityLabel("Left alone")
        }
    }

    private func firstSentence(_ text: String) -> String {
        text.split(separator: ".", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

private struct SmallIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 9, weight: .semibold))
            configuration.title
        }
    }
}
