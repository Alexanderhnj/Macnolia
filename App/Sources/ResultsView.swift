import CleanerCore
import DesignSystem
import SwiftUI

/// Results split into "Safe to clean" (ticked) and "Your call" (never ticked),
/// then what is blocked right now and what the user chose to ignore.
struct TierResultsList: View {
    @Environment(ScanStore.self) private var store
    let module: ScanModule?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.xl) {
            ItemSection(title: "Safe to clean", symbol: Palette.tierSymbol(.safe), tint: Palette.tier(.safe),
                        note: "Rebuilds on its own", items: store.safe(module), canToggleAll: true, showTier: false)
            ItemSection(title: "Your call", symbol: Palette.tierSymbol(.review), tint: Palette.tier(.review),
                        note: "Costs a download or rebuild. Never ticked for you.",
                        items: store.review(module), canToggleAll: true, showTier: false)
            BlockedAndIgnored(module: module)
        }
    }
}

/// Developer & AI: one card per tool, with the tool's own icon.
struct ToolResultsList: View {
    @Environment(ScanStore.self) private var store
    let module: ScanModule

    private var tools: [(owner: String, items: [ScanItem])] {
        let selectable = store.visible(module).filter(\.isSelectable)
        let grouped = Dictionary(grouping: selectable, by: \.owner)
        return grouped.map { ($0.key, $0.value.sorted { $0.size > $1.size }) }
            .sorted { $0.items.map(\.size).sum() > $1.items.map(\.size).sum() }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.xl) {
            ForEach(tools, id: \.owner) { tool in
                ItemSection(title: tool.owner, ownerItem: tool.items.first, note: nil, items: tool.items, canToggleAll: true)
            }
            BlockedAndIgnored(module: module)
        }
    }
}

private struct BlockedAndIgnored: View {
    @Environment(ScanStore.self) private var store
    let module: ScanModule?
    @State private var showIgnored = false

