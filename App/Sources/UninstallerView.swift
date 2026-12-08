import CleanerCore
import DesignSystem
import QuickLook
import ScanEngine
import SwiftUI

/// Uninstaller: an app with everything it keeps around the system, and the files of apps that
/// are already gone. Review only; removal arrives in phase 3. Apps that are part of macOS are
/// never listed.
struct UninstallerScreen: View {
    @Environment(AppsStore.self) private var store
    @Environment(ActionStore.self) private var actions
    @Environment(AppModel.self) private var model
    private let accent = AppModule.uninstaller.accent

    enum Tab: String, CaseIterable { case apps = "Apps", leftovers = "Leftovers" }
    enum Sort: String, CaseIterable { case name = "Name", size = "Size", lastUsed = "Last used" }
    /// One row of filters with counts. The last one shows the files of apps that are gone.
    enum Filter: String, CaseIterable {
        case all = "All", unused = "Not used lately", large = "Large", appStore = "App Store", leftovers = "Leftovers"
    }

    @State private var filter: Filter = Self.launchTab == .leftovers ? .leftovers : .all
    private var tab: Tab { filter == .leftovers ? .leftovers : .apps }
    @State private var sort: Sort = .size
    @State private var search = ""
    @State private var userPicked = false

    static var launchTab: Tab { ProcessInfo.processInfo.arguments.contains("--uninstaller-tab=leftovers") ? .leftovers : .apps }

