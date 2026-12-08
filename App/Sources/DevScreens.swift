import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// Routes each Dev module to its screen.
struct DevModuleScreen: View {
    let module: AppModule

    var body: some View {
        switch module {
        case .projects: ProjectsScreen()
        case .worktrees: WorktreesScreen()
        case .simulators: SimulatorsScreen()
        case .devProcesses: DevProcessesScreen()
        case .models: ModelsScreen()
        case .whatGrew: WhatGrewScreen()
        default: SmartDevCleanScreen()
        }
    }
}

// MARK: - Shared page

extension DevStore.Part {
    /// The scanning scene's motif for this part.
    var motif: ScanMotif {
        switch self {
        case .projects, .worktrees: .folders
        case .simulators: .devices
        case .caches, .processes, .models: .sweep
        }
    }

    /// What the scanning scene says is being checked.
    var scanDetail: String {
        switch self {
        case .caches: "Package managers, build tools and AI tools, and the caches they keep."
        case .projects: "Code folders in your usual places, their git state, and what they can rebuild."
        case .worktrees: "Every git worktree on this Mac, whether it is merged, and what it holds."
        case .simulators: "Devices, runtimes and caches that Xcode keeps for the iOS Simulator."
        case .processes: "Dev servers, watchers and tools still running, and the ports they hold."
        case .models: "Ollama, LM Studio, Hugging Face and other model folders, and copies they share."
        }
    }
}

/// The frame every Dev module shares: header with tiles, a scrolling column of cards once the
/// scan is in, a loading state before, and the floating action bar.
struct DevPage<Tiles: View, Content: View, Bar: View>: View {
    @Environment(DevStore.self) private var dev
    @Environment(ScanStore.self) private var scan
    let module: AppModule
    let part: DevStore.Part
    var subtitle: String?
    var info: String
    var loading: String
    @ViewBuilder var tiles: Tiles
    @ViewBuilder var content: Content
    @ViewBuilder var bar: Bar

    var body: some View {
        let working = dev.phase(part) == .working
        let done = dev.phase(part) == .done
        ScanStage(scanning: !done) {
            ScanScene(module: module, motif: part.motif, title: loading, detail: part.scanDetail)
        } results: {
            VStack(spacing: 0) {
                ModuleHeader(module: module, subtitle: subtitle ?? checkedLine, info: info, active: working) { tiles }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Layout.page)
                    .padding(.top, Spacing.s)
                    .padding(.bottom, Layout.gutter)
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.gutter) {
                        if let notice = dev.notice { NoticeLine(text: notice) { dev.notice = nil } }
                        content
                    }
                    .padding(.horizontal, Layout.page)
                    .padding(.bottom, Layout.actionBarClearance)
                }
                .scrollEdgeEffectStyle(.hard, for: .bottom)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { if done { bar } }
        .moduleAccent(module.accent)
        .ambience(module.rawValue, accent: module.accent, state: working ? .scanning : .done)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolbarIcon {
                Button { dev.refresh(part, scan: scan) } label: { Label("Scan Again", systemImage: "arrow.clockwise") }
                    .disabled(working)
                    .help("Look again")
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task { dev.loadIfNeeded(part, scan: scan) }
    }

    private var checkedLine: String? {
        dev.finished[part].map { "Checked \(Formats.relative($0))" }
    }
}

/// A Dev module's action bar: what the ticked lines add up to, and the one action, reviewed in
/// the shared action sheet. With nothing ticked, `idle` can offer another action instead.
struct DevPlanBar: View {
    @Environment(ActionStore.self) private var actions
    var summary: String?
    var action: String
    var symbol = "trash"
    var clear: (() -> Void)?
    /// On where every removal in the plan goes to the Trash.
    var trashOnly = false
    /// The module, so the chip can say when its removals are deleted for good.
    var module: AppModule?
    var plan: (() -> ActionPlan)?
    var idle: (label: String, symbol: String, plan: () -> ActionPlan)?
    /// Off for live actions, which do not wait for cleaning.
    var showsLock = true

    var body: some View {
        FloatingActionBar {
            HStack(spacing: Spacing.s) {
                if showsLock { CleaningOffBadge(locked: !CleanStore.devRemovalEnabled, trashOnly: trashOnly, module: module) }
                if let summary { SelectionCapsule(text: summary) }
            }
        } trailing: {
            if let clear, summary != nil {
                Button("Untick All", systemImage: "xmark", action: clear)
                    .buttonStyle(.action(.secondary, .large))
            }
            if summary == nil, let idle {
                Button(idle.label, systemImage: idle.symbol) { actions.present(idle.plan()) }
                    .buttonStyle(.action(.primary, .large))
            } else {
                Button(summary == nil ? action : action + "…", systemImage: symbol) { if let plan { actions.present(plan()) } }
                    .buttonStyle(.action(.primary, .large))
                    .disabled(plan == nil || summary == nil)
                    .help(summary == nil ? "Tick what you want in the plan" : "Review the plan before it runs")
            }
        }
    }
}

/// A short line saying what a stop action did.
struct NoticeLine: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(AccentHue.success.color)
            Text(text).font(.system(size: 12.5))
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.action(.tertiary, .small))
                .help("Dismiss")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .surface(.inset)
    }
}

/// A card of rows under a section header.
struct DevCard<Trailing: View, Rows: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            SectionHeader(title, count: count) { trailing }
            VStack(spacing: Layout.rowGap) { rows }
                .padding(Spacing.xs)
                .surface(.card)
        }
    }
}

extension DevCard where Trailing == EmptyView {
    init(_ title: String, count: Int? = nil, @ViewBuilder rows: () -> Rows) {
        self.init(title: title, count: count, trailing: { EmptyView() }, rows: rows)
    }
}

/// A round tick for dry-run plans; a lock with the reason when the item is protected.
struct PlanTick: View {
    var on: Bool
    var protectedReason: String?
    var toggle: () -> Void

    var body: some View {
        if let protectedReason {
            Image(systemName: "lock.fill")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 22)
                .help(protectedReason)
                .accessibilityLabel("Protected: \(protectedReason)")
        } else {
            Button(action: toggle) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .frame(width: 22)
            .accessibilityLabel(on ? "In the plan" : "Not in the plan")
        }
    }
}

/// The three Dev labels, worded the same everywhere, with the reason on hover.
enum DevTier {
    case safe, yourCall, protected

    var title: String {
        switch self {
        case .safe: "Safe"
        case .yourCall: "Your call"
        case .protected: "Protected"
        }
    }

    var symbol: String {
        switch self {
        case .safe: Palette.tierSymbol(.safe)
        case .yourCall: Palette.tierSymbol(.review)
        case .protected: "lock"
        }
    }

    var tint: Color {
        switch self {
        case .safe: Palette.tier(.safe)
        case .yourCall: Palette.tier(.review)
        case .protected: Palette.tier(.personal)
        }
    }
}

/// A small Safe / Your call / Protected label for a Dev row.
struct DevTierBadge: View {
    var tier: DevTier
    var reason: String

    var body: some View {
        Badge(tier.title, symbol: tier.symbol, tint: tier.tint)
            .help(reason)
            .accessibilityLabel("\(tier.title): \(reason)")
    }
}

/// Small monospaced figures in a row (ports, pids, counts).
struct Mono: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.secondaryText)
    }
}

extension Toolchain {
    var symbol: String {
        switch self {
        case .swift: "swift"
        case .xcode: "hammer.fill"
        case .node, .bun, .deno: "curlybraces"
        case .python: "chevron.left.forwardslash.chevron.right"
        case .rust: "gearshape.2.fill"
        case .go: "arrow.right.circle"
        case .ruby: "diamond.fill"
        case .gradle, .flutter: "square.stack.3d.up.fill"
        case .docker: "shippingbox.fill"
        }
    }
}

/// Toolchains as small symbols with names on hover. Only SF Symbols: no third-party logos.
struct ToolchainStrip: View {
    let toolchains: [Toolchain]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(toolchains.prefix(4), id: \.self) { t in
                Image(systemName: t.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 18)
                    .background(.tint.opacity(0.12), in: .rect(cornerRadius: 5))
                    .help(t.rawValue)
                    .accessibilityLabel(t.rawValue)
            }
        }
        .foregroundStyle(.tint)
    }
}

private func ago(_ date: Date?) -> String {
    date.map { Formats.relative($0) } ?? "no activity found"
}

private func gitLine(_ git: GitDetail?, isRepository: Bool = true) -> String {
    guard isRepository else { return "Not a git repository" }
    return git?.summary ?? "Git state unknown"
}

// MARK: - Projects

