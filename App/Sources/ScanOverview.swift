import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

// MARK: - Categories

/// One row of the list: one rule group's items that carry one label.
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
        case (.toolchains, .safe): "Build files"
        case (.leftovers, _): "Temporary files"
        default: group.title
        }
    }

    var blurb: String {
        switch (group, tier) {
        case (.simulators, .safe): "Caches and unavailable simulators Xcode rebuilds by itself."
        case (.simulators, _): "Devices and runtimes Xcode can download again."
        case (.toolchains, .safe): "What build tools made and marked as fine to make again."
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
        case .leftovers: "Files apps left in the temporary folder and forgot."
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

// MARK: - List

/// Everything a scan found, as one list: each group is one line with a tick, what it is and its
/// size, and opens in place to its items. Safe first, then what waits for your OK, then the
/// other parts of the clean, what only its own tool can remove, and what was left alone.
struct FoundList: View {
    @Environment(ScanStore.self) private var store
    @Environment(CareStore.self) private var care
    /// One part of the scan (Dev's Caches & Toolchains), or nil for everything.
    var module: ScanModule? = nil
    var search = ""
    @State private var open: Set<ScanCategory> = {
        // Screenshot helper: --open-category=safe.xcode opens a group.
        Set(AppSettings.args.filter { $0.hasPrefix("--open-category=") }
            .compactMap { ScanCategory(id: String($0.dropFirst("--open-category=".count))) })
    }()

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: Spacing.xl) {
            if query.isEmpty {
                tier(.safe, title: "Rebuilds itself", note: "Ticked for you")
                tier(.review, title: "Only with your OK", note: "Comes back with a download or a rebuild")
                if module == nil { CarePartsSection() }
                SelfCleanSection(module: module)
                ProtectedSection(module: module)
                IgnoredList(module: module)
            } else {
                hits(query)
            }
        }
        .animation(Motion.settle, value: store.selection)
    }

    @ViewBuilder private func tier(_ tier: SafetyTier, title: String, note: String) -> some View {
        let groups = store.categories(tier, module)
        if !groups.isEmpty {
            let all = tier == .safe ? store.safe(module) : store.review(module)
            let largest = groups.first.map { store.bytes(store.selectable(in: $0)) } ?? 1
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text(title).font(Typography.cardTitle)
                    Text(note).font(.system(size: 12)).foregroundStyle(FlowText.faint).lineLimit(1)
                    Spacer(minLength: Spacing.s)
                    Text(Formats.size(store.bytes(all)))
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                }
                .padding(.horizontal, Spacing.xs)
                VStack(spacing: Layout.rowGap) {
                    ForEach(groups) { group in
                        CategoryRow(category: group, largest: largest, open: open.contains(group)) {
                            withAnimation(Motion.settle) { if open.contains(group) { open.remove(group) } else { open.insert(group) } }
                        }
                    }
                }
                .padding(Spacing.xs)
                .surface(.card)
            }
        }
    }

    @ViewBuilder private func hits(_ query: String) -> some View {
        let found = store.visible(module)
            .filter { $0.title.localizedCaseInsensitiveContains(query) || $0.owner.localizedCaseInsensitiveContains(query) || $0.url.path.localizedCaseInsensitiveContains(query) }
            .sorted { ($0.isSelectable ? 1 : 0, $0.size) > ($1.isSelectable ? 1 : 0, $1.size) }
        if found.isEmpty {
            Text("Nothing matches “\(query)”")
                .font(Typography.heroSubtitle)
                .foregroundStyle(FlowText.detail)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.xxl)
        } else {
            LazyVStack(spacing: Layout.rowGap) {
                ForEach(found.prefix(200)) { DetailItemRow(item: $0, largest: found.map(\.size.bytes).max() ?? 1) }
            }
            .padding(Spacing.xs)
            .surface(.card)
        }
    }
}

/// One group: a tick for all of it, what it is, its size with a bar, and its items when open.
private struct CategoryRow: View {
    @Environment(ScanStore.self) private var store
    let category: ScanCategory
    let largest: Int64
    let open: Bool
    var toggle: () -> Void
    @State private var hovered = false
    @State private var showAll = false
    private let limit = 10