    var body: some View {
        @Bindable var store = store
        ScanStage(scanning: store.phase != .done) {
            ScanScene(module: .uninstaller, motif: .apps, title: "Listing your apps…",
                      detail: "Each app with the support files, caches and preferences it keeps around your Mac.",
                      counters: [.init(label: "Apps found", value: store.apps.count.formatted())])
        } results: {
            VStack(spacing: 0) {
                ModuleHeader(module: .uninstaller,
                             subtitle: nil,
                             info: info, active: store.phase == .listing || store.leftoversPhase == .listing) {
                    countTile("Apps", store.userApps.count, symbol: "app.fill", tint: accent.color)
                    byteTile("Size", store.userApps.reduce(0) { $0 + ($1.size ?? 0) }, symbol: "internaldrive.fill",
                             tint: AccentHue.spaceMap.color)
                    countTile("Leftover sets", store.leftovers.count, symbol: "tray.full.fill", tint: Palette.tier(.review))
                }
                .padding(.horizontal, Layout.page)
                .padding(.top, Spacing.s)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    SegmentedControl("Show", selection: $filter,
                                     segments: Filter.allCases.map { Segment($0, title($0)) },
                                     size: .small)
                    if tab == .apps {
                        HStack(spacing: Layout.gutter) {
                            Text("\(Formats.count(sortedApps.count, "app")) · \(Formats.size(sortedApps.reduce(0) { $0 + ($1.size ?? 0) }))")
                                .font(Typography.cardDetail.monospacedDigit())
                                .foregroundStyle(FlowText.detail)
                            Spacer()
                            SegmentedControl("Sort", selection: $sort, segments: Sort.allCases.map { Segment($0, $0.rawValue) },
                                             size: .small)
                            TextField("Search apps", text: $search)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 180)
                        }
                    }
                }
                .controlSize(.small)
                .padding(.horizontal, Layout.page)
                .padding(.top, Layout.gutter)
                .padding(.bottom, Layout.gutter)

                if tab == .apps {
                    // The list narrows in a small window; the detail takes the rest and never
                    // pushes the page wider than the window.
                    GeometryReader { geo in
                        HStack(alignment: .top, spacing: Layout.gutter) {
                            appList.frame(width: min(312, max(250, geo.size.width * 0.40)))
                            detail.frame(minWidth: 0, maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, Layout.page)
                    .transition(.opacity)
                } else {
                    LeftoversList().transition(.opacity)
                }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { if store.phase == .done { actionBar } }
        .moduleAccent(accent)
        .ambience("uninstaller", accent: accent, state: store.phase == .listing ? .scanning : .done)
        .quickLookPreview($store.quickLookURL)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolbarIcon {
                Button {
                    if tab == .apps { store.reload() } else { store.reloadLeftovers() }
                } label: { Label("Look Again", systemImage: "arrow.clockwise") }
                    .help("List again")
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task {
            store.load()
            // Wait for sizes too, so the first app picked is the first in the sorted list.
            while store.phase != .done || store.measuring { try? await Task.sleep(for: .milliseconds(200)) }
            if !userPicked, let first = sortedApps.first { store.select(first, byUser: false) } else if let app = store.selected { store.loadRelated(app) }
            if tab == .leftovers { store.loadLeftovers() }
            openLeftoversIfAsked()
        }
        .onChange(of: filter) { _, f in if f == .leftovers { store.loadLeftovers() } }
        .onChange(of: store.showLeftoversRequest) { _, _ in openLeftoversIfAsked() }
    }

    private func openLeftoversIfAsked() {
        guard store.showLeftoversRequest, store.phase == .done else { return }
        store.showLeftoversRequest = false
        filter = .leftovers
        store.reloadLeftovers()
    }

    private let info = """
        Apps: an app with every file it keeps around the system, matched by bundle id, by \
        developer, or (possible matches) by name only. Possible matches are never ticked for you. \
        Apps that are part of macOS are not listed.

        Leftovers: files named after an app id that no installed app uses and macOS no longer \
        knows, of a kind only an app creates (containers, preferences, saved state). Apple's own \
        files are never listed. Nothing is ticked for you.

        Login items registered through System Settings are not listed yet; launch agents and \
        helpers are.
        """

    // MARK: Apps

    private func matches(_ app: InstalledApp, _ filter: Filter) -> Bool {
        switch filter {
        case .all, .leftovers: true
        case .unused: (app.lastUsed ?? .distantPast) < Date.now.addingTimeInterval(-90 * 86_400)
        case .large: (app.size ?? 0) >= 1_000_000_000
        case .appStore: app.source == .appStore
        }
    }

    /// "Large 9". Leftovers are only counted once that list has been looked at, since looking
    /// reads other apps' folders.
    private func title(_ filter: Filter) -> String {
        filter == .leftovers && store.leftoversPhase != .done ? filter.rawValue : "\(filter.rawValue) \(count(filter))"
    }

    private func count(_ filter: Filter) -> Int {
        filter == .leftovers ? store.leftovers.count : store.userApps.filter { matches($0, filter) }.count
    }

    private var sortedApps: [InstalledApp] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let apps = store.userApps.filter { (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)) && matches($0, filter) }
        switch sort {
        case .name: return apps
        // While sizes arrive the list keeps its name order, so rows don't move under the
        // cursor; it sorts by size once measuring ends.
        case .size: return store.measuring ? apps : apps.sorted { ($0.size ?? -1) > ($1.size ?? -1) }
        case .lastUsed: return apps.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    private var appList: some View {
        ScrollView {
            LazyVStack(spacing: Layout.rowGap) {
                ForEach(sortedApps) { app in
                    AppListRow(app: app, selected: store.selectedPath == app.path)
                        .onTapGesture {
                            userPicked = true
                            animate(Motion.settle) { store.select(app) }
                        }
                }
            }
            .padding(Spacing.xs)
            .padding(.bottom, Layout.actionBarClearance)
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .surface(.panel)
    }

    @ViewBuilder private var detail: some View {
        if let app = store.selected {
            AppDetail(app: app).id(app.path)
        } else {
            StateView(.empty, symbol: AppModule.uninstaller.symbol, accent: accent, title: "No app selected")
                .frame(maxHeight: .infinity)
        }
    }

    // MARK: Action bar

    private var actionBar: some View {
        let lines = tickedLines
        return FloatingActionBar {
            HStack(spacing: Spacing.s) {
                CleaningOffBadge(locked: !CleanStore.handPickedEnabled, trashOnly: true, module: .uninstaller)
                if tab == .apps, let app = store.selected {
                    let t = store.tickedTotal(for: app)
                    SelectionCapsule(text: "\(t.count) ticked · \(Formats.size(t.bytes))\(t.unmeasured > 0 ? " + \(t.unmeasured) unmeasured" : "")")
                } else if tab == .leftovers {
                    SelectionCapsule(text: "\(store.leftoverTicks.count) ticked · \(Formats.size(store.leftoverTickedBytes))")
                }
            }
        } trailing: {
            if let app = store.selected, tab == .apps {
                Button("Reveal", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)]) }
                    .buttonStyle(.action(.secondary, .large))
                    .help("Show \(app.name) in Finder")
            }
            Button(tab == .apps ? "Uninstall…" : "Move to Trash…", systemImage: "trash") {
                actions.present(plan(lines))
            }
            .buttonStyle(.action(.primary, .large))
            .disabled(lines.isEmpty)
            .help(lines.isEmpty ? "Tick what you want to remove" : "Review what goes before it goes")
        }
    }

    private var tickedLines: [ActionLine] {
        func line(_ path: String, _ bytes: Int64?, owner: String? = nil) -> ActionLine {
            ActionLine(id: path, title: (path as NSString).lastPathComponent, detail: Formats.path(path), bytes: bytes, path: path,
                       ownerBundleID: owner)
        }
        if tab == .leftovers {
            return store.leftovers.flatMap { set in
                set.files.filter { store.leftoverTicks.contains($0.path) }.map { line($0.path, $0.size, owner: AppsStore.owner(of: $0, ids: [set.bundleID])) }
            }
        }
        guard let app = store.selected else { return [] }
        var lines: [ActionLine] = []
        if store.isTicked(app.path) { lines.append(line(app.path, app.size)) }
        lines += (store.related[app.path] ?? []).filter { store.isTicked($0.path) }
            .map { line($0.path, $0.size, owner: AppsStore.owner(of: $0, ids: app.bundleIDs)) }
        return lines
    }

    private func plan(_ lines: [ActionLine]) -> ActionPlan {
        let app = tab == .apps ? store.selected : nil
        // Without the app bundle ticked this removes files only; the app stays installed.
        let bundleTicked = app.map { store.isTicked($0.path) } ?? false
        let title: String = if let app {
            bundleTicked ? "Uninstall \(app.name)" : "Remove \(Formats.count(lines.count, "file")) of \(app.name)"
        } else {
            "Move \(Formats.count(lines.count, "leftover")) to the Trash"
        }
        let subtitle = app == nil ? "Files of apps that are already gone."
            : bundleTicked ? "The app and the files it keeps that you ticked." : "Only the files you ticked. The app stays installed."
        return ActionPlan(module: .uninstaller, kind: .removal, verb: app == nil ? "Move to Trash" : "Uninstall", symbol: "trash",
                          title: title,
                          subtitle: subtitle,
                          lines: lines, doneVerb: app == nil ? "Moved to the Trash" : "Uninstalled",
                          note: "Goes to the Trash with everything the app keeps in its own folders, documents included. You can put it back. The app must be quit first.",
                          deleteNote: "Deleted for good with everything the app keeps in its own folders, documents and databases included. It cannot be put back. The app must be quit first.",
                          next: ActionNext(label: "Check for Updates", symbol: "arrow.triangle.2.circlepath") { model.selection = .updater })
                          .pickedByHand { [store] in store.forgetGone() }
    }
}

private struct AppListRow: View {
    let app: InstalledApp
    let selected: Bool