struct ProjectsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ActionStore.self) private var actions
    @Environment(DevStore.self) private var dev
    @State private var expanded: Set<String> = []
    /// Which kind of rebuildable folder the list shows; nil for all of them.
    @State private var kind: RegenerableFolder.Kind?
    private let accent = AppModule.projects.accent

    var body: some View {
        @Bindable var dev = dev
        let everything = dev.projects.sorted { $0.regenerableSize > $1.regenerableSize }
        let projects = kind.map { k in everything.filter { $0.regenerable.contains { $0.kind == k } } } ?? everything
        let idleDays = Prefs.projectIdle
        let idle = projects.filter { $0.isIdle(days: idleDays) }
        DevPage(module: .projects, part: .projects, info: info, loading: "Looking for projects…") {
            countTile("Projects", projects.count, symbol: "folder.fill", tint: accent.color)
            byteTile("Rebuildable", projects.reduce(0) { $0 + $1.regenerableSize }, symbol: "arrow.triangle.2.circlepath",
                     tint: AccentHue.spaceMap.color)
            countTile("Idle \(idleDays)+ days", idle.count, symbol: "moon.zzz.fill", tint: Palette.tier(.review))
        } content: {
            if !dev.skippedConsentFolders.isEmpty { consentNote }
            if everything.isEmpty {
                StateView(.empty, symbol: AppModule.projects.symbol, accent: accent, title: "No projects found",
                          detail: "Add the folders you keep code in under Settings.")
            } else {
                kindPicker(everything)
                if let kind { kindNote(kind, everything) }
                let open = projects.filter { HibernatePolicy.protection($0) == nil }
                let kept = projects.filter { HibernatePolicy.protection($0) != nil }
                if !open.isEmpty {
                    DevCard(title: "Your call", count: open.count) {
                        Text("Hibernate frees the rebuildable part · never ticked for you")
                            .font(.system(size: 11.5)).foregroundStyle(FlowText.faint).lineLimit(1)
                        Text(Formats.size(open.reduce(0) { $0 + $1.regenerableSize }))
                            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(FlowText.detail)
                        let idleOpen = open.filter { $0.isIdle(days: idleDays) }
                        Button("Tick Idle Only") { dev.hibernate = Set(idleOpen.map(\.id)) }
                            .buttonStyle(.action(.tertiary, .small))
                            .disabled(idleOpen.isEmpty)
                            .help("Tick every project idle \(idleDays)+ days that hibernating may include, and untick the rest")
                    } rows: {
                        ForEach(open) { p in row(p, idleDays: idleDays) }
                    }
                }
                if !kept.isEmpty {
                    DevCard(title: "Protected", count: kept.count) {
                        Text("Left alone, with the reason")
                            .font(.system(size: 11.5)).foregroundStyle(FlowText.faint)
                        Text(Formats.size(kept.reduce(0) { $0 + $1.regenerableSize }))
                            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(FlowText.detail)
                    } rows: {
                        ForEach(kept) { p in row(p, idleDays: idleDays) }
                    }
                }
            }
        } bar: {
            let plans = projects.filter { dev.hibernate.contains($0.id) && HibernatePolicy.protection($0) == nil }.map(HibernatePlan.init)
            DevPlanBar(summary: plans.isEmpty ? nil : "Frees \(Formats.size(plans.reduce(0) { $0 + $1.frees })) · \(Formats.count(plans.count, "project"))",
                       action: "Hibernate", symbol: "moon.zzz", clear: { dev.hibernate = [] }, trashOnly: true, module: .projects,
                       plan: {
                           // One line per folder, each checked again right before it moves: a project
                           // that now has uncommitted changes, or a folder git now tracks, stays.
                           let run = DevTrashRun()
                           var steps: [String: DevStore.Step] = [:]
                           for h in plans { for f in h.folders { steps[f.id] = .trash(path: f.url.path, recheck: .hibernate(h.project)) } }
                           return ActionPlan(module: .projects, kind: .removal, verb: "Hibernate", symbol: "moon.zzz",
                                      title: "Hibernate \(Formats.count(plans.count, "project"))",
                                      subtitle: "Their rebuildable folders go; the code and its history stay.",
                                      lines: plans.flatMap { h in
                                          h.folders.map { f in
                                              ActionLine(id: f.id, title: "\(f.url.lastPathComponent) · \(h.project.name)",
                                                         detail: "\(Formats.path(f.url.path)) · wake with \(f.wake)",
                                                         bytes: f.size, path: f.url.path)
                                          }
                                      },
                                      doneVerb: "Hibernated",
                                      note: "Goes to the Trash; put it back from Settings › Cleaning. Waking a project runs its usual install or build again.",
                                      deleteNote: "Deleted for good. Waking a project runs its usual install or build again.",
                                      perform: { line in
                                          guard let step = steps[line.id] else { return .skipped("it is no longer in the plan") }
                                          return await dev.perform(step, line: line, run: run)
                                      },
                                      next: ActionNext(label: "Worktrees", symbol: "arrow.triangle.branch") { model.selection = .worktrees },
                                      refresh: { dev.refresh(.projects) })
                       })
        }
    }

    /// All, then one segment per kind of rebuildable folder found, each with its size.
    private func kindPicker(_ projects: [ProjectInfo]) -> some View {
        let folders = projects.flatMap(\.regenerable)
        let kinds = Dictionary(grouping: folders, by: \.kind).mapValues { $0.reduce(0) { $0 + $1.size } }
            .sorted { $0.value > $1.value }
        let all = Segment<RegenerableFolder.Kind?>(nil, "All \(Formats.size(folders.reduce(0) { $0 + $1.size }))")
        return SegmentedControl("Kind", selection: $kind,
                                segments: [all] + kinds.map { Segment(Optional($0.key), "\($0.key.rawValue) \(Formats.size($0.value))") },
                                size: .small)
    }

    /// What this kind of folder is and the command that brings it back.
    private func kindNote(_ kind: RegenerableFolder.Kind, _ projects: [ProjectInfo]) -> some View {
        let folders = projects.flatMap(\.regenerable).filter { $0.kind == kind }
        var seen = Set<String>()
        let commands = folders.map(\.wake).filter { seen.insert($0).inserted }
        return HStack(spacing: Spacing.m) {
            SymbolBadge(symbol: "terminal", accent: accent, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.blurb).font(.system(size: 13))
                if let first = commands.first {
                    Text("They come back when you run \(Text(first).font(.system(size: 12, design: .monospaced)))"
                         + (commands.count > 1 ? " (or \(commands.dropFirst().prefix(2).joined(separator: ", ")))" : "")
                         + " in the project.")
                        .font(.system(size: 12)).foregroundStyle(FlowText.detail)
                }
            }
            Spacer(minLength: Spacing.s)
            Text(Formats.size(folders.reduce(0) { $0 + $1.size })).font(Typography.size)
        }
        .padding(.horizontal, Spacing.m + 2)
        .padding(.vertical, Spacing.s + 2)
        .surface(.card)
    }

    private var consentNote: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "hand.raised").foregroundStyle(Palette.secondaryText)
            Text("Partial: \(ListFormatter.localizedString(byJoining: dev.skippedConsentFolders)) are not searched, so macOS does not ask. Projects there are not counted.")
                .font(.system(size: 12.5))
            Spacer()
            Button("Include Them") { dev.includeConsentFolders() }
                .buttonStyle(.action(.secondary, .small))
                .help("macOS may ask once whether Macnolia may look in these folders")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .surface(.inset)
    }

    @ViewBuilder private func row(_ p: ProjectInfo, idleDays: Int) -> some View {
        let open = expanded.contains(p.id)
        let selected = dev.hibernate.contains(p.id)
        VStack(spacing: 0) {
            ListRow(p.name, selected: selected) {
                FileIcon(path: p.url.path, size: 28)
            } subtitle: {
                Text("\(gitLine(p.git, isRepository: p.isRepository)) · \(ago(p.lastActivity)) · source \(Formats.size(p.sourceSize))")
            } trailing: {
                ToolchainStrip(toolchains: p.toolchains)
                if p.isIdle(days: idleDays) { Badge("Idle", symbol: "moon.zzz") }
                if let reason = HibernatePolicy.protection(p) {
                    DevTierBadge(tier: .protected, reason: reason)
                } else {
                    DevTierBadge(tier: .yourCall, reason: "Hibernating frees its rebuildable folders; waking it runs the install or build again")
                }
                SizeText(p.regenerableSize, dimmed: p.regenerableSize == 0)
                    .help("Rebuildable: what hibernating frees")
                Button { animate(Motion.settle) { toggle(p.id) } } label: {
                    Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0))
                }
                .buttonStyle(.action(.tertiary, .small))
                .help(open ? "Hide the hibernate plan" : "Show the hibernate plan")
                PlanTick(on: selected, protectedReason: HibernatePolicy.protection(p)) {
                    if !dev.hibernate.insert(p.id).inserted { dev.hibernate.remove(p.id) }
                }
            }
            if open { plan(HibernatePlan(project: p)).transition(.opacity.combined(with: .move(edge: .top))) }
        }
    }

    private func toggle(_ id: String) {
        if !expanded.insert(id).inserted { expanded.remove(id) }
    }

    private func plan(_ plan: HibernatePlan) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if plan.folders.isEmpty {
                Text("Nothing in this project rebuilds itself, so hibernating it would free nothing.")
                    .font(.system(size: 12)).foregroundStyle(Palette.secondaryText)
            } else {
                Text("Hibernate frees \(Formats.size(plan.frees)). Source, settings and git history stay.")
                    .font(.system(size: 12, weight: .medium))
                ForEach(plan.folders) { f in
                    HStack {
                        FileIcon(path: f.url.path, size: 16, isFolder: true)
                        Text(f.url.lastPathComponent).font(.system(size: 12))
                        Mono(text: f.kind.rawValue)
                        Spacer()
                        Text(Formats.size(f.size)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.secondaryText)
                    }
                }
                Divider().opacity(0.5)
                Text("Waking it costs about \(Formats.size(plan.downloadEstimate)) of downloads, then:")
                    .font(.system(size: 12)).foregroundStyle(Palette.secondaryText)
                ForEach(plan.wakeSteps, id: \.self) { step in
                    Text(step).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal, Spacing.m + 40)
        .padding(.top, Spacing.xs)
        .padding(.bottom, Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private let info = """
        Every project in Desktop, Developer and Codex projects (add more in Settings), with the \
        part its tools rebuild (node_modules, .build, DerivedData, target, virtual environments) \
        apart from your source.

        Hibernating a project would remove only the rebuildable part. Source, settings, secrets \
        and git history are never in a plan, and git state is always shown. A project with \
        uncommitted changes, or whose git state cannot be read, is protected. Folders that hold \
        committed files (a checked-in dist) are never counted as rebuildable.
        """
}

// MARK: - Worktrees

struct WorktreesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ActionStore.self) private var actions
    @Environment(DevStore.self) private var dev
    @State private var filter: WorktreeStatus?
    @State private var showAll: Set<String> = []
    private let accent = AppModule.worktrees.accent
    private let rowLimit = 6

    var body: some View {
        @Bindable var dev = dev
        let all = dev.worktrees
        let shown = filter.map { f in all.filter { status($0) == f } } ?? all
        let byRepo = Dictionary(grouping: shown, by: \.repositoryName).sorted { $0.key < $1.key }
        let finished = all.filter { status($0) == .finished }
        DevPage(module: .worktrees, part: .worktrees, info: info, loading: "Reading worktrees…") {
            countTile(WorktreeStatus.finished.title, finished.count, symbol: WorktreeStatus.finished.symbol, tint: WorktreeStatus.finished.tint)
            countTile(WorktreeStatus.holding.title, all.filter { status($0) == .holding }.count, symbol: WorktreeStatus.holding.symbol,
                      tint: WorktreeStatus.holding.tint)
            countTile(WorktreeStatus.inUse.title, all.filter { status($0) == .inUse }.count, symbol: WorktreeStatus.inUse.symbol,
                      tint: WorktreeStatus.inUse.tint)
            byteTile("On disk", all.reduce(0) { $0 + $1.totalSize }, symbol: "internaldrive.fill", tint: AccentHue.spaceMap.color)
        } content: {
            HStack(spacing: Layout.gutter) {
                SegmentedControl("Plan", selection: $dev.worktreePlan,
                                 segments: DevStore.WorktreePlanKind.allCases.map { Segment($0, $0.title) }, size: .small)
                    .onChange(of: dev.worktreePlan) { dev.worktreeSelection = [] }
                SegmentedControl("Show", selection: $filter,
                                 segments: [Segment<WorktreeStatus?>(nil, "All \(all.count)")]
                                    + WorktreeStatus.allCases.map { st in Segment(Optional(st), "\(st.title) \(all.filter { status($0) == st }.count)") },
                                 size: .small)
                Spacer(minLength: 0)
                let ready = finished.filter { dev.verdict($0).isAllowed }
                Button("Review Finished Worktrees", systemImage: "checkmark.circle") {
                    dev.worktreeSelection = Set(ready.map(\.id))
                    filter = .finished
                }
                .buttonStyle(.action(.secondary, .small))
                .disabled(ready.isEmpty)
                .help("Tick only the finished worktrees this plan may include")
            }
            Text(dev.worktreePlan == .buildData
                 ? "Build folders only. Merged or pushed worktrees qualify however recent."
                 : "The whole checkout. Only clean, merged or pushed worktrees, idle \(Prefs.projectIdle)+ days, with no ignored local files.")
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
            if !dev.skippedConsentFolders.isEmpty {
                Label("Partial: repositories in \(ListFormatter.localizedString(byJoining: dev.skippedConsentFolders)) are not searched.",
                      systemImage: "hand.raised")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
            }
            if all.isEmpty {
                StateView(.empty, symbol: AppModule.worktrees.symbol, accent: accent, title: "No worktrees found")
            }
            ForEach(byRepo, id: \.key) { repo, trees in
                let rows = showAll.contains(repo) || trees.count <= rowLimit + 2 ? trees : Array(trees.prefix(rowLimit))
                DevCard(title: repo, count: trees.count) {
                    StatusStack(counts: WorktreeStatus.allCases.map { st in (st.tint, trees.filter { status($0) == st }.count) })
                        .frame(width: 120)
                    Text(Formats.size(trees.reduce(0) { $0 + $1.totalSize }))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                } rows: {
                    ForEach(rows) { row($0) }
                    if rows.count < trees.count {
                        Button("Show All \(trees.count)", systemImage: "chevron.down") {
                            animate(Motion.settle) { _ = showAll.insert(repo) }
                        }
                        .buttonStyle(.action(.tertiary, .small))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Spacing.xs)
                    }
                }
            }
        } bar: {
            DevPlanBar(summary: dev.worktreeSelection.isEmpty ? nil
                       : "\(Formats.size(dev.worktreeSelectedBytes)) · \(Formats.count(dev.worktreeSelection.count, "worktree"))",
                       action: dev.worktreePlan.title, clear: { dev.worktreeSelection = [] }, trashOnly: true, module: .worktrees,
                       plan: {
                           // Only worktrees this plan allows, whichever plan they were ticked under.
                           let trees = dev.worktrees.filter { dev.worktreeSelection.contains($0.id) && dev.verdict($0).isAllowed }
                           let build = dev.worktreePlan == .buildData
                           let plan = ActionPlan(module: .worktrees, kind: .removal, verb: dev.worktreePlan.title, symbol: "trash",
                                             title: build ? "Clear build data in \(Formats.count(trees.count, "worktree"))"
                                                 : "Remove \(Formats.count(trees.count, "worktree"))",
                                             subtitle: build ? "Build folders go; the checkout stays." : "Merged worktrees with nothing unpushed.",
                                             lines: build
                                                 ? trees.flatMap { w in
                                                     w.buildFolders.map { f in
                                                         ActionLine(id: f.id, title: "\(f.url.lastPathComponent) · \(w.url.lastPathComponent)",
                                                                    detail: Formats.path(f.url.path), bytes: f.size, path: f.url.path)
                                                     }
                                                 }
                                                 : trees.map { w in
                                                     ActionLine(id: w.id, title: w.url.lastPathComponent,
                                                                detail: Formats.path(w.url.path), bytes: dev.worktreeReturns(w), path: w.url.path)
                                                 },
                                             doneVerb: build ? "Cleared" : "Removed",
                                             note: build ? "Goes to the Trash, where you can put it back. Unpushed work is never part of this plan."
                                                 : "Each worktree goes to the Trash whole and can be put back from Settings › Cleaning. Git keeps a stale record of it until `git worktree prune`.",
                                             deleteNote: build ? "Deleted for good. Unpushed work is never part of this plan."
                                                 : "Each worktree is deleted whole and cannot be put back. Git keeps a stale record of it until `git worktree prune`.",
                                             next: ActionNext(label: "Projects", symbol: "folder.badge.gearshape") { model.selection = .projects })
                           if build { return plan.pickedByHand(.buildFolder, refresh: { dev.refresh(.worktrees) }) }
                           // Removing a whole checkout: git is asked again right before each one, and
                           // one that now has changes or ignored local files (like .env) stays.
                           let run = DevTrashRun()
                           let byID = Dictionary(trees.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                           var removal = plan
                           removal.perform = { line in
                               guard let w = byID[line.id] else { return .skipped("it is no longer in the plan") }
                               return await dev.perform(.trash(path: w.url.path, recheck: .worktree(w)), line: line, run: run)
                           }
                           removal.refresh = { dev.refresh(.worktrees) }
                           return removal
                       })
        }
    }

    private func row(_ w: WorktreeInfo) -> some View {
        let verdict = dev.verdict(w)
        let selected = dev.worktreeSelection.contains(w.id)
        return ListRow(title(w), selected: selected) {
            SymbolBadge(symbol: originSymbol(w.origin), accent: accent, size: 28)
        } subtitle: {
            Text(subtitle(w))
        } trailing: {
            Badge(w.origin.rawValue)
            let st = status(w)
            Badge("\(st.title) · \(statusReason(w, verdict))", symbol: st.symbol, tint: st.tint)
                .help(verdict.reason ?? st.title)
            SizeText(dev.worktreeReturns(w), dimmed: !verdict.isAllowed)
            PlanTick(on: selected, protectedReason: verdict.reason) { dev.toggleWorktree(w) }
        }
        .help(w.url.path)
    }

    /// Where a worktree stands for the chosen plan: holding work (changes or unpushed commits,
    /// and for Remove Worktree also ignored local files like .env), in use (Remove Worktree only:
    /// used recently, locked, or use unknown) or finished (merged or pushed, nothing only here).
    private func status(_ w: WorktreeInfo) -> WorktreeStatus {
        if WorktreePolicy.protection(w) != nil { return .holding }
        guard dev.worktreePlan == .archive else { return .finished }
        if w.git?.ignoredSummary != nil { return .holding }
        return dev.verdict(w).isAllowed ? .finished : .inUse
    }

    /// The short reason on the status pill.
    private func statusReason(_ w: WorktreeInfo, _ verdict: WorktreePolicy.Verdict) -> String {
        if let reason = verdict.reason { return reason }
        return w.git?.isMerged == true ? "Merged" : "Pushed"
    }

    private func title(_ w: WorktreeInfo) -> String { w.displayName }

    private func subtitle(_ w: WorktreeInfo) -> String {
        if w.isMissing { return "Folder is gone; git still lists it" }
        var parts = [w.git?.state ?? "Git state unknown", ago(w.lastActivity)]
        if w.isLocked { parts.append("locked") }
        return parts.joined(separator: " · ")
    }

    private func originSymbol(_ o: WorktreeInfo.Origin) -> String {
        switch o {
        case .codex, .claude, .conductor, .cursor: "sparkles"
        case .folder: "arrow.triangle.branch"
        }
    }

    private let info = """
        Worktrees of every repository Macnolia finds, including the ones Codex, Claude, Conductor \
        and Cursor make for their agents.

        A worktree with uncommitted changes or commits that are not pushed or merged is protected \
        and cannot be ticked. Removing a whole worktree also needs it unused for a while and free \
        of ignored local files such as .env, keys or local databases.
        """
}

