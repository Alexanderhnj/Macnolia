import CleanerCore
import DesignSystem
import QuickLook
import ScanEngine
import SwiftUI

/// Old & Large Files. The user's own big files, never preselected, never called junk and never
/// part of any Smart Scan total. The action button stays off until removal exists (phase 3).
struct OldLargeScreen: View {
    @Environment(OldLargeStore.self) private var store
    @Environment(DiskMapStore.self) private var map
    @Environment(ActionStore.self) private var actions
    @Environment(AppModel.self) private var model

    private let accent = AppModule.oldLargeFiles.accent
    private static let thresholds: [Int64] = [10_000_000, 50_000_000, 100_000_000, 250_000_000, 500_000_000,
                                              1_000_000_000, 5_000_000_000]

    var body: some View {
        @Bindable var store = store
        ScanStage(scanning: store.phase != .done) {
            ScanScene(module: .oldLargeFiles, motif: .bars, title: "Looking through your files…",
                      detail: "The biggest files in your home folder, and the ones you have not opened in a while.",
                      counters: [.init(label: "Files looked at", value: store.progress.files.formatted())],
                      current: store.progress.waitingOn.first.map { "Waiting for macOS to allow \(tildePath($0))" })
        } results: {
            VStack(spacing: 0) {
                ModuleHeader(module: .oldLargeFiles, info: info, active: store.phase == .indexing) {
                    countTile("Files", store.shown.count, symbol: "doc.fill", tint: accent.color)
                    byteTile("Size", store.shown.reduce(0) { $0 + $1.size }, symbol: "scalemass.fill",
                             tint: AccentHue.spaceMap.color)
                    byteTile("Ticked", store.checkedTotal.bytes, symbol: "checkmark.circle.fill", tint: Palette.tier(.review))
                }
                .padding(.horizontal, Layout.page)
                .padding(.top, Spacing.s)
                filterBar
                    .padding(.horizontal, Layout.page)
                    .padding(.top, Layout.gutter)
                    .padding(.bottom, Spacing.xs)
                SafetyNote(tier: .review, reason: "These are your own files: nothing brings them back except the Trash. Nothing is ticked for you.")
                    .padding(.horizontal, Layout.page)
                    .padding(.bottom, Spacing.s)
                list
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { if store.phase == .done { actionBar } }
        .moduleAccent(accent)
        .ambience("oldLarge", accent: accent, state: store.phase == .indexing ? .scanning : .done)
        .quickLookPreview($store.quickLookURL)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolbarIcon {
                Button { store.reindex() } label: { Label("Look Again", systemImage: "arrow.clockwise") }
                    .disabled(store.phase == .indexing)
                    .help("Look through the home folder again")
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task { store.load(reusing: map) }
    }

    // MARK: Filters

    private var filterBar: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Menu {
                    ForEach(Self.thresholds, id: \.self) { t in
                        Button(ByteCount(t).formatted) { store.filter.minimumSize = t }
                    }
                } label: {
                    Label("At least \(ByteCount(store.filter.minimumSize).formatted)", systemImage: "scalemass")
                }
                .fixedSize()
                .help("Smallest file to show")

                Picker("Last opened", selection: $store.filter.age) {
                    ForEach(PersonalFilter.Age.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()

                Menu {
                    Button("All kinds") { store.filter.kinds = [] }
                    Divider()
                    ForEach(PersonalKind.allCases, id: \.self) { k in
                        Toggle(k.title, isOn: Binding(
                            get: { store.filter.kinds.contains(k) },
                            set: { on in if on { store.filter.kinds.insert(k) } else { store.filter.kinds.remove(k) } }))
                    }
                } label: {
                    Label(kindTitle, systemImage: "line.3.horizontal.decrease.circle")
                }
                .fixedSize()

                Picker("Location", selection: $store.filter.location) {
                    Text("Everywhere").tag(String?.none)
                    ForEach(store.locations, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
            .labelsHidden()
            .controlSize(.small)

            HStack(spacing: Spacing.s) {
                if store.installerLeftoverCount > 0 || store.filter.installerLeftoversOnly {
                Button {
                    animate(Motion.settle) {
                        if store.filter.installerLeftoversOnly {
                            store.filter = PersonalFilter()
                        } else {
                            store.filter = .installerLeftovers
                        }
                    }
                } label: {
                    Label("Installer leftovers \(store.installerLeftoverCount)",
                          systemImage: store.filter.installerLeftoversOnly ? "checkmark.circle.fill" : "shippingbox")
                }
                .buttonStyle(.action(.secondary, .small))
                .help(".dmg, .pkg and .xip files in Downloads that have not been touched for 30 days. Still your call.")
                }

                SegmentedControl("Sort", selection: $store.filter.sort,
                                 segments: [Segment(PersonalFilter.Sort.size, "Largest"),
                                            Segment(PersonalFilter.Sort.lastOpened, "Oldest")], size: .small)

                Toggle("Group by kind", isOn: Binding(get: { store.grouping == .kind },
                                                      set: { on in animate(Motion.settle) { store.grouping = on ? .kind : .none } }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                Spacer()
            }
            .controlSize(.small)
        }
    }

    private var kindTitle: String {
        let k = store.filter.kinds
        if k.isEmpty { return "All kinds" }
        if k.count == 1, let one = k.first { return one.title }
        return "\(k.count) kinds"
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.s, pinnedViews: [.sectionHeaders]) {
                if store.grouping == .kind {
                    ForEach(store.groups, id: \.kind) { group in
                        Section {
                            rows(group.files)
                        } header: {
                            HStack {
                                Label(group.kind.title, systemImage: group.kind.symbol).font(Typography.cardTitle)
                                Spacer()
                                Text("\(group.files.count) · \(ByteCount(group.total).formatted)")
                                    .font(.caption.monospacedDigit()).foregroundStyle(Palette.secondaryText)
                            }
                            .padding(.horizontal, Spacing.m)
                            .padding(.vertical, 6)
                            .glassEffect(.regular, in: Capsule())
                        }
                    }
                } else if !store.shown.isEmpty {
                    rows(store.shown)
                }
                if store.shown.isEmpty {
                    let hidden = store.hiddenByAge
                    StateView(.empty, symbol: AppModule.oldLargeFiles.symbol, accent: accent,
                              title: hidden > 0 ? "Nothing big has sat unopened that long" : "No files match",
                              detail: hidden > 0 ? "\(Formats.count(hidden, "file")) you opened more recently \(hidden == 1 ? "is" : "are") hidden." : nil) {
                        if hidden > 0 {
                            Button("Show Recent Files Too", systemImage: "clock") { store.filter.age = .any }
                                .buttonStyle(.action(.secondary, .regular))
                        }
                    }
                } else if store.hiddenByAge > 0 {
                    Text("\(Formats.count(store.hiddenByAge, "file")) opened in the last \(store.filter.age == .sixMonths ? "6 months" : store.filter.age == .oneYear ? "year" : "2 years") \(store.hiddenByAge == 1 ? "is" : "are") hidden by the Last opened filter.")
                        .font(.caption).foregroundStyle(Palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, Spacing.s)
                }
                if !store.result.libraries.isEmpty { libraries }
            }
            .padding(.horizontal, Layout.page)
            .padding(.bottom, Layout.actionBarClearance)
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .transition(.opacity)
    }

    /// Rows sit inside one card; each row has its own hover and selection surface.
    private func rows(_ files: [PersonalFile]) -> some View {
        LazyVStack(spacing: Layout.rowGap) {
            ForEach(files) { PersonalRow(file: $0) }
        }
        .padding(Spacing.xs)
        .surface(.card)
    }

    private let info = """
        These are your own files. Nothing here is ticked for you or called junk, and none of it \
        counts toward Smart Scan. Whether any of them go is your decision.

        Files that look like keys, passwords or app databases are left out.
        """

    private var libraries: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            SectionHeader("Libraries", count: store.result.libraries.count)
            VStack(spacing: Layout.rowGap) {
                ForEach(store.result.libraries) { lib in
                    ListRow(lib.name) {
                        FileIcon(path: lib.path, size: 28)
                    } subtitle: {
                        Text(lib.title)
                    } trailing: {
                        SizeText(lib.size)
                        Button { store.reveal(lib.path) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.action(.tertiary, .small))
                            .help("Reveal in Finder")
                    }
                    .help("Managed by its app; the files inside are not listed")
                }
            }
            .padding(Spacing.xs)
            .surface(.card)
        }
    }

    // MARK: Action bar

    private var actionBar: some View {
        let files = store.checkedFiles
        return FloatingActionBar {
            HStack(spacing: Spacing.s) {
                CleaningOffBadge(locked: !CleanStore.handPickedEnabled, trashOnly: true)
                if !files.isEmpty { SelectionCapsule(text: "\(Formats.size(store.checkedTotal.bytes)) · \(Formats.count(files.count, "file"))") }
            }
        } trailing: {
            if !files.isEmpty {
                Button("Untick All", systemImage: "xmark") { store.clearChecks() }
                    .buttonStyle(.action(.secondary, .large))
            }
            Button(files.isEmpty ? "Move to Trash" : "Move \(Formats.count(files.count, "File")) to Trash…", systemImage: "trash") {
                actions.present(plan(files))
            }
            .buttonStyle(.action(.primary, .large))
            .disabled(files.isEmpty)
            .help(files.isEmpty ? "Tick the files you want to remove" : "Review the files before they go")
        }
    }

    private func plan(_ files: [PersonalFile]) -> ActionPlan {
        ActionPlan(module: .oldLargeFiles, kind: .removal, verb: "Move to Trash", symbol: "trash",
                   title: "Move \(Formats.count(files.count, "file")) to the Trash",
                   subtitle: "Files you ticked. Each is checked again just before it moves.",
                   lines: files.sorted { $0.size > $1.size }.map {
                       ActionLine(id: $0.path, title: $0.name, detail: Formats.path($0.path), bytes: $0.size, path: $0.path)
                   },
                   doneVerb: "Moved to the Trash",
                   note: "Goes to the Trash, where you can put it back.",
                   next: ActionNext(label: "Find Duplicates", symbol: "square.on.square") { model.selection = .duplicates })
            .pickedByHand { [store] in store.forgetGone() }
    }
}

private struct PersonalRow: View {
    @Environment(OldLargeStore.self) private var store
    let file: PersonalFile
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Spacing.m) {
            Toggle("", isOn: Binding(get: { store.isChecked(file) }, set: { _ in store.toggle(file) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel("Tick \(file.name)")
            FileIcon(path: file.path, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    if file.isInstallerLeftover() {
                        Badge("Installer leftover")
                    }
                }
                Text(displayPath).font(.system(size: 11)).foregroundStyle(Palette.secondaryText).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: Spacing.m)
            VStack(alignment: .trailing, spacing: 2) {
                Text(lastOpenedText).font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                    .help((file.lastOpened ?? file.modified).map(Formats.absolute) ?? "")
                Text(file.kind.title.dropLast(file.kind == .other ? 0 : 1)).font(.system(size: 10.5)).foregroundStyle(Palette.tertiaryText)
            }
            .frame(width: 150, alignment: .trailing)
            SizeText(file.size).frame(width: 84, alignment: .trailing)
            HStack(spacing: 2) {
                Button { store.quickLook(file.path) } label: { Image(systemName: "eye") }
                    .help("Quick Look")
                Button { store.reveal(file.path) } label: { Image(systemName: "magnifyingglass") }
                    .help("Reveal in Finder")
            }
            .buttonStyle(.action(.tertiary, .small))
            .opacity(hovering ? 1 : 0.45)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 7)
        .rowSurface(selected: store.isChecked(file))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Quick Look") { store.quickLook(file.path) }
            Button("Reveal in Finder") { store.reveal(file.path) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(file.name), \(ByteCount(file.size).formatted), \(lastOpenedText)")
    }

    private var displayPath: String {
        Formats.path((file.path as NSString).deletingLastPathComponent)
    }

    private var lastOpenedText: String {
        guard let date = file.lastOpened ?? file.modified else { return "Never opened" }
        let rel = date.formatted(.relative(presentation: .named, unitsStyle: .wide))
        return file.lastOpenedFromSpotlight ? "Opened \(rel)" : "Touched \(rel)"
    }
}