    var body: some View {
        ListRow(app.name, selected: selected) {
            FileIcon(path: app.path, size: 28)
        } subtitle: {
            Text(lastUsed).help(app.lastUsed.map(Formats.absolute) ?? "")
        } trailing: {
            if let size = app.size { SizeText(size, dimmed: true) } else { ProgressView().controlSize(.mini) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var lastUsed: String {
        let version = app.version.isEmpty ? "" : " · Version \(app.version)"
        guard let d = app.lastUsed else { return "Never opened" + version }
        return "Opened " + Formats.relative(d) + version
    }
}

private struct AppDetail: View {
    @Environment(AppsStore.self) private var store
    let app: InstalledApp
    /// Sections whose empty (0-byte) files are shown.
    @State private var showEmpty: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.m) {
                header
                if store.loadingRelated.contains(app.path) || store.related[app.path] == nil {
                    HStack(spacing: Spacing.s) { ProgressView().controlSize(.small); Text("Finding its files…") }
                        .font(.system(size: 12.5)).foregroundStyle(Palette.secondaryText)
                        .padding(Spacing.m)
                } else {
                    // Grouped by label, like every other list: what is safe to remove with the
                    // app, what is the person's call, and what stays (each with its reason).
                    let files = store.related[app.path] ?? []
                    section(SafetyTier.safe.title, files.filter { $0.safety == .safe },
                            note: "Made by this app, no use without it")
                    section(SafetyTier.review.title, files.filter { $0.safety == .yourCall },
                            note: "Shared, name-only or holds settings · never ticked")
                    section(SafetyTier.personal.title, files.filter { $0.safety == .protected },
                            note: "Left alone, with the reason")
                    if files.isEmpty {
                        Text("No other files").font(.system(size: 12.5)).foregroundStyle(Palette.secondaryText).padding(Spacing.s)
                    }
                    if !store.canMeasureContainers, files.contains(where: { $0.size == nil }) {
                        Label("Container sizes need Full Disk Access", systemImage: "lock.shield")
                            .font(.caption).foregroundStyle(Palette.secondaryText)
                    }
                }
            }
            .padding(.bottom, Layout.actionBarClearance)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            Toggle("", isOn: Binding(get: { store.isTicked(app.path) }, set: { _ in store.toggle(app.path) }))
                .toggleStyle(.checkbox).labelsHidden()
                .accessibilityLabel("Tick \(app.name)")
            FileIcon(path: app.path, size: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                Text("\(app.displayVersion) · \(app.bundleID)").font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                // In a narrow pane the team id goes first, then the architectures, so the
                // header never pushes the pane wider than the window.
                ViewThatFits(in: .horizontal) {
                    badges(team: true, architectures: true)
                    badges(team: false, architectures: true)
                    badges(team: false, architectures: false)
                }
                // Last opened is already in the list row beside this pane; not repeated here.
            }
            .layoutPriority(1)
            Spacer(minLength: Spacing.s)
            VStack(alignment: .trailing, spacing: 2) {
                Text(app.size.map(Formats.size) ?? "Measuring…").font(Typography.size).fixedSize()
                Text("the app itself").font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText)
                Button { store.reveal(app.path) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.action(.tertiary, .small)).help("Reveal in Finder")
            }
        }
        .padding(Spacing.m)
        .solidCard(padding: 0)
    }