extension RegenerableFolder.Kind {
    /// What this kind of folder holds, in a line.
    var blurb: String {
        switch self {
        case .nodeModules: "Installed JavaScript packages. Your code and lockfile stay."
        case .swiftBuild: "SwiftPM build output and fetched packages."
        case .cargoTarget: "Rust build output from Cargo."
        case .pythonVenv: "A Python virtual environment with its installed packages."
        case .nextBuild: "Next.js build output and cache."
        case .distOutput: "Built output the project's build script writes again."
        case .turboCache: "Turborepo's local task cache."
        case .derivedData: "Xcode build data kept inside the project."
        }
    }
}

/// Where a worktree stands, for the tiles, filters and status pills.
enum WorktreeStatus: CaseIterable, Hashable {
    case finished, holding, inUse

    var title: String {
        switch self {
        case .finished: "Finished"
        case .holding: "Holding work"
        case .inUse: "In use"
        }
    }

    var symbol: String {
        switch self {
        case .finished: "checkmark.circle.fill"
        case .holding: "tray.full.fill"
        case .inUse: "clock.fill"
        }
    }

    var tint: Color {
        switch self {
        case .finished: Palette.tier(.safe)
        case .holding: Palette.tier(.review)
        case .inUse: AccentHue.spaceMap.color
        }
    }
}