    var body: some View {
        let blocked = store.blocked(module)
        if !blocked.isEmpty {
            ItemSection(title: "Not available right now", symbol: "lock", tint: .secondary,
                        note: "Waiting on a condition. Each row says which.",
                        items: blocked, canToggleAll: false, collapsedLimit: 12)
        }
        let ignored = store.ignoredItems(module)
        if !ignored.isEmpty {
            DisclosureGroup(isExpanded: $showIgnored) {
                VStack(spacing: 0) {
                    ForEach(ignored) { item in
                        HStack {
                            Text(item.title).font(Typography.cardDetail)
                            Spacer()
                            Text(item.size.formatted).font(Typography.cardDetail).foregroundStyle(Palette.secondaryText)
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

/// A titled card of rows with a total and an optional "tick all".
struct ItemSection: View {
    @Environment(ScanStore.self) private var store
    var title: String
    var symbol: String? = nil
    var tint: Color = .primary
    var ownerItem: ScanItem? = nil
    var note: String?
    var items: [ScanItem]
    var canToggleAll: Bool
    var collapsedLimit: Int? = nil
    /// Off when the section itself is a tier, so the row does not repeat it.
    var showTier = true
    @State private var expanded = false

    var body: some View {
        if !items.isEmpty {
            let shown = collapsedLimit.map { !expanded && items.count > $0 + 2 ? Array(items.prefix($0)) : items } ?? items
            VStack(alignment: .leading, spacing: Spacing.s) {
                header
                LazyVStack(spacing: Layout.rowGap) {
                    ForEach(shown) { item in
                        ResultRow(item: item, showTier: showTier)
                    }
                    if shown.count < items.count {
                        Button("Show All \(items.count)", systemImage: "chevron.down") { expanded = true }
                            .buttonStyle(.action(.tertiary, .small))
                            .padding(.vertical, Spacing.xs)
                    }
                }
                .solidCard(padding: Spacing.xs)
            }
        }
    }

    private var header: some View {
        HStack(spacing: Spacing.s) {
            if let ownerItem {
                OwnerBadge(item: ownerItem, size: 26)
                Text(title).font(Typography.cardTitle)
            } else if let symbol {
                Label(title, systemImage: symbol)
                    .font(Typography.sectionTitle)
                    .foregroundStyle(tint)
            }
            if let note {
                Text(note)
                    .font(Typography.cardDetail)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer()
            if canToggleAll {
                let selectable = items.filter(\.isSelectable)
                let allOn = !selectable.isEmpty && selectable.allSatisfy(store.isSelected)
                Button(allOn ? "Untick All" : "Tick All") { store.setAll(selectable, selected: !allOn) }
                    .buttonStyle(.action(.tertiary, .small))
            }
            Text(items.map(\.size).sum().formatted)
                .font(Typography.size)
                .foregroundStyle(Palette.secondaryText)
        }
        .padding(.horizontal, Spacing.xs)
    }
}

struct ResultRow: View {
    @Environment(ScanStore.self) private var store
    let item: ScanItem
    var showTier = true

    var body: some View {
        let focused = store.focused == item.id
        HStack(spacing: Spacing.m) {
            checkbox
            OwnerBadge(item: item, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(Typography.cardTitle)
                    .lineLimit(1)
                if let blocked = item.blocked {
                    Label(blocked.label, systemImage: "lock.fill")
                        .font(Typography.cardDetail)
                        .foregroundStyle(Palette.tier(.review))
                        .lineLimit(1)
                } else {
                    Text(item.detail)
                        .font(Typography.cardDetail)
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if !item.why.isEmpty {
                    // Why it carries its label, in one line.
                    Text(item.why)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryText.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: Spacing.m)
            QuitAndIncludeButton(item: item)
            if showTier { TierBadge(tier: item.tier).help(item.why) }
            SizeText(item.size.bytes, dimmed: !item.isSelectable)
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 2)
        .rowSurface(selected: focused)
        .contentShape(.rect)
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
        .help(item.url.path)
    }

    @ViewBuilder private var checkbox: some View {
        if item.isSelectable {
            Toggle(isOn: Binding(get: { store.isSelected(item) }, set: { _ in store.toggle(item) })) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel("Include \(item.title)")
        } else {
            Image(systemName: "lock")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.tertiaryText)
                .frame(width: 16)
                .accessibilityLabel("Not available")
        }
    }
}

struct TierBadge: View {
    var tier: SafetyTier

    var body: some View {
        Badge(tier.title, symbol: Palette.tierSymbol(tier), tint: Palette.tier(tier))
            .help(tier.explanation)
    }
}

/// One line under a module's controls saying what label everything in the list carries, and why.
struct SafetyNote: View {
    var tier: SafetyTier
    var reason: String

    var body: some View {
        HStack(spacing: Spacing.s) {
            TierBadge(tier: tier)
            Text(reason)
                .font(Typography.cardDetail)
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The owner's app icon when it is installed, otherwise the group's symbol.
struct OwnerBadge: View {
    let item: ScanItem
    var size: CGFloat

    var body: some View {
        if let image = OwnerIcon.image(for: item.ownerBundleID) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size + 4, height: size + 4)
                .accessibilityHidden(true)
        } else {
            SymbolBadge(symbol: item.group.symbol, accent: item.group.accent, size: size)
        }
    }
}

extension RuleGroup {
    var accent: AccentHue {
        switch self {
        case .appCaches, .removedAppCaches, .updaters: .systemJunk
        case .logs, .leftovers: .performance
        case .trash: .uninstaller
        case .xcode, .simulators: .developer
        case .packageCaches, .toolchains, .homebrew: .spaceMap
        case .containers: .performance
        case .aiApps, .aiModels: .smartScan
        case .browserAutomation: .updater
        case .projectBuilds, .worktrees: .largeFiles
        }
    }
}

/// The review panel for one item: what it is, why it is suggested, what brings it back.
struct ItemInspector: View {
    @Environment(ScanStore.self) private var store
    let item: ScanItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                HStack(alignment: .top, spacing: Spacing.m) {
                    OwnerBadge(item: item, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(Typography.cardTitle).fixedSize(horizontal: false, vertical: true)
                        Text(item.owner).font(Typography.cardDetail).foregroundStyle(Palette.secondaryText)
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(item.size.formatted)
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    TierBadge(tier: item.tier)
                }
                if item.memberCount > 1 {
                    Text("\(item.memberCount) items together").font(Typography.cardDetail).foregroundStyle(Palette.secondaryText)
                }
                if let blocked = item.blocked {
                    Fact(title: "Not available right now", text: blocked.label + (blocked.detail.map { ". \($0)" } ?? ""),
                         symbol: "lock.fill", tint: Palette.tier(.review))
                }
                Fact(title: "Why it is suggested", text: item.why, symbol: "questionmark.circle")
                Fact(title: "What brings it back", text: item.recreates, symbol: "arrow.clockwise")
                Fact(title: "Tier", text: item.tier.explanation, symbol: Palette.tierSymbol(item.tier))
                if let git = item.gitState {
                    Fact(title: "Git", text: git, symbol: "arrow.triangle.branch")
                }
                Fact(title: "Last changed", text: item.lastUsed.map { Formats.relative($0) } ?? "Unknown",
                     symbol: "clock")
                    .help(item.lastUsed.map(Formats.absolute) ?? "")
                Fact(title: "In phase 3 it would be", text: item.method.label, symbol: "hammer")
                if item.partiallyUnreadable {
                    Fact(title: "Partly unreadable", text: "Some folders inside could not be read, so the real size may be larger.",
                         symbol: "exclamationmark.triangle")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Location").font(Typography.sectionTitle).foregroundStyle(Palette.secondaryText)
                    Text(item.url.path)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(Spacing.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .surface(.inset)
                }
                Text("Rule \(item.ruleID)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.secondaryText)

                VStack(spacing: Spacing.s) {
                    if item.isSelectable {
                        Toggle("Include in clean", isOn: Binding(get: { store.isSelected(item) }, set: { _ in store.toggle(item) }))
                            .toggleStyle(.switch)
                    }
                    HStack(spacing: Spacing.m) {
                        Button("Reveal in Finder", systemImage: "folder") { store.revealInFinder(item) }
                        Button("Ignore", systemImage: "eye.slash") { store.ignore(item) }
                    }
                    .buttonStyle(.action(.secondary, .regular))
                }
            }
            .padding(Spacing.l)
        }
    }
}

private struct Fact: View {
    var title: String
    var text: String
    var symbol: String
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typography.sectionTitle).foregroundStyle(Palette.secondaryText)
                Text(text).font(Typography.cardDetail).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