    private func badges(team: Bool, architectures: Bool) -> some View {
        HStack(spacing: 6) {
            Badge(app.source.title)
            if architectures { ForEach(app.architectures, id: \.self) { Badge($0) } }
            if team, let id = app.teamID {
                Text("Team \(id)").font(.system(size: 10)).foregroundStyle(Palette.tertiaryText)
                    .lineLimit(1).fixedSize()
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func section(_ title: String, _ files: [RelatedFile], note: String, warn: Bool = false) -> some View {
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                SectionHeader(title, count: files.count) {
                    Text(note)
                        .font(.system(size: 11.5)).foregroundStyle(FlowText.faint)
                        .lineLimit(1)
                    Text(Formats.size(files.reduce(0) { $0 + ($1.size ?? 0) }))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlowText.detail)
                }
                .help(note)
                if warn {
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Palette.tier(.review))
                        .padding(.horizontal, Spacing.xs)
                }
                // Empty files free nothing: they wait behind one line.
                let empty = files.filter { $0.size == 0 }
                let open = showEmpty.contains(title)
                VStack(spacing: Layout.rowGap) {
                    ForEach(files.filter { $0.size != 0 || open }) {
                        RelatedRow(file: $0, ticked: store.isTicked($0.path)) { store.toggle($0) }
                    }
                    if !empty.isEmpty {
                        Button {
                            withAnimation(Motion.settle) {
                                if open { showEmpty.remove(title) } else { showEmpty.insert(title) }
                            }
                        } label: {
                            Label(open ? "Hide empty files" : "\(Formats.count(empty.count, "empty file")) (0 bytes)",
                                  systemImage: open ? "chevron.up" : "chevron.down")
                        }
                        .buttonStyle(.action(.tertiary, .small))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Spacing.s)
                        .padding(.vertical, 2)
                    }
                }
                .padding(Spacing.xs)
                .surface(.card)
            }
        }
    }
}

struct RelatedRow: View {
    @Environment(AppsStore.self) private var store
    let file: RelatedFile
    let ticked: Bool
    let toggle: (String) -> Void
    @State private var hovering = false

