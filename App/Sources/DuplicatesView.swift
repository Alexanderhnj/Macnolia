import CleanerCore
import DesignSystem
import QuickLook
import ScanEngine
import SwiftUI

/// Duplicates: groups of identical files, biggest saving first. A copy to keep is suggested with
/// its reason, but nothing is ticked, and the last copy of a group can never be ticked.
struct DuplicatesScreen: View {
    @Environment(DuplicatesStore.self) private var store
    @Environment(DiskMapStore.self) private var map
    @Environment(ActionStore.self) private var actions
    @Environment(AppModel.self) private var model

    private let accent = AppModule.duplicates.accent

    var body: some View {
        @Bindable var store = store
        ScanStage(scanning: busy) { scanScene } results: {
            VStack(spacing: 0) {
                ModuleHeader(module: .duplicates, info: info, active: busy) {
                    if store.kind == .identical {
                        countTile("Groups", store.report.groups.count, symbol: "square.on.square.fill", tint: accent.color)
                        byteTile("Could free", store.report.reclaimable, symbol: "arrow.down.right.circle.fill",
                                 tint: AccentHue.success.color)
                        byteTile("Ticked", store.tickedBytes, symbol: "checkmark.circle.fill", tint: Palette.tier(.review))
                    } else {
                        countTile("Groups", store.similar.groups.count, symbol: "photo.on.rectangle.angled", tint: accent.color)
                        byteTile("Keeping best shots", store.similar.reclaimable, symbol: "arrow.down.right.circle.fill",
                                 tint: AccentHue.success.color)
                        byteTile("Ticked", store.similarTickedBytes, symbol: "checkmark.circle.fill", tint: Palette.tier(.review))
                    }
                }
                .padding(.horizontal, Layout.page)
                .padding(.top, Spacing.s)
                controls
                    .padding(.horizontal, Layout.page)
                    .padding(.top, Layout.gutter)
                    .padding(.bottom, Spacing.xs)
                SafetyNote(tier: .review, reason: store.kind == .identical
                           ? "These are your own files. One copy of each always stays, and nothing is ticked for you."
                           : "These are your own photos. The best shot in each group always stays, and nothing is ticked for you.")
                    .padding(.horizontal, Layout.page)
                    .padding(.bottom, Spacing.s)
                if store.kind == .identical {
                    if store.phase == .done { list } else { idle }
                } else {
                    if store.similarPhase == .done { SimilarPhotosList() } else { idle }
                }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { if !busy { actionBar } }
        .moduleAccent(accent)
        .ambience("duplicates", accent: accent, state: busy ? .scanning : .done)
        .quickLookPreview($store.quickLookURL)
        .sheet(item: $store.compare) { CompareSheet(group: $0).environment(store) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolbarIcon {
                if busy {
                    Button { store.kind == .identical ? store.cancel() : store.cancelSimilar() } label: { Label("Stop", systemImage: "stop.fill") }
                        .help("Stop looking")
                } else {
                    Button { lookAgain() } label: { Label("Look Again", systemImage: "arrow.clockwise") }
                        .help("Look again")
                }
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task { store.kind == .identical ? store.load(reusing: map) : store.loadSimilar(map: map) }
        .onChange(of: store.kind) { _, kind in if kind == .similar { store.loadSimilar(map: map) } else { store.load(reusing: map) } }
    }

    private var busy: Bool {
        store.kind == .identical ? (store.phase == .indexing || store.phase == .hashing)
            : (store.similarPhase == .indexing || store.similarPhase == .hashing)
    }

    private func lookAgain() {
        if store.kind == .identical { store.start(reusing: map) } else { store.startSimilar(map: map) }
    }

    // MARK: Controls

    private var controls: some View {
        @Bindable var store = store
        return HStack(spacing: Spacing.s) {
            SegmentedControl("Kind", selection: $store.kind,
                             segments: DuplicatesStore.Kind.allCases.map { Segment($0, $0.title) }, size: .small)
                .fixedSize()
            Menu {
                Button("Home folder") { store.useHome(map: map) }
                Button("Choose a Folder…") { store.chooseFolder(map: map) }
            } label: {
                Label(store.scope.title, systemImage: "folder")
            }
            .fixedSize()
            .help("Where to look")

            if store.kind == .identical {
                Menu {
                    ForEach(DuplicatesStore.thresholds, id: \.self) { t in
                        Button(ByteCount(t).formatted) { store.setMinimum(t, map: map) }
                    }
                } label: {
                    Label("Files from \(ByteCount(store.minimumSize).formatted)", systemImage: "scalemass")
                }
                .fixedSize()
                .help("Smaller files are skipped")
            } else {
                Label("Photos from 100 KB", systemImage: "photo")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
                    .help("JPEG, HEIC, PNG and RAW photos of 100 KB or more. Files only in iCloud are left alone.")
            }
            Spacer()
        }
        .controlSize(.small)
    }

    // MARK: States

    /// The scanning scene: tiles pairing up while files are listed and compared.
    private var scanScene: some View {
        Group {
            if store.kind == .identical {
                ScanScene(module: .duplicates, motif: .pairs,
                          title: store.phase == .indexing ? "Listing files…" : stageTitle,
                          detail: "Same size first, then the first and last bytes, then every byte. Only exact copies count.",
                          counters: store.phase == .indexing
                              ? [.init(label: "Files listed", value: store.indexFiles.formatted())]
                              : [.init(label: "To compare", value: store.candidateCount.formatted()),
                                 .init(label: "Compared", value: store.hashing.done.formatted())],
                          current: store.waitingOn.map { "Waiting for macOS to allow \(tildePath($0))" },
                          progress: store.phase == .hashing ? progressFraction : nil,
                          cancel: { store.cancel() })
            } else {
                let p = store.similarProgress
                ScanScene(module: .duplicates, motif: .pairs,
                          title: store.similarPhase == .indexing ? "Listing photos…" : "Looking at photos…",
                          detail: "Photos that look alike: bursts, edits and near copies, with the best one suggested.",
                          counters: [.init(label: "Photos looked at", value: p.done.formatted()),
                                     .init(label: "In all", value: p.total.formatted())],
                          progress: p.total > 0 ? Double(p.done) / Double(p.total) : nil,
                          cancel: { store.cancelSimilar() })
            }
        }
    }

    private var progressFraction: Double {
        let h = store.hashing
        guard h.total > 0 else { return 0 }
        let stage = h.stage == .content ? 0.25 + 0.75 * Double(h.done) / Double(h.total) : 0.25 * Double(h.done) / Double(h.total)
        return min(1, stage)
    }

    private var stageTitle: String {
        switch store.hashing.stage {
        case .sizes: "Grouping by size…"
        case .edges: "Comparing first and last bytes…"
        case .content, .done: "Comparing contents…"
        }
    }

    private var stageDetail: String {
        switch store.phase {
        case .indexing: return Formats.count(store.indexFiles, "file")
        default:
            let h = store.hashing
            if h.stage == .content {
                return "\(h.done.formatted()) of \(Formats.count(h.total, "file")) · \(Formats.size(h.bytesHashed)) read"
            }
            return "\(Formats.count(store.candidateCount, "file")) to compare"
        }
    }

    private var idle: some View {
        ModuleStatus(module: .duplicates, title: "Stopped", kind: .empty) {
            Button("Look Again", systemImage: "arrow.clockwise") { store.start(reusing: map) }
                .buttonStyle(.action(.secondary, .regular))
        }
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.s) {
                ForEach(store.report.groups) { GroupCard(group: $0) }
                if store.report.groups.isEmpty {
                    StateView(.empty, symbol: AppModule.duplicates.symbol, accent: accent, title: "No duplicates",
                              detail: "None of \(Formats.size(store.minimumSize)) or more in \(store.scope.title)")
                }
                notSearchedNote
            }
            .padding(.horizontal, Layout.page)
            .padding(.bottom, Layout.actionBarClearance)
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .transition(.opacity)
    }

    private let info = """
        Files are compared by content, in three steps: size, first and last bytes, then the whole \
        file. Each group suggests a copy to keep and says why, but nothing is ticked for you. One \
        copy of every file always stays, and none of this counts toward Smart Scan.

        Not searched: app bundles, libraries, ~/Library, hidden folders, git repositories and \
        build or package folders. Files only in iCloud are never downloaded to compare.
        """

    /// Only what needs attention stays on the page: folders macOS has not let us search yet.
    /// Counts of skipped files are covered by the info popover.
    @ViewBuilder private var notSearchedNote: some View {
        if !store.notSearched.isEmpty {
            Label("Not searched yet: \(store.notSearched.map(tildePath).joined(separator: ", ")). Waiting for macOS to allow access.",
                  systemImage: "hand.raised")
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.top, Spacing.s)
        }
    }

    // MARK: Action bar

    private var actionBar: some View {
        let lines = tickedLines
        let similar = store.kind == .similar
        return FloatingActionBar {
            HStack(spacing: Spacing.s) {
                CleaningOffBadge(locked: !CleanStore.handPickedEnabled, trashOnly: true)
                if !lines.isEmpty {
                    SelectionCapsule(text: "\(Formats.size(lines.compactMap(\.bytes).reduce(0, +))) · \(Formats.count(lines.count, similar ? "photo" : "copy", similar ? "photos" : "copies"))")
                }
                if let refusal = store.refusal {
                    Text(refusal).font(.caption).foregroundStyle(Palette.secondaryText).transition(.opacity)
                }
            }
        } trailing: {
            if !lines.isEmpty {
                Button("Untick All", systemImage: "xmark") {
                    if similar { store.similarSelection.clear() } else { store.clearTicks() }
                }
                .buttonStyle(.action(.secondary, .large))
            }
            Button(lines.isEmpty ? "Move to Trash" : "Move \(lines.count) to Trash…", systemImage: "trash") {
                actions.present(plan(lines, similar: similar))
            }
            .buttonStyle(.action(.primary, .large))
            .disabled(lines.isEmpty)
            .help(lines.isEmpty ? "Tick the copies you want to remove. One of each always stays." : "Review the copies before they go")
        }
    }

    /// The ticked copies or photos, largest first.
    private var tickedLines: [ActionLine] {
        if store.kind == .similar {
            let ticked = store.similarSelection.ticked
            return store.similar.groups.flatMap(\.members).filter { ticked.contains($0.path) }
                .sorted { $0.size > $1.size }
                .map { ActionLine(id: $0.path, title: ($0.path as NSString).lastPathComponent, detail: Formats.path($0.path),
                                  bytes: $0.size, path: $0.path) }
        }
        return store.report.groups.flatMap(\.copies).filter { store.selection.isTicked($0.path) }
            .sorted { $0.size > $1.size }
            .map { ActionLine(id: $0.path, title: ($0.path as NSString).lastPathComponent, detail: Formats.path($0.path),
                              bytes: $0.size, path: $0.path) }
    }

    private func plan(_ lines: [ActionLine], similar: Bool) -> ActionPlan {
        ActionPlan(module: .duplicates, kind: .removal, verb: "Move to Trash", symbol: "trash",
                   title: similar ? "Move \(Formats.count(lines.count, "photo")) to the Trash"
                       : "Move \(Formats.count(lines.count, "copy", "copies")) to the Trash",
                   subtitle: similar ? "The best shot of each set stays." : "One copy of each file always stays.",
                   lines: lines, doneVerb: "Moved to the Trash",
                   note: "Goes to the Trash, where you can put it back.",
                   next: ActionNext(label: "Old & Large Files", symbol: "doc.badge.clock") { model.selection = .oldLargeFiles })
            .pickedByHand { [store] in store.forgetGone() }
    }
}

private struct GroupCard: View {
    @Environment(DuplicatesStore.self) private var store
    let group: DuplicateGroup

    var body: some View {
        let open = store.expanded.contains(group.id)
        VStack(alignment: .leading, spacing: 0) {
            Button { store.toggleExpanded(group) } label: { header(open: open) }
                .buttonStyle(.plain)
                .accessibilityLabel("\(group.copies.count) copies of \((group.keeper as NSString).lastPathComponent), \(ByteCount(group.reclaimable).formatted) could be freed")
                .accessibilityHint(open ? "Hides the copies" : "Shows the copies")
            if open {
                Divider().padding(.horizontal, Spacing.m)
                VStack(spacing: 0) {
                    ForEach(group.copies) { CopyRow(copy: $0, group: group) }
                }
                .padding(.vertical, Spacing.xs)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .solidCard(padding: 0)
    }

    private func header(open: Bool) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.secondaryText)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: 12)
            FileIcon(path: group.keeper, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text((group.keeper as NSString).lastPathComponent)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text("\(Formats.count(group.copies.count, "copy", "copies")) of \(Formats.size(group.size))")
                    if group.sharesStorage {
                        Label("Shares storage", systemImage: "link")
                            .help("Some copies are APFS clones of each other. Removing a clone frees little or nothing; the figure on the right already counts that.")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(ByteCount(group.reclaimable).formatted).font(Typography.size)
                Text(group.reclaimable == 0 ? "frees nothing" : "to free").font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText)
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .contentShape(Rectangle())
    }
}

private struct CopyRow: View {
    @Environment(DuplicatesStore.self) private var store
    let copy: DuplicateCopy
    let group: DuplicateGroup
    @State private var hovering = false

    var body: some View {
        let isKeeper = copy.path == group.keeper
        let ticked = store.selection.isTicked(copy.path)
        let allowed = ticked || store.selection.canTick(copy.path, in: group)
        HStack(spacing: Spacing.m) {
            Toggle("", isOn: Binding(get: { ticked }, set: { _ in store.toggle(copy, in: group) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!allowed)
                .help(allowed ? "Tick this copy" : "At least one copy always stays")
                .accessibilityLabel("Tick copy at \(tildePath(copy.path))")
                .padding(.leading, 26)
            FileIcon(path: (copy.path as NSString).deletingLastPathComponent, size: 18, isFolder: true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tildePath((copy.path as NSString).deletingLastPathComponent))
                        .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    if isKeeper {
                        Badge("Keep", symbol: "star.fill", tint: Palette.tier(.safe))
                            .help("Suggested copy to keep")
                    }
                    if copy.privateSize == 0 && copy.cloneID != nil {
                        Badge("Clone")
                            .help("Shares all its storage with another copy")
                    }
                }
                Text(isKeeper ? group.keeperReason : copy.name)
                    .font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText).lineLimit(1)
            }
            Spacer(minLength: Spacing.m)
            VStack(alignment: .trailing, spacing: 1) {
                if let c = copy.created { Text("Created \(Formats.relative(c))").help(Formats.absolute(c)) }
                if let m = copy.modified { Text("Changed \(Formats.relative(m))").help(Formats.absolute(m)) }
            }
            .font(.system(size: 10.5)).foregroundStyle(Palette.secondaryText)
            .frame(width: 150, alignment: .trailing)
            HStack(spacing: 2) {
                Button { store.quickLook(copy.path) } label: { Image(systemName: "eye") }.help("Quick Look")
                Button { store.reveal(copy.path) } label: { Image(systemName: "magnifyingglass") }.help("Reveal in Finder")
            }
            .buttonStyle(.action(.tertiary, .small))
            .opacity(hovering ? 1 : 0.45)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 6)
        .surface(.row, selected: ticked, hovered: hovering)
        .padding(.horizontal, Spacing.xs)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Quick Look") { store.quickLook(copy.path) }
            Button("Reveal in Finder") { store.reveal(copy.path) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copy.path, forType: .string)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
