import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

// MARK: - Areas

/// Smart Scan's results, split into the places they come from. The first two hold what the scan
/// found; the other three point to the screens that look after apps, big files and memory.
enum ScanArea: String, CaseIterable, Identifiable {
    case systemJunk, developerAI, apps, largeOld, memory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemJunk: "System Junk"
        case .developerAI: "Developer & AI"
        case .apps: "Apps"
        case .largeOld: "Large & Old Files"
        case .memory: "Memory"
        }
    }

    var symbol: String {
        switch self {
        case .systemJunk: AppModule.systemJunk.symbol
        case .developerAI: "hammer"
        case .apps: "app.badge"
        case .largeOld: AppModule.oldLargeFiles.symbol
        case .memory: "memorychip"
        }
    }

    var accent: AccentHue {
        switch self {
        case .systemJunk: .systemJunk
        case .developerAI: .developer
        case .apps: .uninstaller
        case .largeOld: .largeFiles
        case .memory: .performance
        }
    }

    /// The scan module whose findings this area lists, when it lists any.
    var scanModule: ScanModule? {
        switch self {
        case .systemJunk: .systemJunk
        case .developerAI: .developerAI
        default: nil
        }
    }
}

/// The five area cards. Tapping a scan area shows its list below; the others open their screen.
struct ScanAreaGrid: View {
    @Environment(ScanStore.self) private var store
    @Environment(AppsStore.self) private var apps
    @Environment(OldLargeStore.self) private var oldLarge
    @Environment(FreeMemoryStore.self) private var freeMemory
    @Environment(DevStore.self) private var dev
    @Environment(AppModel.self) private var app
    @Binding var selected: ScanArea
    var areas: [ScanArea] = ScanArea.allCases
    @State private var memory: MemoryStats?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 232, maximum: 360), spacing: Spacing.m)], spacing: Spacing.m) {
            ForEach(areas) { area in
                ScanAreaCard(area: area, figure: figure(area), selected: area == selected) { open(area) }
            }
        }
        .task {
            // A cheap kernel counter, read once for the Memory card.
            memory = SystemSampler.memory()
        }
    }

    private func open(_ area: ScanArea) {
        switch area {
        case .systemJunk, .developerAI:
            withAnimation(Motion.settle) { selected = area }
        case .apps:
            app.selection = apps.available.isEmpty ? .uninstaller : .updater
        case .largeOld:
            app.selection = .oldLargeFiles
        case .memory:
            freeMemory.open(projectRoots: dev.roots.projectRoots)
        }
    }

    private func figure(_ area: ScanArea) -> ScanAreaCard.Figure {
        switch area {
        case .systemJunk, .developerAI:
            let m = area.scanModule
            let safe = store.safe(m).map(\.size.bytes).reduce(0, +)
            let review = store.review(m).map(\.size.bytes).reduce(0, +)
            let count = store.visible(m).count
            return .init(bytes: safe + review, line: count == 0 ? "Nothing found" : Formats.count(count, "item"),
                         safe: safe, review: review, action: "Review")
        case .apps:
            let updates = apps.available.count
            let leftovers = apps.leftovers.count
            if apps.phase == .done || !apps.leftovers.isEmpty {
                let bytes = apps.leftovers.map(\.size).reduce(0, +)
                return .init(bytes: bytes > 0 ? bytes : nil,
                             line: "\(Formats.count(updates, "update")) · \(Formats.count(leftovers, "leftover set"))",
                             action: updates > 0 ? "Open Updater" : "Open Uninstaller")
            }
            return .init(line: "Leftovers of removed apps, and updates", action: "Open Uninstaller")
        case .largeOld:
            let files = oldLarge.result.files
            if !files.isEmpty {
                return .init(bytes: files.map(\.size).reduce(0, +), line: "\(Formats.count(files.count, "file")) · never ticked for you",
                             action: "Open")
            }
            return .init(line: "Big files you have not opened in a while. Never ticked for you.", action: "Open")
        case .memory:
            if let m = memory {
                return .init(bytes: m.used, line: "in use of \(Formats.size(m.total))", action: "Free Up Memory",
                             unitNote: "memory")
            }
            return .init(line: "Idle simulators, dev processes and heavy apps", action: "Free Up Memory")
        }
    }
}

/// One area: its icon, a rolling size, a count, the Safe and Your call split, and what tapping does.
/// The whole card is the button, so nothing glass sits on its glass.
struct ScanAreaCard: View {
    struct Figure {
        var bytes: Int64?
        var line: String
        var safe: Int64 = 0
        var review: Int64 = 0
        var action: String
        var unitNote: String?
    }