/// A thin stacked bar: one coloured part per status, sized by count.
struct StatusStack: View {
    let counts: [(Color, Int)]

    var body: some View {
        let total = max(1, counts.reduce(0) { $0 + $1.1 })
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(counts.enumerated()), id: \.offset) { _, part in
                    if part.1 > 0 {
                        Rectangle().fill(part.0)
                            .frame(width: max(4, (geo.size.width - 4) * CGFloat(part.1) / CGFloat(total)))
                    }
                }
            }
        }
        .frame(height: 6)
        .clipShape(.capsule)
        .accessibilityHidden(true)
    }
}

// MARK: - Simulators

struct SimulatorsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ActionStore.self) private var actions
    @Environment(DevStore.self) private var dev
    @State private var confirmShutDown: SimulatorDevice?
    @State private var confirmAll = false
    private let accent = AppModule.simulators.accent

    var body: some View {
        @Bindable var dev = dev
        let report = dev.simulators
        DevPage(module: .simulators, part: .simulators, info: info, loading: "Asking Xcode about simulators…") {
            countTile("Booted", report?.booted.count ?? 0, symbol: "power", tint: accent.color)
            byteTile("Memory", report?.bootedMemory ?? 0, symbol: "memorychip.fill", tint: AccentHue.performance.color)
            byteTile("On disk", (report?.deviceDisk ?? 0) + (report?.runtimeDisk ?? 0), symbol: "internaldrive.fill",
                     tint: AccentHue.spaceMap.color)
        } content: {
            if let report {
                if !report.booted.isEmpty { booted(report) }
                devices(report)
                runtimes(report)
            } else {
                StateView(.empty, symbol: AppModule.simulators.symbol, accent: accent, title: "Xcode is not installed",
                          detail: "Simulators need Xcode's command line tools.")
            }
        } bar: {
            let sel = dev.simulatorSelection
            DevPlanBar(summary: sel.disk == 0 && sel.memory == 0 && dev.deviceSelection.isEmpty && dev.runtimeSelection.isEmpty ? nil
                       : planSummary(sel), action: "Apply Plan",
                       clear: { dev.deviceSelection = []; dev.runtimeSelection = [] },
                       plan: { simulatorPlan(report) },
                       idle: (report?.booted.isEmpty ?? true) ? nil
                           : (label: "Shut Down \(Formats.count(report?.booted.count ?? 0, "Simulator"))…", symbol: "power",
                              plan: { shutDownPlan(report?.booted ?? []) }))
        }
        .confirmationDialog("Shut down \(confirmShutDown?.name ?? "")?", isPresented: Binding(
            get: { confirmShutDown != nil }, set: { if !$0 { confirmShutDown = nil } }), presenting: confirmShutDown) { d in
            Button("Shut Down \(d.name)") { dev.shutDown(d) }
            Button("Cancel", role: .cancel) {}
        } message: { d in
            Text("\(d.name) stops and gives back \(Formats.size(d.memory)) of memory. Its apps and data stay; anything unsaved inside it is lost.")
        }
        .confirmationDialog("Shut down every simulator?", isPresented: $confirmAll) {
            Button("Shut Down All") { dev.shutDown(nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(ListFormatter.localizedString(byJoining: report?.booted.map(\.name) ?? [])) stop. Their apps and data stay.")
        }
    }

    private func simulatorPlan(_ report: SimulatorReport?) -> ActionPlan {
        let devices = report?.devices.filter { dev.deviceSelection.contains($0.udid) }.map(dev.devicePlan) ?? []
        let runtimes = report?.runtimes.filter { dev.runtimeSelection.contains($0.identifier) }.map { SimulatorPlan.removeRuntime($0) } ?? []
        let lines = (devices + runtimes).map { p -> ActionLine in
            switch p {
            case .shutDown(let d): ActionLine(id: d.udid, title: d.name, detail: "Shut down", bytes: 0, symbol: "power")
            case .erase(let d): ActionLine(id: d.udid, title: d.name, detail: "Erase · \(d.runtime)", bytes: p.disk, symbol: "iphone.gen3")
            case .removeDevice(let d): ActionLine(id: d.udid, title: d.name, detail: "Remove · \(d.runtime)", bytes: p.disk, symbol: "iphone.gen3")
            case .removeRuntime(let r): ActionLine(id: r.identifier, title: r.name, detail: "Remove runtime · \(r.build)",
                                                   bytes: p.disk, symbol: "square.stack.3d.up")
            }
        }
        let byID = Dictionary((devices + runtimes).map { p -> (String, SimulatorPlan) in
            switch p {
            case .shutDown(let d), .erase(let d), .removeDevice(let d): (d.udid, p)
            case .removeRuntime(let r): (r.identifier, p)
            }
        }, uniquingKeysWith: { a, _ in a })
        return ActionPlan(module: .simulators, kind: .removal, verb: "Apply Plan", symbol: "iphone.gen3",
                          title: "Apply the simulator plan", subtitle: "Devices and runtimes you ticked, through Xcode's own simctl.",
                          lines: lines, doneVerb: "Applied",
                          note: "Erased data, removed simulators and removed runtimes cannot be put back; Xcode makes devices again and downloads runtimes again.",
                          perform: { line in
                              // simctl is read again first: a booted device, or a runtime a device or
                              // the installed Xcode needs, is left alone.
                              guard let p = byID[line.id] else { return .skipped("it is no longer in the plan") }
                              return await dev.apply(p)
                          },
                          next: ActionNext(label: "Dev Processes", symbol: "terminal") { model.selection = .devProcesses },
                          refresh: { dev.refresh(.simulators) })
    }

    /// Shutting down booted simulators runs now: their apps and data stay.
    private func shutDownPlan(_ booted: [SimulatorDevice]) -> ActionPlan {
        ActionPlan(module: .simulators, kind: .live, verb: "Shut Down", symbol: "power",
                   title: "Shut down \(Formats.count(booted.count, "simulator"))",
                   subtitle: "They stop and give back their memory. Their apps and data stay.",
                   lines: booted.map { ActionLine(id: $0.udid, title: $0.name, detail: "\($0.runtime) · booted", bytes: $0.memory, symbol: "iphone.gen3") },
                   measure: "memory", doneVerb: "Shut down",
                   note: "Anything unsaved inside a running simulator is lost.",
                   perform: { line in
                       guard let d = booted.first(where: { $0.udid == line.id }) else { return .skipped("it is no longer listed") }
                       if let error = await dev.shutDownNow(d) { return .skipped(error) }
                       return .done("Shut down")
                   },
                   next: ActionNext(label: "Dev Processes", symbol: "terminal") { model.selection = .devProcesses },
                   refresh: { dev.refresh(.simulators) })
    }

    private func planSummary(_ sel: (disk: Int64, memory: Int64, breaks: [String])) -> String {
        var s = "Returns \(Formats.size(sel.disk))"
        if sel.memory > 0 { s += " · \(Formats.size(sel.memory)) memory" }
        if !sel.breaks.isEmpty { s += " · breaks \(sel.breaks.count)" }
        return s
    }

    private func booted(_ report: SimulatorReport) -> some View {
        DevCard(title: "Running now", count: report.booted.count) {
            if report.booted.count > 1 {
                Button("Shut Down All") { confirmAll = true }
                    .buttonStyle(.action(.secondary, .small))
            }
        } rows: {
            ForEach(report.booted) { d in
                ListRow(d.name) {
                    SymbolBadge(symbol: deviceSymbol(d), accent: accent, size: 28)
                } subtitle: {
                    Text("\(d.runtime) · booted")
                } trailing: {
                    Label(Formats.size(d.memory), systemImage: "memorychip").font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Palette.secondaryText)
                    Button("Shut Down") { confirmShutDown = d }
                        .buttonStyle(.action(.secondary, .small))
                        .fixedSize()
                        .help("Stop \(d.name); nothing is erased")
                }
            }
        }
    }

    private func devices(_ report: SimulatorReport) -> some View {
        @Bindable var dev = dev
        return DevCard(title: "Devices", count: report.devices.count) {
            SegmentedControl("Plan", selection: $dev.simulatorPlan,
                             segments: DevStore.SimulatorPlanKind.allCases.map { Segment($0, $0.title) }, size: .small)
                .fixedSize()
        } rows: {
            ForEach(report.devices.sorted { $0.diskSize > $1.diskSize }) { d in
                let plan = dev.devicePlan(d)
                let on = dev.deviceSelection.contains(d.udid)
                ListRow(d.name, selected: on) {
                    SymbolBadge(symbol: deviceSymbol(d), accent: accent, size: 28)
                } subtitle: {
                    Text(deviceLine(d))
                } trailing: {
                    if d.isBooted { Badge("Booted", symbol: "power") }
                    if !d.isAvailable { Badge("Unavailable", symbol: "exclamationmark.triangle", tint: Palette.tier(.review)) }
                    if d.isBooted {
                        DevTierBadge(tier: .protected, reason: "Running now: shut it down first")
                    } else if !d.isAvailable {
                        DevTierBadge(tier: .safe, reason: "Its runtime is gone, so it can no longer run")
                    } else {
                        DevTierBadge(tier: .yourCall, reason: "Its apps and data go; Xcode can make the device again")
                    }
                    SizeText(plan.disk)
                    PlanTick(on: on, protectedReason: d.isBooted ? "Shut it down first" : nil) {
                        if !dev.deviceSelection.insert(d.udid).inserted { dev.deviceSelection.remove(d.udid) }
                    }
                }
                .help(plan.command)
            }
        }
    }

    private func runtimes(_ report: SimulatorReport) -> some View {
        @Bindable var dev = dev
        return DevCard("Runtimes", count: report.runtimes.count) {
            ForEach(report.runtimes) { r in
                let on = dev.runtimeSelection.contains(r.identifier)
                ListRow(r.name, selected: on) {
                    SymbolBadge(symbol: "square.stack.3d.down.right.fill", accent: accent, size: 28)
                } subtitle: {
                    Text(r.dependents.isEmpty ? "No device uses it · \(r.build)" + (r.matchesInstalledSDK ? " · the installed Xcode's" : "")
                         : "Needed by \(ListFormatter.localizedString(byJoining: r.dependents))")
                } trailing: {
                    if r.dependents.isEmpty { Badge("Unused") }
                    if let reason = r.protectedReason {
                        DevTierBadge(tier: .protected, reason: reason)
                    } else {
                        DevTierBadge(tier: .yourCall, reason: "No simulator uses it; Xcode downloads it again when needed")
                    }
                    SizeText(r.size)
                    PlanTick(on: on, protectedReason: r.protectedReason) {
                        if !dev.runtimeSelection.insert(r.identifier).inserted { dev.runtimeSelection.remove(r.identifier) }
                    }
                }
                .help(r.protectedReason ?? "Removing it breaks nothing")
            }
        }
    }

    private func deviceLine(_ d: SimulatorDevice) -> String {
        var parts = [d.runtime]
        parts.append(d.lastUsed.map { "last booted \(Formats.relative($0))" } ?? "never booted")
        return parts.joined(separator: " · ")
    }

    private func deviceSymbol(_ d: SimulatorDevice) -> String {
        let t = d.deviceType.lowercased() + d.name.lowercased()
        if t.contains("ipad") { return "ipad" }
        if t.contains("watch") { return "applewatch" }
        if t.contains("tv") { return "appletv" }
        if t.contains("vision") { return "visionpro" }
        return "iphone"
    }

    private let info = """
        Every simulator with its runtime, size and memory. Shutting one down is safe: its apps \
        and data stay, and it boots again next time you run. Runtime sizes are the disk images \
        as Xcode reports them; the simulators' shared dyld cache is under Caches & Toolchains.

        Erase, remove and runtime plans show what they return and which devices a runtime \
        removal would break. They run through Xcode's own simctl after a fresh check, and \
        cannot be put back: Xcode makes devices again and downloads runtimes again.
        """
}

