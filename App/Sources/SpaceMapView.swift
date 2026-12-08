import CleanerCore
import DesignSystem
import QuickLook
import RemovalService
import ScanEngine
import SwiftUI

/// Space Map: where the space went, as a sunburst or a treemap, with the current folder's
/// contents listed beside it. Every item carries a safety mark; what may go can be sent to the
/// Trash through the shared action sheet, which checks it again first.
struct SpaceMapScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(ScanStore.self) private var scans
    @Environment(DiskMapStore.self) private var map
    @Environment(MenuBarModel.self) private var disk
    @Environment(ActionStore.self) private var actions
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var fresh: Set<Int64> = []
    @State private var bloom = 1.0
    @State private var knownArcs: Set<Int64> = []
    @State private var pointer: CGPoint?
    @FocusState private var chartFocused: Bool

    private let accent = AppModule.spaceMap.accent

    var body: some View {
        @Bindable var map = map
        ScanStage(scanning: map.phase != .done) {
            ScanScene(module: .spaceMap, motif: .rings, title: "Mapping your disk…",
                      detail: "Every folder in your home folder, measured by what it really takes on disk.",
                      counters: [.init(label: "Folders", value: map.progress.folders.formatted()),
                                 .init(label: "Files", value: map.progress.files.formatted()),
                                 .init(label: "Size so far", value: Formats.size(map.progress.bytes))],
                      current: map.progress.waitingOn.first.map { "Waiting for macOS to allow \(tildePath($0))" },
                      cancel: { map.cancel() })
        } results: {
            results
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { if map.phase == .done { mapBar } }
        .moduleAccent(accent)
        .ambience("spaceMap", accent: accent, state: map.phase == .indexing ? .scanning : .done)
        .quickLookPreview($map.quickLookURL)
        .toolbar { toolbar }
        .task {
            if map.phase == .idle { map.start() }
        }
        .onChange(of: map.generation) { updateBloom() }
    }

    /// Act on what is selected: look at it, or send it to the Trash when its mark allows.
    private var mapBar: some View {
        let node = map.selected ?? map.focus
        let name = map.path(of: node).map { ($0 as NSString).lastPathComponent } ?? "this folder"
        let verdict = map.verdict(node)
        let canGo = verdict.map { $0.mark != .protected } ?? false
        return FloatingActionBar {
            Button("Reveal", systemImage: "folder") { map.reveal(node) }
                .buttonStyle(.action(.secondary, .large))
                .help("Show \(name) in Finder")
            Button("Quick Look", systemImage: "eye") { map.quickLook(node) }
                .buttonStyle(.action(.tertiary, .large))
        } trailing: {
            Button(canGo ? "Move \(name) to Trash…" : "Protected", systemImage: canGo ? "trash" : "lock.fill") {
                if let plan = map.trashPlan(node, next: { app.selection = .oldLargeFiles }) { actions.present(plan) }
            }
            .buttonStyle(.action(.primary, .large))
            .disabled(!canGo || node == map.focus && map.lineage.count <= 1)
            .help(verdict?.reason ?? "Select a folder or file first")
        }
    }

    /// The selected item's mark and why, under the header.
    @ViewBuilder private var verdictLine: some View {
        let id = map.selected ?? map.hovered
        if let id, let n = map.node(id), let v = map.verdict(id) {
            HStack(spacing: Spacing.s) {
                MarkCapsule(mark: v.mark)
                Text(n.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(v.reason).font(.callout).foregroundStyle(Palette.secondaryText).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            .surface(.row)
            .transition(.opacity)
        } else {
            HStack(spacing: Spacing.m) {
                ForEach(SpaceMark.allCases, id: \.self) { MarkCapsule(mark: $0) }
                Text("Select anything to see why it is marked that way.")
                    .font(.callout).foregroundStyle(Palette.secondaryText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            .surface(.row)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: Layout.gutter) {
            ModuleHeader(module: .spaceMap, subtitle: statusLine, active: map.phase == .indexing) {
                let volume = disk.volume ?? map.volume
                byteTile("Used", max(0, (volume?.total ?? 0) - (volume?.free ?? 0)), symbol: "internaldrive.fill", tint: accent.color)
                byteTile("Free", volume?.free ?? 0, symbol: "circle.dashed", tint: AccentHue.success.color)
                byteTile("Of it, macOS frees", volume?.purgeable ?? 0, symbol: "arrow.3.trianglepath", tint: AccentHue.systemJunk.color)
            }
            GeometryReader { geo in
                // One grid: the chart column and the folder list share the header's edges and
                // one gutter. The list narrows with the window but never below 280 points.
                let side = min(Layout.sideColumn, max(280, geo.size.width * 0.36))
                HStack(alignment: .top, spacing: Layout.gutter) {
                    VStack(spacing: Layout.gutter) {
                        header
                        verdictLine
                        chartArea
                        VolumeStrip()
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    SideList(badges: badges, openBadge: openBadge)
                        .frame(width: side)
                        .frame(maxHeight: .infinity)
                        .surface(.panel)
                }
            }
        }
        .padding(.horizontal, Layout.page)
        .padding(.top, Spacing.s)
        .padding(.bottom, Spacing.s)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Spacing.m) {
            BreadcrumbBar()
            Spacer(minLength: Spacing.s)
            if map.phase == .indexing, let waiting = map.progress.waitingOn.first {
                StatusCapsule(symbol: "hand.raised", text: "Waiting for macOS to allow \(tildePath(waiting))",
                              tint: Palette.tier(.review))
                    .fixedSize()
                    .help("macOS may be showing a permission dialog. Full Disk Access avoids these.\n" +
                          map.progress.waitingOn.map(tildePath).joined(separator: "\n"))
            }
            SegmentedControl("Colour", selection: Binding(get: { map.coloring }, set: { c in animate(Motion.morph) { map.coloring = c } }),
                             segments: [Segment(DiskMapStore.Coloring.safety, "Safety", symbol: "checkmark.shield"),
                                        Segment(DiskMapStore.Coloring.kind, "Kind", symbol: "paintpalette")], size: .small)
                .help("Colour the map by what may go, or by kind of folder")
            SegmentedControl("View", selection: Binding(get: { map.mode }, set: { m in animate(Motion.morph) { map.mode = m }; map.relayout(force: true) }),
                             segments: [Segment(DiskMapStore.Mode.sunburst, "Sunburst", symbol: "circle.circle"),
                                        Segment(DiskMapStore.Mode.treemap, "Treemap", symbol: "square.grid.2x2")], size: .small)
        }
    }

    /// The header's one line of state: progress while mapping, then how long it took.
    private var statusLine: String? {
        if map.phase == .indexing {
            return "Mapping · \(Formats.count(map.progress.files, "file")) · \(Formats.size(map.progress.bytes))"
        }
        if let r = map.report {
            return "\(Formats.count(r.files, "file")) in \(Formats.count(r.folders, "folder")) · mapped in \(Formats.duration(r.duration))"
        }
        return nil
    }

    // MARK: Chart

    private var chartArea: some View {
        GeometryReader { geo in
            ZStack {
                if map.mode == .sunburst {
                    sunburst(in: geo.size)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    treemap(in: geo.size)
                        .transition(.scale(scale: 1.06).combined(with: .opacity))
                }
                if let pointer, let node = map.node(map.hovered) {
                    Tooltip(node: node, share: share(of: node), badge: badgeTitle(node))
                        .position(tooltipPosition(pointer, in: geo.size))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .focusable()
        .focused($chartFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .escape, .space, .delete]) { press in
            handle(press.key)
        }
        .onCopyCommand {
            guard let id = map.selected ?? map.hovered, let path = map.path(of: id) else { return [] }
            return [NSItemProvider(object: path as NSString)]
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(chartLabel)
        .accessibilityChildren {
            ForEach(map.children) { child in
                Rectangle()
                    .accessibilityLabel("\(child.name), \(ByteCount(child.size).formatted), \(percent(share(of: child)))")
                    .accessibilityHint(child.canOpen && child.hasChildren ? "Opens this folder in the map" : "")
                    .accessibilityAction { map.activate(child.id) }
            }
        }
    }

    private func sunburst(in size: CGSize) -> some View {
        let radius = min(size.width, size.height) / 2 - 6
        let center = max(64, min(110, radius * 0.25))
        let ring = max(14, (radius - center) / Double(DiskMapStore.rings))
        let layout = map.sunburst
        return ZStack {
            SunburstCanvas(layout: layout, previous: map.previous, frameStart: layout.frame.lowerBound,
                           frameEnd: layout.frame.upperBound, focusDepth: Double(layout.focusDepth), bloom: bloom,
                           fresh: fresh, hovered: map.hovered, selected: map.selected, centerRadius: center,
                           ringWidth: ring, rings: DiskMapStore.rings, calmCategories: calmCategories,
                           dark: scheme == .dark, marks: map.coloring == .safety ? map.marks : nil)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        pointer = p
                        let dx = p.x - size.width / 2, dy = p.y - size.height / 2
                        var angle = atan2(dy, dx) + .pi / 2
                        if angle < 0 { angle += 2 * .pi }
                        let hit = layout.hit(angle: angle, radius: hypot(dx, dy), frame: layout.frame,
                                             focusDepth: Double(layout.focusDepth), centerRadius: center, ringWidth: ring)
                        let id = hit.flatMap { $0.isRest ? nil : $0.node }
                        if id != map.hovered { map.hovered = id }
                    case .ended:
                        pointer = nil
                        map.hovered = nil
                    }
                }
                .onTapGesture { location in
                    chartFocused = true
                    let dx = location.x - size.width / 2, dy = location.y - size.height / 2
                    var angle = atan2(dy, dx) + .pi / 2
                    if angle < 0 { angle += 2 * .pi }
                    if let hit = layout.hit(angle: angle, radius: hypot(dx, dy), frame: layout.frame,
                                            focusDepth: Double(layout.focusDepth), centerRadius: center, ringWidth: ring),
                       !hit.isRest {
                        map.activate(hit.node)
                    }
                }
                .contextMenu { if let id = map.hovered { NodeMenu(id: id) } }
            CenterDisc(radius: center - 6)
        }
        .onAppear { updateGeometry(center: center, ring: ring) }
        .onChange(of: size) { updateGeometry(center: center, ring: ring) }
    }

    private func treemap(in size: CGSize) -> some View {
        TreemapCanvas(layout: map.treemap, hovered: map.hovered, selected: map.selected,
                      calmCategories: calmCategories, dark: scheme == .dark,
                      marks: map.coloring == .safety ? map.marks : nil)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    pointer = p
                    let hit = map.treemap.hit(x: p.x, y: p.y)
                    let id = hit.flatMap { $0.isRest ? nil : $0.node }
                    if id != map.hovered { map.hovered = id }
                case .ended:
                    pointer = nil
                    map.hovered = nil
                }
            }
            .onTapGesture { location in
                chartFocused = true
                if let hit = map.treemap.hit(x: location.x, y: location.y), !hit.isRest { map.activate(hit.node) }
            }
            .contextMenu { if let id = map.hovered { NodeMenu(id: id) } }
            .onAppear { map.treemapResized(size) }
            .onChange(of: size) { map.treemapResized(size) }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func updateGeometry(center: Double, ring: Double) {
        guard abs(map.centerRadius - center) > 1 || abs(map.ringWidth - ring) > 1 else { return }
        map.centerRadius = center
        map.ringWidth = ring
        map.relayout(force: true)
    }

    /// New arcs that appear while indexing grow outward from their ring.
    private func updateBloom() {
        let ids = Set(map.sunburst.arcs.map(\.id))
        guard map.phase == .indexing, !reduceMotion else {
            knownArcs = ids
            fresh = []
            return
        }
        fresh = ids.subtracting(knownArcs)
        knownArcs = ids
        guard !fresh.isEmpty else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { bloom = 0 }
        withAnimation(.easeOut(duration: 0.55)) { bloom = 1 }
    }

    private var calmCategories: Set<Int> { map.calm }

    // MARK: Keyboard

    private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
        let kids = map.children.filter { $0.size > 0 }
        let index = kids.firstIndex { $0.id == map.selected }
        switch key {
        case .rightArrow, .downArrow:
            if key == .downArrow, let s = map.selected { map.activate(s); return .handled }
            map.selected = kids.isEmpty ? nil : kids[((index ?? -1) + 1) % kids.count].id
        case .leftArrow:
            map.selected = kids.isEmpty ? nil : kids[((index ?? kids.count) - 1 + kids.count) % kids.count].id
        case .return:
            if let s = map.selected { map.activate(s) }
        case .upArrow, .escape, .delete:
            map.up()
        case .space:
            map.quickLook(map.selected ?? map.hovered)
        default:
            return .ignored
        }
        map.hovered = map.selected
        return .handled
    }

    // MARK: Badges

    /// Items Smart Scan already covers, by path. Read from the last scan; nothing is changed.
    private var badges: [String: ScanItem] {
        var out: [String: ScanItem] = [:]
        for item in scans.items where item.isSelectable {
            for member in item.members { out[member.path] = item }
        }
        return out
    }

    private func badgeTitle(_ node: DiskNode) -> String? {
        guard let path = map.path(of: node.id), let item = badges[path] else { return nil }
        return item.tier == .safe ? "Safe to clean" : "Your call"
    }

    private func openBadge(_ item: ScanItem) {
        scans.focused = item.id
        app.selection = .smartScan
    }

    // MARK: Helpers

    private func share(of node: DiskNode) -> Double {
        let total = map.sunburst.focusSize
        return total > 0 ? Double(node.size) / Double(total) : 0
    }

    private var chartLabel: String {
        guard let f = map.focusNode else { return "Space map" }
        return "Space map of \(map.lineage.count <= 1 ? map.scope.title : f.name), \(ByteCount(f.size).formatted)"
    }

    private func tooltipPosition(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let w = 240.0, h = 86.0
        var x = p.x + w / 2 + 16
        var y = p.y + h / 2 + 12
        if x + w / 2 > size.width { x = p.x - w / 2 - 16 }
        if y + h / 2 > size.height { y = p.y - h / 2 - 12 }
        return CGPoint(x: x, y: y)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) { ToolbarIcon {
            Button { map.up() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(map.focus == 0)
                .help("Up one folder")
            }
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) { ToolbarIcon {
            Menu {
                Button("Home Folder") { map.start(.home) }
                Button("Whole Disk") { map.start(.disk) }
                Divider()
                Button("Choose Folder…") { map.chooseFolder() }
            } label: {
                Label(map.scope.title, systemImage: "scope")
            }
            .help("Choose what to map")
            }
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) { ToolbarIcon {
            if map.phase == .indexing {
                Button { map.cancel() } label: { Label("Stop", systemImage: "stop.circle") }
                    .help("Stop mapping; what is mapped so far stays")
            } else {
                Button { map.start() } label: { Label("Map Again", systemImage: "arrow.clockwise") }
                    .help("Map again")
            }
            }
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

func tildePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

func seconds(_ d: Duration) -> String { Formats.duration(d) }

func percent(_ share: Double) -> String {
    share < 0.001 ? "under 0.1%" : share.formatted(.percent.precision(.fractionLength(share < 0.1 ? 1 : 0)))
}

// MARK: - Pieces

/// The disc in the middle: the current folder and its size. Clicking it goes up a level.
private struct CenterDisc: View {
    @Environment(DiskMapStore.self) private var map
    var radius: Double

    var body: some View {
        let node = map.lineage.last
        Button {
            map.up()
        } label: {
            VStack(spacing: 2) {
                if map.focus != 0 {
                    Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.secondaryText)
                }
                Text(map.focus == 0 ? map.scope.title : node?.name ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
                Text(ByteCount(map.sunburst.focusSize).formatted)
                    .font(.system(size: max(15, radius * 0.27), weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if let n = node, n.fileCount > 0 {
                    Text("\(Int(n.fileCount).formatted()) files").font(.caption2).foregroundStyle(Palette.secondaryText)
                }
            }
            .padding(Spacing.m)
            .frame(width: radius * 2, height: radius * 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .disabled(map.focus == 0)
        .help(map.focus == 0 ? "" : "Back to the folder above")
        .accessibilityLabel(map.focus == 0 ? "Top of the map" : "Go up from \(node?.name ?? "")")
    }
}

/// The ancestors of the current folder, folded into a bar of glass capsules.
private struct BreadcrumbBar: View {
    @Environment(DiskMapStore.self) private var map

    var body: some View {
        // One glass capsule holding the whole path: crumbs are text inside it, so no two glass
        // shapes ever touch.
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(Array(map.lineage.enumerated()), id: \.element.id) { i, node in
                    if i > 0 {
                        Image(systemName: "chevron.compact.right").foregroundStyle(Palette.tertiaryText)
                    }
                    let current = node.id == map.focus
                    Button {
                        map.jump(to: node.id)
                    } label: {
                        Text(i == 0 ? map.scope.title : node.name)
                            .font(.system(size: 12, weight: current ? .semibold : .regular))
                            .foregroundStyle(current ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(height: ActionSize.regular.height - 6)
                            .background(current ? AppModule.spaceMap.accent.color.opacity(0.18) : .clear, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .disabled(current)
                }
            }
            .padding(.horizontal, 3)
            .frame(height: ActionSize.regular.height)
            .glassEffect(.regular, in: .capsule)
            .padding(1)
        }
        .scrollIndicators(.never)
        .fixedSize(horizontal: false, vertical: true)
        .animation(Motion.settle, value: map.lineage.map(\.id))
    }
}

private struct Tooltip: View {
    @Environment(DiskMapStore.self) private var map
    let node: DiskNode
    let share: Double
    let badge: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                NodeIconView(node: node, path: map.path(of: node.id) ?? "", size: 18, tint: .secondary)
                Text(node.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            HStack(spacing: 8) {
                Text(ByteCount(node.size).formatted).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(percent(share) + " of this folder").font(.caption).foregroundStyle(Palette.secondaryText)
            }
            if let note = NodeIcon.note(node) {
                Text(note).font(.caption).foregroundStyle(Palette.secondaryText)
            }
            if let badge {
                Label(badge, systemImage: "sparkles").font(.caption.weight(.medium)).foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: 240, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A Space Map entry's icon: the real macOS icon of the folder, file, app or disk; a symbol
/// for "Small files", which is not one item. Files only in iCloud get a small cloud.
struct NodeIconView: View {
    let node: DiskNode
    let path: String
    let size: CGFloat
    let tint: Color

    var body: some View {
        if node.kind == .smallFiles || path.isEmpty {
            Image(systemName: NodeIcon.symbol(node))
                .font(.system(size: size * 0.43, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(tint.opacity(0.16), in: .rect(cornerRadius: size * 0.28, style: .continuous))
        } else {
            FileIcon(path: path, size: size, isFolder: node.flags.contains(.directory) && node.kind != .package)
                .overlay(alignment: .bottomTrailing) {
                    if node.flags.contains(.cloudOnly) {
                        Image(systemName: "icloud.fill")
                            .font(.system(size: size * 0.32))
                            .foregroundStyle(.white, .blue)
                            .shadow(radius: 1)
                            .offset(x: 2, y: 2)
                    }
                }
        }
    }
}

enum NodeIcon {
    static func symbol(_ n: DiskNode) -> String {
        if n.flags.contains(.mountPoint) { return "externaldrive" }
        if n.flags.contains(.cloudOnly) { return "icloud" }
        switch n.kind {
        case .folder: return "folder"
        case .package: return "shippingbox"
        case .smallFiles: return "square.stack.3d.up"
        case .mount: return "externaldrive"
        case .cloudFolder: return "icloud"
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .archive: return "archivebox"
        case .diskImage: return "opticaldiscdrive"
        case .installer: return "shippingbox"
        case .app: return "app"
        case .document: return "doc.text"
        case .other: return "doc"
        }
    }

    /// Plain words for the special nodes.
    static func note(_ n: DiskNode) -> String? {
        if n.flags.contains(.mountPoint) { return "Another volume mounted here. Not included." }
        if n.flags.contains(.cloudOnly) { return "In iCloud, not on this Mac. Takes no space here." }
        if n.flags.contains(.unreadable) { return "Could not be read. Full Disk Access may show it." }
        if n.kind == .smallFiles { return "\(Int(n.fileCount).formatted()) files under 1 MB, shown together." }
        if n.flags.contains(.hasCloud) { return "Some files here are only in iCloud." }
        return nil
    }
}

/// Context menu for a node: look, reveal, copy. No remove action exists in this module.
struct NodeMenu: View {
    @Environment(DiskMapStore.self) private var map
    @Environment(ActionStore.self) private var actions
    @Environment(AppModel.self) private var app
    let id: Int32

    var body: some View {
        if let n = map.node(id) {
            if n.canOpen && n.hasChildren {
                Button("Open in Map") { map.zoom(to: id) }
            }
            if n.kind != .smallFiles {
                Button("Quick Look") { map.quickLook(id) }
                Button("Reveal in Finder") { map.reveal(id) }
                Button("Copy Path") { map.copyPath(id) }
                if let v = map.verdict(id) {
                    Divider()
                    if v.mark == .protected {
                        Text("Protected: \(v.reason)")
                    } else {
                        Button("Move to Trash…") {
                            map.selected = id
                            if let plan = map.trashPlan(id, next: { app.selection = .oldLargeFiles }) { actions.present(plan) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Side list

private struct SideList: View {
    @Environment(DiskMapStore.self) private var map
    @Environment(\.colorScheme) private var scheme
    let badges: [String: ScanItem]
    let openBadge: (ScanItem) -> Void

    var body: some View {
        let total = max(1, map.sunburst.focusSize)
        let shown = map.children.filter { $0.size > 0 || $0.isFolderLike }
        // Folders first by size; the "small files" bundle always last.
        let rows = shown.filter { $0.kind != .smallFiles } + shown.filter { $0.kind == .smallFiles }
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader("In this folder", count: rows.count) {
                Text(Formats.size(map.sunburst.focusSize))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
                    .contentTransition(.numericText(value: Double(map.sunburst.focusSize)))
            }
            .padding(.horizontal, Spacing.m)
            .padding(.bottom, Spacing.xs)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: Layout.rowGap) {
                        ForEach(rows) { child in
                            row(child, total: total)
                                .id(child.id)
                        }
                    }
                    .padding(.horizontal, Spacing.s)
                    .padding(.bottom, Spacing.s)
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
                .onChange(of: map.hovered) {
                    if let h = map.hovered, map.children.contains(where: { $0.id == h }) {
                        withAnimation(Motion.settle) { proxy.scrollTo(h, anchor: nil) }
                    }
                }
            }
        }
        .padding(.top, Spacing.xs)
    }

    private func category(for child: DiskNode) -> Int {
        map.sunburst.arcs.first { $0.node == child.id && !$0.isRest }?.category ?? 0
    }

    /// The row's colour: the same as its slice in the chart, or neutral for things that take
    /// no room of their own here (other volumes, iCloud-only items, the small-files bundle).
    private func swatch(_ child: DiskNode) -> Color {
        if child.flags.contains(.mountPoint) || child.flags.contains(.cloudOnly) || child.kind == .smallFiles {
            return Color.secondary.opacity(0.55)
        }
        if map.coloring == .safety, let v = map.verdict(child.id) { return SpaceColors.mark(v.mark, ring: 1, dark: scheme == .dark) }
        return SpaceColors.swatch(category: category(for: child), calm: map.calm.contains(category(for: child)),
                                  dark: scheme == .dark)
    }

    @ViewBuilder private func row(_ child: DiskNode, total: Int64) -> some View {
        let share = Double(child.size) / Double(total)
        let path = map.path(of: child.id) ?? ""
        let color = swatch(child)
        let small = child.kind == .smallFiles
        HStack(spacing: Spacing.m) {
            NodeIconView(node: child, path: path, size: 28, tint: color)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(small ? "Small files" : child.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(small ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let item = badges[path] {
                        Button { openBadge(item) } label: {
                            Badge(item.tier.title, tint: Palette.tier(item.tier))
                        }
                        .buttonStyle(.plain)
                        .help("Covered by Smart Scan. Click to see it there.")
                    }
                }
                // The size bar: proportional to the folder total, in the slice colour.
                GeometryReader { g in
                    Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                        .overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: max(3, g.size.width * share))
                        }
                }
                .frame(height: 4)
            }
            .layoutPriority(1)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Formats.size(child.size))
                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                Text(percent(share))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
            }
            .frame(minWidth: 62, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, 7)
        .surface(.row, selected: map.selected == child.id, hovered: map.hovered == child.id)
        .contentShape(Rectangle())
        .help(NodeIcon.note(child) ?? Formats.path(path))
        .onHover { inside in
            if inside { map.hovered = child.id } else if map.hovered == child.id { map.hovered = nil }
        }
        .onTapGesture { map.activate(child.id) }
        .contextMenu { NodeMenu(id: child.id) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(small ? "Small files" : child.name), \(Formats.size(child.size)), \(percent(share))")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Volume

/// Total, used, purgeable and free space, plus local snapshots explained.
private struct VolumeStrip: View {
    @Environment(DiskMapStore.self) private var map
    @Environment(AppModel.self) private var app
    @State private var showSnapshots = false

    var body: some View {
        if let v = map.volume {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.m) {
                    Label(v.name, systemImage: "internaldrive").font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).fixedSize()
                    // A key for the bar only: the numbers are in the header tiles, never twice.
                    // Dropped in a narrow window rather than pushing the folder list off screen.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Spacing.m) {
                            legend("Used", Color.primary.opacity(0.55))
                            legend("macOS can free", AppModule.spaceMap.accent.color)
                            legend("Free", Color.primary.opacity(0.12))
                        }
                        Color.clear.frame(width: 0, height: 0)
                    }
                    Spacer(minLength: 0)
                    Button {
                        showSnapshots.toggle()
                    } label: {
                        Label(Formats.count(map.snapshots.count, "snapshot"), systemImage: "camera.metering.center.weighted")
                            .font(.system(size: 11))
                            .lineLimit(1).fixedSize()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.secondaryText)
                    .popover(isPresented: $showSnapshots) { SnapshotsPopover(snapshots: map.snapshots) }
                    .help("What local snapshots are")
                }
                GeometryReader { g in
                    let total = max(1, Double(v.total))
                    HStack(spacing: 1.5) {
                        Rectangle().fill(Color.primary.opacity(0.55)).frame(width: g.size.width * Double(v.used - v.purgeable) / total)
                        Rectangle().fill(AppModule.spaceMap.accent.color).frame(width: g.size.width * Double(v.purgeable) / total)
                        Rectangle().fill(Color.primary.opacity(0.12))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 7)
                if let r = map.report, !r.unreadable.isEmpty || r.cloudOnlyFiles > 0 || !r.waitingForPermission.isEmpty {
                    HStack(spacing: Spacing.l) {
                        if !r.waitingForPermission.isEmpty {
                            Label("\(r.waitingForPermission.map(tildePath).joined(separator: ", ")) waiting for permission",
                                  systemImage: "hand.raised")
                                .foregroundStyle(Palette.tier(.review))
                                .help("macOS is asking whether \(AppBrand.displayName) may read this folder. Answer the dialog, or turn on Full Disk Access, then map again.")
                        }
                        if !r.unreadable.isEmpty {
                            Button {
                                app.showOnboarding = true
                            } label: {
                                Label("\(r.unreadable.count) need Full Disk Access", systemImage: "lock.shield")
                            }
                            .buttonStyle(.plain)
                            .help("These folders could not be read without Full Disk Access:\n" +
                                  r.unreadable.prefix(14).map(tildePath).joined(separator: "\n"))
                        }
                        if r.cloudOnlyFiles > 0 {
                            Label("\(r.cloudOnlyFiles.formatted()) only in iCloud", systemImage: "icloud")
                                .help("These files are in iCloud, not on this Mac. They take no space here and were not downloaded.")
                        }
                        if !r.mounts.isEmpty {
                            Label("\(r.mounts.count) other volume\(r.mounts.count == 1 ? "" : "s") not entered", systemImage: "externaldrive")
                                .help(r.mounts.map(tildePath).joined(separator: "\n"))
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                }
            }
            .padding(Layout.cardPadding)
            .surface(.card)
        }
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).foregroundStyle(Palette.secondaryText)
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .fixedSize()
    }
}

private struct SnapshotsPopover: View {
    let snapshots: [LocalSnapshot]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Local snapshots").font(Typography.cardTitle)
            Text("macOS keeps these to finish or undo a system update and for Time Machine. They share space with your files, are not part of the map above, and macOS frees them on its own when space runs low.")
                .font(Typography.cardDetail)
                .foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if snapshots.isEmpty {
                Text("None right now.").font(Typography.cardDetail)
            }
            ForEach(snapshots, id: \.name) { s in
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.kind == .timeMachine ? "Time Machine" : s.kind == .systemUpdate ? "System update" : "Other")
                        .font(.system(size: 12, weight: .semibold))
                    Text(s.explanation).font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Their size is not shown: macOS reports it only to administrators.")
                .font(.system(size: 10.5)).foregroundStyle(Palette.tertiaryText)
        }
        .padding(Spacing.l)
        .frame(width: 340)
    }
}

/// One safety mark as a small coloured capsule.
struct MarkCapsule: View {
    let mark: SpaceMark
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(SpaceColors.mark(mark, ring: 1, dark: scheme == .dark)).frame(width: 9, height: 9)
            Text(mark.title).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
