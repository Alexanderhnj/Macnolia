import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// Every list lines its sizes up in one column.
enum SizeColumn {
    static let width: CGFloat = 84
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