    let area: ScanArea
    let figure: Figure
    var selected: Bool
    var action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    SymbolBadge(symbol: area.symbol, accent: area.accent, size: 32)
                    Text(area.title)
                        .font(Typography.cardTitle)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if area.scanModule == nil {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(FlowText.faint)
                    }
                }
                Group {
                    if let bytes = figure.bytes {
                        let parts = figure.unitNote == nil ? Formats.sizePartsOrClean(bytes) : Formats.sizeParts(bytes)
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(parts.value)
                                .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                                .contentTransition(.numericText(value: Double(bytes)))
                            Text(parts.unit)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundStyle(FlowText.detail)
                        }
                    } else {
                        Text("Not checked yet")
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(FlowText.detail)
                            .frame(height: 31, alignment: .bottom)
                    }
                }
                .animation(Motion.count, value: figure.bytes)
                Text(figure.line)
                    .font(Typography.cardDetail)
                    .foregroundStyle(FlowText.detail)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
                split
                HStack(spacing: Spacing.xs) {
                    Text(figure.action)
                    Image(systemName: area.scanModule == nil ? "arrow.right" : (selected ? "chevron.down" : "chevron.right"))
                        .font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(area.accent.text(dark: colorScheme == .dark))
            }
            .padding(Spacing.m + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect(cornerRadius: Radius.card))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(selected ? area.accent.color.opacity(colorScheme == .dark ? 0.22 : 0.16) : nil).interactive(),
                     in: .rect(cornerRadius: Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(area.accent.color.opacity(selected ? 0.65 : 0), lineWidth: 1.5)
        }
        .scaleEffect(hovered ? 1.01 : 1)
        .onHover { h in withAnimation(Motion.pop) { hovered = h } }
        .accessibilityElement(children: .combine)
        .accessibilityHint(figure.action)
    }

    /// Safe and Your call as one thin bar, with both figures under it. Pointer areas show
    /// their kind of content instead, since nothing there is ticked for you.
    @ViewBuilder private var split: some View {
        let total = figure.safe + figure.review
        if area.scanModule != nil {
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geo in
                    let w = geo.size.width
                    let safeW = total > 0 ? max(figure.safe > 0 ? 3 : 0, w * CGFloat(figure.safe) / CGFloat(total)) : 0
                    HStack(spacing: total > 0 && figure.safe > 0 && figure.review > 0 ? 2 : 0) {
                        Capsule().fill(Palette.tier(.safe)).frame(width: safeW)
                        Capsule().fill(total > 0 ? Palette.tier(.review) : Color.primary.opacity(0.12))
                    }
                }
                .frame(height: 5)
                HStack(spacing: Spacing.s) {
                    legend(.safe, figure.safe)
                    legend(.review, figure.review)
                }
            }
        } else {
            Color.clear.frame(height: 5 + 4 + 14)
        }
    }

    private func legend(_ tier: SafetyTier, _ bytes: Int64) -> some View {
        HStack(spacing: 4) {
            Circle().fill(Palette.tier(tier)).frame(width: 6, height: 6)
            Text("\(tier.title) \(Formats.size(bytes))")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(FlowText.detail)
                .lineLimit(1)
        }
    }
}

// MARK: - Grouped file list

/// What a clean would take, grouped by area and then by app: one card per group with a tick for
/// the whole group, its total, and rows that line up in one size column.
struct GroupedResultsList: View {
    @Environment(ScanStore.self) private var store
    let module: ScanModule?

    private var groups: [(group: RuleGroup, items: [ScanItem])] {
        let shown = store.visible(module)
        return Dictionary(grouping: shown, by: \.group)
            .map { ($0.key, $0.value.sorted { ($0.isSelectable ? 0 : 1, -$0.size.bytes) < ($1.isSelectable ? 0 : 1, -$1.size.bytes) }) }
            .sorted { $0.items.map(\.size).sum() > $1.items.map(\.size).sum() }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Layout.gutter) {
            ForEach(groups, id: \.group) { g in
                ResultGroupCard(group: g.group, items: g.items)
            }
            IgnoredList(module: module)
        }
    }
}

struct ResultGroupCard: View {
    @Environment(ScanStore.self) private var store
    let group: RuleGroup
    let items: [ScanItem]
    @State private var open = true
    @State private var showAll = false
    private let limit = 8