// MARK: - Dev Processes

struct DevProcessesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ActionStore.self) private var actions
    @Environment(DevStore.self) private var dev
    @State private var confirm: DevProcess?
    @State private var forceCandidate: DevProcess?
    @State private var picked: Set<Int32> = []
    @State private var working: Int32?
    private let accent = AppModule.devProcesses.accent

    var body: some View {
        let procs = dev.processes
        let groups = Dictionary(grouping: procs, by: \.groupKey)
            .map { (key: $0.key, items: $0.value, memory: $0.value.reduce(0) { $0 + $1.memory }) }
            .sorted { $0.memory > $1.memory }
        DevPage(module: .devProcesses, part: .processes, info: info, loading: "Reading running processes…") {
            countTile("Servers", procs.filter { $0.kind == .server }.count, symbol: "network", tint: accent.color)
            countTile("Orphaned", procs.filter { $0.kind == .orphan }.count, symbol: "questionmark.circle.fill",
                      tint: Palette.tier(.review))
            byteTile("Memory", procs.reduce(0) { $0 + $1.memory }, symbol: "memorychip.fill", tint: AccentHue.performance.color)
        } content: {
            if procs.isEmpty {
                StateView(.empty, symbol: AppModule.devProcesses.symbol, accent: accent, title: "No dev processes running")
            }
            ForEach(groups, id: \.key) { g in
                DevCard(title: g.key, count: g.items.count) {
                    Text(Formats.size(g.memory)).font(.caption.monospacedDigit()).foregroundStyle(Palette.secondaryText)
                } rows: {
                    ForEach(g.items.sorted { $0.memory > $1.memory }) { row($0) }
                }
            }
        } bar: {
            let chosen = procs.filter { picked.contains($0.row.pid) && $0.protectedReason == nil }
            DevPlanBar(summary: chosen.isEmpty ? nil : "\(Formats.size(chosen.reduce(0) { $0 + $1.memory })) · \(Formats.count(chosen.count, "process", "processes"))",
                       action: "Quit", symbol: "xmark.circle", clear: { picked = [] },
                       plan: { quitPlan(chosen) }, showsLock: false)
        }
        .confirmationDialog("Quit \(confirm?.tool ?? "")?", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { p in
            Button("Quit \(p.tool)") { quit(p, force: false) }
            Button("Cancel", role: .cancel) {}
        } message: { p in
            Text(quitMessage(p))
        }
        .confirmationDialog("\(forceCandidate?.tool ?? "") is still running", isPresented: Binding(
            get: { forceCandidate != nil }, set: { if !$0 { forceCandidate = nil } }), presenting: forceCandidate) { p in
            Button("Force Quit", role: .destructive) { quit(p, force: true) }
            Button("Leave It Running", role: .cancel) {}
        } message: { p in
            Text("It did not stop when asked. Force quitting ends process \(p.row.pid) at once; anything it had not saved is lost.")
        }
    }

    private func quitPlan(_ chosen: [DevProcess]) -> ActionPlan {
        ActionPlan(module: .devProcesses, kind: .live, verb: "Quit", symbol: "xmark.circle",
                   title: "Quit \(Formats.count(chosen.count, "process", "processes"))",
                   subtitle: "Each is asked to stop, the way Terminal's Control-C does.",
                   lines: chosen.map { p in
                       ActionLine(id: String(p.row.pid), title: p.tool,
                                  detail: "Process \(p.row.pid)" + (p.ports.isEmpty ? "" : " · port \(p.ports.map(String.init).joined(separator: ", "))"),
                                  bytes: p.memory, symbol: kindSymbol(p.kind))
                   },
                   measure: "memory", doneVerb: "Quit",
                   note: "Anything a process had not saved is lost. One that does not stop is left running and listed.",
                   perform: { line in
                       guard let p = chosen.first(where: { String($0.row.pid) == line.id }) else { return .skipped("it is no longer listed") }
                       let stillRunning = await dev.quit(p)
                       picked.remove(p.row.pid)
                       return stillRunning ? .skipped("it did not stop when asked. Its row offers Force Quit.") : .done("Quit")
                   },
                   next: ActionNext(label: "Performance", symbol: "gauge.with.dots.needle.67percent") { model.selection = .performance },
                   refresh: { dev.refresh(.processes) })
    }

    private func quitMessage(_ p: DevProcess) -> String {
        var s = "Process \(p.row.pid) is asked to stop and gives back about \(Formats.size(p.memory))."
        if !p.ports.isEmpty { s += " Port \(p.ports.map(String.init).joined(separator: ", ")) closes." }
        if let app = p.app, p.appIsOpen { s += " It belongs to \(app), which is open." }
        return s
    }

    private func quit(_ p: DevProcess, force: Bool) {
        working = p.row.pid
        Task {
            let stillRunning = await dev.quit(p, force: force)
            working = nil
            if stillRunning && !force { forceCandidate = p }
        }
    }

    private func row(_ p: DevProcess) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ListRow(p.command) {
                SymbolBadge(symbol: kindSymbol(p.kind), accent: accent, size: 28)
            } subtitle: {
                Text(line(p))
            } trailing: {
                Badge(p.kind.rawValue, tint: p.kind == .orphan ? Palette.tier(.review) : nil)
                if let reason = p.protectedReason {
                    DevTierBadge(tier: .protected, reason: reason + ". Quit it from the app.")
                } else {
                    DevTierBadge(tier: .yourCall, reason: "Quitting stops it; anything it had not saved is lost")
                }
                SizeText(p.memory)
                if working == p.row.pid {
                    ProgressView().controlSize(.small).frame(width: 52)
                } else if p.protectedReason == nil {
                    // A helper of an open app is protected: no Quit here, the app owns it.
                    Button("Quit") { confirm = p }
                        .buttonStyle(.action(.secondary, .small))
                        .fixedSize()
                        .help("Ask it to stop. You confirm first.")
                }
                PlanTick(on: picked.contains(p.row.pid), protectedReason: p.protectedReason) {
                    if !picked.insert(p.row.pid).inserted { picked.remove(p.row.pid) }
                }
            }
            if !p.evidence.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(p.evidence, id: \.self) { e in
                        Label(e, systemImage: "checkmark").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                            .labelStyle(.titleAndIcon)
                    }
                }
                .padding(.leading, Spacing.m + 40)
                .padding(.bottom, Spacing.s)
            }
        }
    }

    private func line(_ p: DevProcess) -> String {
        var parts = ["pid \(p.row.pid)"]
        if !p.ports.isEmpty { parts.append(p.ports.map { ":\($0)" }.joined(separator: " ")) }
        let up = Date().timeIntervalSince1970 - p.row.started
        parts.append("up \(uptime(up))")
        if let dir = p.workingDirectory { parts.append(Formats.path(dir)) }
        if let app = p.app { parts.append(p.appIsOpen ? "\(app) is open" : "from \(app)") }
        return parts.joined(separator: " · ")
    }

    private func uptime(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 3600 { return "\(Int(s / 60)) min" }
        if s < 48 * 3600 { return "\(Int(s / 3600)) h" }
        return "\(Int(s / 86_400)) days"
    }

    private func kindSymbol(_ k: DevProcess.Kind) -> String {
        switch k {
        case .server: "network"
        case .orphan: "questionmark.circle"
        case .idle: "moon.zzz"
        }
    }

    private let info = """
        Dev servers holding ports, helpers whose terminal or app is gone, and processes idle for \
        a day. Only your own processes are read.

        A process counts as orphaned only when every sign agrees; the signs are listed under it. \
        Quit asks it to stop and offers Force Quit if it does not. Nothing stops without your click.
        """
}