    private var safetyTint: Color {
        switch file.safety {
        case .safe: Palette.tier(.safe)
        case .yourCall: Palette.tier(.review)
        case .protected: Palette.tier(.personal)
        }
    }

    private var safetySymbol: String {
        switch file.safety {
        case .safe: Palette.tierSymbol(.safe)
        case .yourCall: Palette.tierSymbol(.review)
        case .protected: "lock.fill"
        }
    }

    var body: some View {
        HStack(spacing: Spacing.m) {
            Toggle("", isOn: Binding(get: { ticked && !file.isProtected }, set: { _ in toggle(file.path) }))
                .toggleStyle(.checkbox).labelsHidden()
                .disabled(file.isProtected)
                .help(file.protection ?? "Tick this item")
                .accessibilityLabel("Tick \(file.name)")
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Badge(file.safety.title, symbol: safetySymbol, tint: safetyTint)
                        .help(file.safetyReason)
                    Badge(file.category)
                    Text(Formats.path(file.path)).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                        .help(file.path)
                }
                // Why it has its label: the evidence, plus what makes it the person's call or kept.
                // Readable text colour (the orange label colour is too light for text); the badge carries the label.
                Text(file.safetyReason)
                    .font(.system(size: 10.5, weight: file.safety == .safe ? .regular : .medium))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(file.safetyReason)
            }
            Spacer(minLength: Spacing.s)
            if let size = file.size { SizeText(size) } else {
                Text("not measured").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
            }
            Button { store.reveal(file.path) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.action(.tertiary, .small)).help("Reveal in Finder")
                .opacity(hovering ? 1 : 0.45)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 6)
        .surface(.row, selected: ticked && !file.isProtected, hovered: hovering)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Reveal in Finder") { store.reveal(file.path) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
    }
}

private struct LeftoversList: View {
    @Environment(AppsStore.self) private var store

    var body: some View {
        if store.leftoversPhase != .done {
            ModuleStatus(module: .uninstaller, title: "Finding files of removed apps…")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.s) {
                    SectionHeader("Apps that are gone", count: store.leftovers.count) {
                        Text(Formats.size(store.leftovers.reduce(0) { $0 + $1.size }))
                            .font(.caption.monospacedDigit()).foregroundStyle(Palette.secondaryText)
                    }
                    if store.leftovers.isEmpty {
                        StateView(.empty, symbol: "app.dashed", accent: AppModule.uninstaller.accent, title: "No leftovers")
                    }
                    ForEach(store.leftovers) { set in
                        LeftoverCard(set: set, open: ProcessInfo.processInfo.arguments.contains("--expand-first")
                                     && set.id == store.leftovers.first?.id)
                    }
                }
                .padding(.horizontal, Layout.page)
                .padding(.bottom, Layout.actionBarClearance)
            }
            .scrollEdgeEffectStyle(.hard, for: .bottom)
        }
    }
}

private struct LeftoverCard: View {
    @Environment(AppsStore.self) private var store
    let set: LeftoverSet
    @State var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                animate(Motion.settle) { open.toggle() }
            } label: {
                HStack(spacing: Spacing.m) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.secondaryText)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12)
                    Image(systemName: "app.dashed").font(.system(size: 22)).foregroundStyle(Palette.secondaryText).frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(set.name).font(.system(size: 13, weight: .medium))
                        Text(set.evidence).font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        SizeText(set.size)
                        Text(Formats.count(set.files.count, "item") + (set.unmeasured > 0 ? ", \(set.unmeasured) not measured" : ""))
                            .font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText)
                    }
                }
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Divider().padding(.horizontal, Spacing.m)
                ForEach(set.files) { f in
                    RelatedRow(file: f, ticked: store.leftoverTicks.contains(f.path)) { path in
                        if store.leftoverTicks.contains(path) { store.leftoverTicks.remove(path) } else if !f.isProtected { store.leftoverTicks.insert(path) }
                    }
                }
                if let d = set.lastModified {
                    Text("Last changed \(Formats.relative(d))").help(Formats.absolute(d))
                        .font(.caption2).foregroundStyle(Palette.secondaryText)
                        .padding(.horizontal, Spacing.m).padding(.bottom, Spacing.s)
                }
            }
        }
        .solidCard(padding: 0)
    }
}