    var body: some View {
        let items = store.selectable(in: category)
        let bytes = store.bytes(items)
        let state = store.tickState(items)
        VStack(spacing: 0) {
            HStack(spacing: Spacing.m) {
                TickBox(on: state, label: "Tick all of \(category.title)") { store.setAll(items, selected: state != true) }
                SymbolBadge(symbol: category.group.symbol, accent: category.group.accent, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(category.blurb).font(.system(size: 12)).foregroundStyle(FlowText.detail).lineLimit(1)
                }
                Spacer(minLength: Spacing.s)
                Text(Formats.count(items.count, "item"))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(FlowText.faint)
                    .fixedSize()
                VStack(alignment: .trailing, spacing: 5) {
                    Text(Formats.size(bytes))
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(bytes)))
                    Capsule().fill(Color.primary.opacity(0.08))
                        .frame(width: 88, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(category.group.accent.color.gradient)
                                .frame(width: max(4, 88 * CGFloat(bytes) / CGFloat(max(largest, 1))), height: 4)
                                .opacity(state == false ? 0.45 : 1)
                        }
                }
                .frame(width: 92, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(FlowText.faint)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 14)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s + 1)
            .surface(.row, selected: false, hovered: hovered)
            .contentShape(.rect)
            .onTapGesture(perform: toggle)
            .onHover { hovered = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(category.title), \(Formats.size(bytes))")
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityAction(named: open ? "Hide items" : "Show items", toggle)
            if open {
                let all = store.items(in: category)
                let shown = showAll || all.count <= limit + 2 ? all : Array(all.prefix(limit))
                LazyVStack(spacing: Layout.rowGap) {
                    ForEach(shown) { DetailItemRow(item: $0, largest: all.first?.size.bytes ?? 1) }
                    if shown.count < all.count {
                        Button("Show All \(all.count)", systemImage: "chevron.down") { withAnimation(Motion.settle) { showAll = true } }
                            .buttonStyle(.action(.tertiary, .small))
                            .padding(.vertical, Spacing.xs)
                    }
                }
                .padding(.leading, Spacing.xl + 2)
                .padding(.vertical, Spacing.xs)
                .transition(.opacity)
            }
        }
    }
}

/// The parts of a clean that are not files, each with a tick and a look inside.
private struct CarePartsSection: View {
    @Environment(CareStore.self) private var care
    @Environment(ScanStore.self) private var scan
    @Environment(CleanStore.self) private var clean
    @Environment(AppsStore.self) private var apps
    @State private var reviewing: CarePart?