// MARK: - Models

struct ModelsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ActionStore.self) private var actions
    @Environment(DevStore.self) private var dev
    private let accent = AppModule.models.accent

    var body: some View {
        @Bindable var dev = dev
        let models = dev.models
        let bySource = Dictionary(grouping: models, by: \.source).sorted { $0.value.reduce(0) { $0 + $1.size } > $1.value.reduce(0) { $0 + $1.size } }
        DevPage(module: .models, part: .models, info: info, loading: "Looking for models…") {
            countTile("Models", models.count, symbol: "cube.fill", tint: accent.color)
            byteTile("Size", models.reduce(0) { $0 + $1.size }, symbol: "internaldrive.fill", tint: AccentHue.spaceMap.color)
            byteTile("Duplicated", dev.duplicates.reduce(0) { $0 + $1.reclaimable }, symbol: "square.on.square",
                     tint: Palette.tier(.review))
        } content: {
            if models.isEmpty {
                StateView(.empty, symbol: AppModule.models.symbol, accent: accent, title: "No local models found",
                          detail: "Ollama, LM Studio, Hugging Face, Whisper, GPT4All, Jan and Fluid are checked.")
            }
            if !dev.duplicates.isEmpty {
                DevCard("Duplicates", count: dev.duplicates.count) {
                    ForEach(dev.duplicates) { d in
                        ListRow(d.members.first?.name ?? "Model") {
                            SymbolBadge(symbol: "square.on.square", accent: accent, size: 28)
                        } subtitle: {
                            Text(d.members.map { "\($0.source.rawValue) \(Formats.size($0.size))" }.joined(separator: " · "))
                        } trailing: {
                            Badge(d.kind.rawValue)
                            DevTierBadge(tier: .yourCall, reason: "Keeping one copy frees the rest; check which tool still needs it")
                            SizeText(d.reclaimable)
                        }
                        .help(d.members.map { Formats.path($0.path.path) }.joined(separator: "\n"))
                    }
                }
            }
            ForEach(bySource, id: \.key) { source, items in
                DevCard(source.rawValue, count: items.count) {
                    ForEach(items.sorted { $0.size > $1.size }) { m in
                        let on = dev.modelSelection.contains(m.id)
                        ListRow(m.name, selected: on) {
                            FileIcon(path: m.path.path, size: 28)
                        } subtitle: {
                            Text([m.format, m.lastUsed.map { "used \(Formats.relative($0))" } ?? "use unknown",
                                  Formats.path(m.path.path)].compactMap { $0 }.joined(separator: " · "))
                        } trailing: {
                            if let note = m.removalNote {
                                DevTierBadge(tier: .protected, reason: "Its weights are shared with other tags. \(note).")
                            } else {
                                DevTierBadge(tier: .yourCall, reason: "Downloading it again can take a long time")
                            }
                            SizeText(m.size)
                            PlanTick(on: on, protectedReason: m.removalNote) {
                                if !dev.modelSelection.insert(m.id).inserted { dev.modelSelection.remove(m.id) }
                            }
                        }
                    }
                }
            }
        } bar: {
            let bytes = models.filter { dev.modelSelection.contains($0.id) }.reduce(0) { $0 + $1.size }
            DevPlanBar(summary: dev.modelSelection.isEmpty ? nil : "\(Formats.size(bytes)) · \(Formats.count(dev.modelSelection.count, "model"))",
                       action: "Remove", clear: { dev.modelSelection = [] },
                       plan: {
                           // Only copies that can go by path, and never one whose weights a kept
                           // model still uses (Ollama tags share blobs: `ollama rm` only).
                           let ticked = models.filter { dev.modelSelection.contains($0.id) }
                           let ids = Set(ticked.map(\.id))
                           let picked = ticked.filter { dev.modelRefusal($0, picked: ids) == nil }
                           let held = ticked.count - picked.count
                           return ActionPlan(module: .models, kind: .removal, verb: "Remove", symbol: "trash",
                                             title: "Remove \(Formats.count(picked.count, "model"))",
                                             subtitle: "Downloaded models can be fetched again by the tool that got them.",
                                             lines: picked.map { m in
                                                 ActionLine(id: m.id, title: m.name, detail: Formats.path(m.path.path), bytes: m.size, path: m.path.path)
                                             },
                                             doneVerb: "Removed",
                                             note: "Goes to the Trash, where you can put it back."
                                                 + (held > 0 ? " \(Formats.count(held, "model")) stay: their weights are shared with a model you keep." : ""),
                                             deleteNote: "Deleted for good. The tool that got it can download it again."
                                                 + (held > 0 ? " \(Formats.count(held, "model")) stay: their weights are shared with a model you keep." : ""),
                                             next: ActionNext(label: "What Grew", symbol: "chart.line.uptrend.xyaxis") { model.selection = .whatGrew })
                               .pickedByHand(refresh: { dev.refresh(.models) })
                       })
        }
    }

    private let info = """
        One library of the AI models on this Mac, whichever tool downloaded them, with size and \
        when each was last used.

        Duplicates are the same weights in two places, or the same model kept by two tools; tags \
        that share one file count once. Ollama models are removed with `ollama rm`, not from \
        here. Downloading a model again can take a long time, so nothing here is ever ticked for you.
        """
}