    var body: some View {
        let shown = showAll || items.count <= limit + 2 ? items : Array(items.prefix(limit))
        VStack(spacing: 0) {
            header
            if open {
                Divider().opacity(0.5).padding(.horizontal, Spacing.m)
                LazyVStack(spacing: Layout.rowGap) {
                    ForEach(shown) { ResultLine(item: $0) }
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

    private var header: some View {
        let selectable = items.filter(\.isSelectable)
        let on = selectable.filter(store.isSelected).count
        let safe = items.filter { $0.tier == .safe && $0.isSelectable }.count
        let review = items.filter { $0.tier == .review && $0.isSelectable }.count
        let locked = items.count - selectable.count
        return HStack(spacing: Spacing.m) {
            GroupTick(state: selectable.isEmpty ? nil : on == 0 ? false : on == selectable.count ? true : nil,
                      enabled: !selectable.isEmpty) {
                store.setAll(selectable, selected: on < selectable.count)
            }
            .accessibilityLabel("Include all of \(group.title)")
            SymbolBadge(symbol: group.symbol, accent: group.accent, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.title).font(Typography.cardTitle).lineLimit(1)
                Text([safe > 0 ? "\(safe) Safe" : nil, review > 0 ? "\(review) Your call" : nil,
                      locked > 0 ? "\(locked) not available" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(Typography.cardDetail)
                    .foregroundStyle(FlowText.detail)
                    .lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            Text(Formats.size(items.map(\.size.bytes).reduce(0, +)))
                .font(Typography.size)
                .frame(width: SizeColumn.width, alignment: .trailing)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(FlowText.faint)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: 14)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 2)
        .contentShape(.rect)
        .onTapGesture { withAnimation(Motion.settle) { open.toggle() } }
        .accessibilityAddTraits(.isHeader)
    }
}

enum SizeColumn {
    static let width: CGFloat = 84
}

/// A tick for a whole group: on, off, or mixed (nil) when some of it is ticked.
struct GroupTick: View {
    var state: Bool?
    var enabled: Bool
    var action: () -> Void

    var body: some View {
        if enabled {
            TickBox(on: state, label: "Include the whole group", toggle: action)
        } else {
            Image(systemName: "lock")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FlowText.faint)
                .frame(width: 16)
        }
    }
}

/// One file or folder: tick, real icon, name, a short reason, its tier, and the size.
struct ResultLine: View {
    @Environment(ScanStore.self) private var store
    let item: ScanItem
    @State private var hovered = false

    var body: some View {
        let focused = store.focused == item.id
        HStack(spacing: Spacing.m) {
            tick
            OwnerBadge(item: item, size: 26)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if let blocked = item.blocked {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").foregroundStyle(Palette.tier(.review))
                        Text(blocked.label).foregroundStyle(FlowText.detail)
                    }
                    .font(Typography.cardDetail)
                    .lineLimit(1)
                } else {
                    Text(reason)
                        .font(Typography.cardDetail)
                        .foregroundStyle(FlowText.detail)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Spacing.s)
            QuitAndIncludeButton(item: item)
            TierBadge(tier: item.tier)
                .opacity(item.isSelectable ? 1 : 0.6)
            SizeText(item.size.bytes, dimmed: !item.isSelectable)
                .frame(width: SizeColumn.width, alignment: .trailing)
            Color.clear.frame(width: 14)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .surface(.row, selected: focused, hovered: hovered)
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

    /// The first sentence of why the rule exists, so every row reads as a reason, not a path.
    private var reason: String {
        let first = item.why.split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        if first.isEmpty { return item.detail }
        return item.memberCount > 1 ? "\(Formats.count(item.memberCount, "item")) · \(first)" : first
    }

    @ViewBuilder private var tick: some View {
        if item.isSelectable {
            TickBox(on: store.isSelected(item), label: "Include \(item.title)") { store.toggle(item) }
        } else {
            Image(systemName: "lock")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FlowText.faint)
                .frame(width: 16)
                .accessibilityLabel("Not available")
        }
    }
}

/// What the user chose to hide, folded away at the end.
struct IgnoredList: View {
    @Environment(ScanStore.self) private var store
    let module: ScanModule?
    @State private var open = false

    var body: some View {
        let ignored = store.ignoredItems(module)
        if !ignored.isEmpty {
            DisclosureGroup(isExpanded: $open) {
                VStack(spacing: 0) {
                    ForEach(ignored) { item in
                        HStack {
                            Text(item.title).font(Typography.cardDetail)
                            Spacer()
                            Text(Formats.size(item.size.bytes)).font(Typography.cardDetail).foregroundStyle(FlowText.detail)
                            Button("Show Again") { store.unignore(item) }
                                .buttonStyle(.action(.tertiary, .small))
                        }
                        .padding(.vertical, Spacing.xs)
                    }
                }
                .padding(.top, Spacing.s)
            } label: {
                SectionHeader("Ignored", count: ignored.count)
            }
            .padding(.horizontal, Spacing.xs)
        }
    }
}