    var body: some View {
        let parts = CarePart.allCases.filter { $0 != .cleanup && CareStore.checks($0) && ($0 != .trash || care.trashEntry(scan) != nil) }
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text("Also in this clean").font(Typography.cardTitle)
                    Text("Off until you add them").font(.system(size: 12)).foregroundStyle(FlowText.faint)
                }
                .padding(.horizontal, Spacing.xs)
                VStack(spacing: Layout.rowGap) { ForEach(parts) { row($0) } }
                    .padding(Spacing.xs)
                    .surface(.card)
            }
            .sheet(item: $reviewing) { CareReviewSheet(part: $0) }
        }
    }

    private func row(_ part: CarePart) -> some View {
        HStack(spacing: Spacing.m) {
            TickBox(on: care.isOn(part, scan: scan, clean: clean, apps: apps), label: "Include \(part.title)") {
                withAnimation(Motion.settle) { care.togglePart(part, scan: scan, clean: clean, apps: apps) }
            }
            SymbolBadge(symbol: part.symbol, accent: part.accent, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(part.title).font(.system(size: 13.5, weight: .semibold))
                Text(line(part)).font(.system(size: 12)).foregroundStyle(FlowText.detail).lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            if part == .updates, apps.checkedAt == nil {
                Button(apps.checking || apps.phase == .listing ? "Checking…" : "Check Now") { care.checkUpdates(apps) }
                    .buttonStyle(.action(.tertiary, .small))
                    .disabled(apps.checking || apps.phase == .listing)
                    .help("Asks each app for its newest version. This goes online")
            } else {
                Button("Choose") { reviewing = part }
                    .buttonStyle(.action(.tertiary, .small))
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 1)
        .contentShape(.rect)
    }

    private func line(_ part: CarePart) -> String {
        switch part {
        case .cleanup: ""
        case .trash: "\(Formats.size(care.trashEntry(scan)?.size.bytes ?? 0)) you already threw away. Emptying cannot be undone"
        case .memory:
            care.memoryNow.map { "Pressure \($0.pressure.title.lowercased()). Stops idle simulators and releases inactive memory" }
                ?? "Stops idle simulators and releases inactive memory"
        case .maintenance: care.tickedTasks.map(\.title).joined(separator: ", ").ifEmpty("Small fixes, each says when it helps")
        case .updates:
            apps.checkedAt == nil ? "Checked only when you ask, since it goes online"
                : apps.pending.isEmpty ? "Every app that can say so is up to date" : "\(Formats.count(apps.pending.count, "app")) with a newer version"
        }
    }
}

extension CarePart {
    var accent: AccentHue {
        switch self {
        case .cleanup: .systemJunk
        case .trash: .uninstaller
        case .memory: .memory
        case .maintenance: .brand
        case .updates: .updater
        }
    }
}

// MARK: - Page

/// Home's second page: the whole list, a search, and the same Clean button.
struct IncludedPage: View {
    @Environment(AppModel.self) private var app
    @Environment(ScanStore.self) private var store
    @Environment(CleanStore.self) private var clean
    @Environment(CareStore.self) private var care
    @Environment(AppsStore.self) private var apps
    var back: () -> Void
    var scanAgain: () -> Void
    var cleanNow: () -> Void
    @State private var search = ""

    init(back: @escaping () -> Void, scanAgain: @escaping () -> Void, clean: @escaping () -> Void) {
        self.back = back
        self.scanAgain = scanAgain
        cleanNow = clean
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                HStack(spacing: Spacing.m) {
                    Button(action: back) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold)).frame(width: 32, height: 32).contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glass(.circle, interactive: true)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)")
                    .accessibilityLabel("Back")
                    Text("What goes").font(Typography.screenTitle)
                    Spacer(minLength: Spacing.m)
                    TextField("Search", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.leading, 28)
                        .padding(.trailing, Spacing.m)
                        .frame(width: 210, height: 30)
                        .overlay(alignment: .leading) {
                            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(FlowText.faint).padding(.leading, 10)
                        }
                        .surface(.inset, radius: 15)
                }
                FoundList(search: search)
            }
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.l)
        }
        .scrollEdge(.hard, for: .bottom)
        .edgeBar(edge: .bottom, spacing: 0) { bar }
        .itemInspector()
    }

    private var bar: some View {
        let items = care.cleanupItems(store, clean)
        let bytes = items.map(\.size.bytes).reduce(0, +)
        let on = CarePart.allCases.contains { care.isOn($0, scan: store, clean: clean, apps: apps) }
        return FloatingActionBar {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Text(Formats.size(bytes))
                    .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: Double(bytes)))
                Text(Formats.count(items.count, "item"))
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
            }
            .animation(Motion.count, value: bytes)
        } trailing: {
            HStack(spacing: Spacing.s) {
                Button("Export Report", systemImage: "square.and.arrow.up") { store.exportReport() }
                    .labelStyle(.iconOnly)
                    .help("Save this list as a Markdown file")
                Button("Scan Again", systemImage: "arrow.clockwise", action: scanAgain)
                    .labelStyle(.iconOnly)
                    .help("Scan Again")
            }
            .buttonStyle(.action(.secondary, .large))
            Button("Clean", systemImage: "sparkles", action: cleanNow)
                .buttonStyle(.action(.primary, .large))
                .keyboardShortcut(.defaultAction)
                .disabled(!on || care.preparing)
                .help("Each item is checked once more right before it goes")
        }
    }
}

extension View {
    /// The review panel for the item in focus: what it is, which rule found it, how it comes back.
    func itemInspector() -> some View { modifier(ItemInspectorHost()) }
}

private struct ItemInspectorHost: ViewModifier {
    @Environment(ScanStore.self) private var store

    func body(content: Content) -> some View {
        content.inspector(isPresented: Binding(get: { store.focused != nil && store.phase == .done },
                                               set: { if !$0 { store.focused = nil } })) {
            if let item = store.item(store.focused) {
                ItemInspector(item: item)
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 400)
            }
        }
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
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text("Left alone").font(Typography.cardTitle)
                    Text("Each with the reason").font(.system(size: 12)).foregroundStyle(FlowText.faint)
                    Spacer(minLength: Spacing.s)
                    Text(Formats.size(store.bytes(items)))
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                }
                .padding(.horizontal, Spacing.xs)
                VStack(spacing: 0) {
                    Button { withAnimation(Motion.settle) { open.toggle() } } label: {
                        HStack(spacing: Spacing.m) {
                            SymbolBadge(symbol: "lock.fill", accent: .init(hue: 0.60, saturation: 0.18), size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Formats.count(items.count, "item"))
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
        // On Home the Trash has its own card.
        let items = store.selfClean(module).filter { module != nil || !CareStore.checks(.trash) || $0.ruleID != "system.trash" }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text("Cleaned by their own tool").font(Typography.cardTitle)
                    Text("One click each, after you confirm").font(.system(size: 12)).foregroundStyle(FlowText.faint).lineLimit(1)
                    Spacer(minLength: Spacing.s)
                    Text(Formats.size(store.bytes(items)))
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                }
                .padding(.horizontal, Spacing.xs)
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

// MARK: - Item row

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