// MARK: - What Grew

struct WhatGrewScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var model
    @Environment(ActionStore.self) private var actions
    @Environment(DiskMapStore.self) private var map
    @Environment(DevStore.self) private var dev
    @State private var sinceIndex = 0
    private let accent = AppModule.whatGrew.accent
    private var history = DiskHistory.shared

    var body: some View {
        let snaps = rootSnapshots
        let indexing = map.phase == .indexing
        ScanStage(scanning: indexing) {
            ScanScene(module: .whatGrew, motif: .rings, title: "Taking a snapshot…",
                      detail: "Measuring every folder in your home folder, to compare with last time.",
                      counters: [.init(label: "Folders", value: map.progress.folders.formatted()),
                                 .init(label: "Size so far", value: Formats.size(map.progress.bytes))],
                      cancel: { map.cancel() })
        } results: {
        VStack(spacing: 0) {
            ModuleHeader(module: .whatGrew, subtitle: subtitle(snaps), info: info, active: indexing) {
                if snaps.count >= 2, let report {
                    byteTile(report.usedDelta >= 0 ? "Grew" : "Shrank", abs(report.usedDelta),
                             symbol: report.usedDelta >= 0 ? "arrow.up.right" : "arrow.down.right",
                             tint: accent.color)
                    byteTile("Top grower", report.growers.first?.delta ?? 0, symbol: "chart.line.uptrend.xyaxis",
                             tint: AccentHue.spaceMap.color)
                    if let days = DiskForecast.daysUntilFull(snaps) {
                        countTile("Until full", Int(days.rounded()), unit: "days", symbol: "hourglass", tint: Palette.tier(.review))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Layout.page)
            .padding(.top, Spacing.s)
            .padding(.bottom, Layout.gutter)
            if snaps.count < 2 {
                ModuleStatus(module: .whatGrew, title: snaps.isEmpty ? "No history yet" : "One snapshot so far",
                             detail: snaps.isEmpty ? "Each map of your home folder keeps a small record of folder sizes."
                                 : "Growth shows after the next map of your home folder.",
                             kind: .empty)
            } else if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.gutter) {
                        HStack {
                            Picker("Since", selection: $sinceIndex) {
                                ForEach(Array(snaps.dropLast().enumerated().reversed()), id: \.offset) { i, s in
                                    Text(Formats.relative(s.date)).tag(i)
                                }
                            }
                            .fixedSize()
                            .controlSize(.small)
                            Spacer()
                        }
                        changes("Grew", report.growers, up: true)
                        let projects = report.byProject(roots: dev.roots.projectRoots.map(\.path)).filter { $0.delta != 0 }
                        if !projects.isEmpty { changes("By project", projects, up: true) }
                        if !report.shrinkers.isEmpty { changes("Shrank", report.shrinkers, up: false) }
                    }
                    .padding(.horizontal, Layout.page)
                    .padding(.bottom, Layout.actionBarClearance)
                }
                .scrollEdgeEffectStyle(.hard, for: .bottom)
            }
        }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !indexing {
                FloatingActionBar {
                    if snaps.count >= 2, let top = report?.growers.first {
                        Button("Reveal Top Grower", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: top.path)])
                        }
                        .buttonStyle(.action(.secondary, .large))
                    }
                } trailing: {
                    if snaps.count >= 2 {
                        Button("Open Space Map", systemImage: "chart.pie") { model.selection = .spaceMap }
                            .buttonStyle(.action(.secondary, .large))
                    }
                    Button(snaps.isEmpty ? "Take First Snapshot" : "Take Snapshot", systemImage: "camera.metering.center.weighted") {
                        map.start(.home)
                    }
                    .buttonStyle(.action(.primary, .large))
                    .help("Map the home folder and keep a record of folder sizes")
                }
            }
        }
        .moduleAccent(accent)
        .ambience("whatGrew", accent: accent, state: indexing ? .scanning : .done)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolbarIcon {
                Button { map.start(.home) } label: { Label("Take Snapshot", systemImage: "camera.metering.center.weighted") }
                    .disabled(indexing)
                    .help("Map the home folder and keep a record of folder sizes")
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .onAppear { sinceIndex = max(0, rootSnapshots.count - 2) }
    }

    private var rootSnapshots: [DiskSnapshot] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let homeSnaps = history.snapshots(for: home)
        return (homeSnaps.isEmpty ? history.snapshots(for: "/") : homeSnaps).sorted { $0.date < $1.date }
    }

    private var report: GrowthReport? {
        let snaps = rootSnapshots
        guard snaps.count >= 2, let last = snaps.last else { return nil }
        let from = snaps[min(max(0, sinceIndex), snaps.count - 2)]
        return GrowthReport.diff(from, last)
    }

    private func subtitle(_ snaps: [DiskSnapshot]) -> String? {
        guard let last = snaps.last else { return nil }
        return "\(Formats.count(snaps.count, "snapshot")) · latest \(Formats.relative(last.date))"
    }

    private func changes(_ title: String, _ list: [FolderChange], up: Bool) -> some View {
        DevCard(title, count: list.count) {
            ForEach(list.prefix(25)) { c in
                ListRow(URL(fileURLWithPath: c.path).lastPathComponent) {
                    FileIcon(path: c.path, size: 28)
                } subtitle: {
                    Text("\(Formats.path(c.path)) · now \(Formats.size(c.after))")
                } trailing: {
                    Text("\(c.delta >= 0 ? "+" : "−")\(Formats.size(abs(c.delta)))")
                        .font(Typography.size)
                        .foregroundStyle(up ? AnyShapeStyle(accent.text(dark: colorScheme == .dark)) : AnyShapeStyle(.secondary))
                }
            }
        }
    }

    private let info = """
        After each map of your home folder or disk, Macnolia keeps a small record of folder sizes \
        (a few hundred KB in Application Support, thinned as it ages). This screen compares two of \
        them so you see what grew, not just what is big.

        The forecast appears once there is enough history to show a trend.
        """
}

// MARK: - Smart Dev Clean

struct SmartDevCleanScreen: View {
    @Environment(DevStore.self) private var dev
    @Environment(ScanStore.self) private var scan
    @Environment(AppModel.self) private var model
    private let accent = AppModule.smartDevClean.accent
    @Environment(ActionStore.self) private var actions

    private var started: Bool { DevStore.Part.allCases.contains { dev.phase($0) != .idle } }
    private var allDone: Bool { DevStore.Part.allCases.allSatisfy { dev.phase($0) == .done } }

    var body: some View {
        let plan = dev.plan(scan: scan)
        let checked = DevStore.Part.allCases.filter { dev.phase($0) == .done }
        ScanStage(scanning: started && !allDone) {
            ScanScene(module: .smartDevClean, motif: .sweep, title: "Checking every Dev module…",
                      detail: "Caches, projects, worktrees, simulators, processes and models, in one plan.",
                      counters: [.init(label: "Checked", value: "\(checked.count) of \(DevStore.Part.allCases.count)")],
                      progress: Double(checked.count) / Double(DevStore.Part.allCases.count),
                      accessory: AnyView(partGrid))
        } results: {
        VStack(spacing: 0) {
            ModuleHeader(module: .smartDevClean, subtitle: nil, info: info, active: dev.anyWorking) {
                if allDone {
                    byteTile("Safe", plan.disk(.safe), symbol: "checkmark.shield.fill", tint: Palette.tier(.safe))
                    byteTile("Your call", plan.disk(.yourCall), symbol: "hand.raised.fill", tint: Palette.tier(.review))
                    byteTile("Memory", plan.memory(), symbol: "memorychip.fill", tint: AccentHue.performance.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Layout.page)
            .padding(.top, Spacing.s)
            .padding(.bottom, Layout.gutter)
            if !started {
                ModuleStatus(module: .smartDevClean, title: "Check every Dev module at once",
                             detail: "Caches, projects, worktrees, simulators, processes and models.", kind: .empty) {
                    Button("Scan", systemImage: "sparkle.magnifyingglass") { dev.refreshAll(scan: scan) }
                        .buttonStyle(.action(.primary, .large))
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.gutter) {
                        ForEach(DevPlan.Tier.allCases, id: \.self) { tier in
                            let lines = plan.lines(tier)
                            if !lines.isEmpty { tierCard(tier, lines) }
                        }
                        if plan.lines.isEmpty {
                            StateView(.empty, symbol: AppModule.smartDevClean.symbol, accent: accent, title: "Nothing to suggest")
                        }
                    }
                    .padding(.horizontal, Layout.page)
                    .padding(.bottom, Layout.actionBarClearance)
                }
                .scrollEdgeEffectStyle(.hard, for: .bottom)
            }
        }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if allDone {
                let ticked = plan.lines.filter { dev.devCleanSelection.contains($0.id) }
                DevPlanBar(summary: ticked.isEmpty ? nil
                           : "\(Formats.size(ticked.reduce(0) { $0 + $1.disk })) disk · \(Formats.size(ticked.reduce(0) { $0 + $1.memory })) memory",
                           action: "Clean", symbol: "sparkles", clear: { dev.devCleanSelection = [] },
                           plan: { cleanPlan(ticked) })
            }
        }
        .onChange(of: allDone ? plan.lines.map(\.id) : [], initial: true) {
            if allDone { dev.syncDevClean(plan) }
        }
        .task {
            // The landing screen in front of this one was the user's start.
            if !started { dev.refreshAll(scan: scan) }
        }
        .moduleAccent(accent)
        .ambience("smartDevClean", accent: accent, state: dev.anyWorking ? .scanning : (allDone ? .done : .idle))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolbarIcon {
                Button { dev.refreshAll(scan: scan) } label: { Label("Scan Again", systemImage: "arrow.clockwise") }
                    .disabled(dev.anyWorking || !started)
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    /// Only the ticked lines, Safe first, largest first; a line that acts on folders becomes
    /// one plan line per folder, each at its own path.
    /// Every line runs its own module's way: folders to the Trash (projects and worktrees asked
    /// git again right before), simulators through simctl after a fresh read, processes asked to
    /// quit. A cache line Smart Dev Clean cannot run by path is left out and named in the note.
    private func cleanPlan(_ ticked: [DevPlan.Line]) -> ActionPlan {
        let lines = ticked.sorted { ($0.tier == .safe ? 0 : 1, -$0.disk) < ($1.tier == .safe ? 0 : 1, -$1.disk) }
        var steps: [String: DevStore.Step] = [:]
        var leftOut: [DevPlan.Line] = []
        var actionLines: [ActionLine] = []
        for l in lines {
            let detail = "\(l.origin.rawValue) · \(l.tier.rawValue) · \(l.detail)"
            if l.folders.isEmpty {
                guard let step = dev.devCleanStep(l, folder: nil) else { leftOut.append(l); continue }
                steps[l.id] = step
                actionLines.append(ActionLine(id: l.id, title: l.title, detail: detail, bytes: l.disk, symbol: module(l.origin).symbol))
                continue
            }
            var any = false
            for f in l.folders {
                guard let step = dev.devCleanStep(l, folder: f) else { continue }
                let id = "\(l.id)|\(f.path)"
                steps[id] = step
                any = true
                actionLines.append(ActionLine(id: id, title: l.folders.count == 1 ? l.title : "\(l.title) · \((f.path as NSString).lastPathComponent)",
                                              detail: detail, bytes: f.bytes, path: f.path, symbol: module(l.origin).symbol))
            }
            if !any { leftOut.append(l) }
        }
        let run = DevTrashRun()
        var note = "Uncommitted or unpushed work, worktrees with ignored local files (like .env) and folders git tracks never appear, and projects and worktrees are checked again right before they move. Folders go to the Trash; put them back from Settings › Cleaning. Removed simulators and runtimes cannot be put back."
        var deleteNote = "Uncommitted or unpushed work, worktrees with ignored local files (like .env) and folders git tracks never appear, and projects and worktrees are checked again right before they go. Everything is deleted for good, so the space comes back now."
        if !leftOut.isEmpty {
            let more = " Not in this run: \(ListFormatter.localizedString(byJoining: leftOut.map(\.title))). Clean these from Smart Scan."
            note += more
            deleteNote += more
        }
        return ActionPlan(module: .smartDevClean, kind: .removal, verb: "Clean", symbol: "sparkles",
                          title: "Clean \(Formats.count(lines.count - leftOut.count, "line"))",
                          subtitle: "The lines you ticked from every Dev module. Safe lines first.",
                          lines: actionLines,
                          doneVerb: "Cleaned",
                          note: note,
                          deleteNote: deleteNote,
                          perform: { line in
                              guard let step = steps[line.id] else { return .skipped("it is no longer in the plan") }
                              return await dev.perform(step, line: line, run: run)
                          },
                          next: ActionNext(label: "What Grew", symbol: "chart.line.uptrend.xyaxis") { model.selection = .whatGrew },
                          refresh: { dev.refreshAll(scan: scan) })
    }

    private var partGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 230), spacing: Spacing.s)], spacing: Spacing.s) {
            ForEach(DevStore.Part.allCases) { part in
                let phase = dev.phase(part)
                HStack(spacing: Spacing.s) {
                    Image(systemName: phase == .done ? "checkmark.circle.fill" : part.module.symbol)
                        .foregroundStyle(phase == .done ? AnyShapeStyle(AccentHue.success.color) : AnyShapeStyle(.tint))
                        .symbolEffect(.pulse, isActive: phase == .working)
                        .contentTransition(.symbolEffect(.replace))
                    Text(part.module.title).font(.system(size: 12.5, weight: .medium))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s + 2)
                .surface(.inset)
            }
        }
        .frame(maxWidth: 720)
    }

    private func tierCard(_ tier: DevPlan.Tier, _ lines: [DevPlan.Line]) -> some View {
        DevCard(title: tier.rawValue, count: lines.count) {
            Text("\(Formats.size(lines.reduce(0) { $0 + $1.disk }))").font(.caption.monospacedDigit()).foregroundStyle(Palette.secondaryText)
        } rows: {
            ForEach(lines.sorted { $0.disk > $1.disk }) { line in
                let on = dev.devCleanSelection.contains(line.id)
                ListRow(line.title, selected: on) {
                    SymbolBadge(symbol: module(line.origin).symbol, accent: module(line.origin).accent, size: 28)
                } subtitle: {
                    Text("\(line.origin.rawValue) · \(line.why)").lineLimit(1)
                } trailing: {
                    if line.memory > 0 {
                        Label(Formats.size(line.memory), systemImage: "memorychip").font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Palette.secondaryText)
                    }
                    SizeText(line.disk, dimmed: line.disk == 0)
                    Button { model.selection = module(line.origin) } label: { Image(systemName: "arrow.right") }
                        .buttonStyle(.action(.tertiary, .small))
                        .help("Open \(line.origin.rawValue)")
                    PlanTick(on: on, protectedReason: nil) { dev.toggleDevClean(line.id) }
                }
                .help(line.detail)
            }
        }
    }

    func module(_ o: DevPlan.Origin) -> AppModule {
        switch o {
        case .caches: .developerAI
        case .projects: .projects
        case .worktrees: .worktrees
        case .simulators: .simulators
        case .processes: .devProcesses
        case .models: .models
        }
    }

    private let info = """
        Runs every Dev module at once and puts what they found into one plan. Safe lines rebuild \
        themselves; Your call lines cost a download, a rebuild or a decision.

        Safe lines start ticked; Your call lines wait for your tick. Uncommitted or unpushed work, \
        worktrees with ignored local files (like .env) and folders git tracks never appear, and \
        projects keep their source, settings and secrets. Each line opens the module it came from.
        """
}

