#if DEBUG
import CleanerCore
import DesignSystem
import SwiftUI

struct OpenGalleryButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Design Gallery") { openWindow(id: "gallery") }
            .keyboardShortcut("g", modifiers: [.command, .option])
    }
}

/// Debug only. Every DesignSystem component in each of its states, on the real backdrop, so a
/// change can be checked in one place in light and dark.
struct DesignGallery: View {
    @State private var segment = 1
    @State private var small = "Full"
    @State private var accentIndex = 0
    private let accents: [(String, AccentHue)] = AppModule.allCases.map { ($0.title, $0.accent) }
    /// `--gallery-page=2` shows the second half, for screenshots of a window that cannot scroll itself.
    private let page = AppSettings.args.first { $0.hasPrefix("--gallery-page=") }.flatMap { Int($0.split(separator: "=").last ?? "") } ?? 0
    private func on(_ p: Int) -> Bool { page == 0 || page == p }

    var body: some View {
        let accent = accents[accentIndex].1
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                HStack {
                    Text("Design Gallery").font(Typography.screenTitle)
                    Spacer()
                    Picker("Hue", selection: $accentIndex) {
                        ForEach(accents.indices, id: \.self) { Text(accents[$0].0).tag($0) }
                    }
                    .fixedSize()
                }

                if on(1) { group("Surfaces") {
                    HStack(spacing: Layout.gutter) {
                        ForEach([("window", Surface.window), ("panel", .panel), ("card", .card), ("inset", .inset)], id: \.0) { name, kind in
                            Text(name).font(.system(size: 12, weight: .medium))
                                .frame(width: 130, height: 80)
                                .surface(kind)
                        }
                        VStack(spacing: Layout.rowGap) {
                            Text("row").frame(maxWidth: .infinity, minHeight: 24).surface(.row)
                            Text("row hovered").frame(maxWidth: .infinity, minHeight: 24).surface(.row, hovered: true)
                            Text("row selected").frame(maxWidth: .infinity, minHeight: 24).surface(.row, selected: true)
                        }
                        .font(.system(size: 11))
                        .padding(Spacing.xs)
                        .frame(width: 160)
                        .surface(.card)
                    }
                } }

                if on(1) { group("Buttons: role × size") {
                    Grid(alignment: .leading, horizontalSpacing: Layout.gutter, verticalSpacing: Layout.gutter) {
                        ForEach(ActionRole.allCases, id: \.self) { role in
                            GridRow {
                                Text(String(describing: role)).font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                                ForEach(ActionSize.allCases, id: \.self) { size in
                                    Button("Action", systemImage: "sparkles") {}.buttonStyle(.action(role, size))
                                }
                                Button("Disabled", systemImage: "hand.raised") {}.buttonStyle(.action(role, .regular)).disabled(true)
                            }
                        }
                    }
                } }

                if on(1) { group("Toolbar icon buttons (.toolbarIcon)") {
                    HStack(spacing: Spacing.xl) {
                        ForEach([("General", AccentHue.brand), ("Dev", AccentHue.dev)], id: \.0) { name, hue in
                            HStack(spacing: Spacing.s) {
                                ToolbarIcon {
                                    Button {} label: { Label("Sidebar", systemImage: "sidebar.left") }
                                    Button {} label: { Label("Scan Again", systemImage: "arrow.clockwise") }
                                    Button {} label: { Label("Back", systemImage: "chevron.left") }.disabled(true)
                                    Menu { Button("Home Folder") {} } label: { Label("Scope", systemImage: "scope") }
                                }
                                Text(name).font(.caption).foregroundStyle(Palette.secondaryText)
                            }
                            .environment(\.chromeAccent, hue)
                        }
                    }
                } }

                if on(1) { group("Segmented control") {
                    VStack(alignment: .leading, spacing: Layout.gutter) {
                        SegmentedControl("Demo", selection: $segment,
                                         segments: [Segment(0, "Overview"), Segment(1, "Processes"), Segment(2, "Background")], size: .large)
                        SegmentedControl("Demo", selection: $segment,
                                         segments: [Segment(0, "Sunburst", symbol: "circle.circle"), Segment(1, "Treemap", symbol: "square.grid.2x2"),
                                                    Segment(2, "List", symbol: "list.bullet")])
                        SegmentedControl("Demo", selection: $small,
                                         segments: ["Full", "Subtle", "Off"].map { Segment($0, $0) }, size: .small)
                    }
                } }

                if on(1) { group("Badges") {
                    HStack(spacing: Spacing.s) {
                        ForEach([SafetyTier.safe, .review, .personal], id: \.self) { t in
                            Badge(t.title, symbol: Palette.tierSymbol(t), tint: Palette.tier(t))
                        }
                        Badge("App Store")
                        Badge("Homebrew")
                        Badge("Keep", symbol: "star.fill", tint: Palette.tier(.safe))
                        Badge("Below 10%", symbol: "exclamationmark.triangle.fill", tint: .orange)
                    }
                } }

                if on(1) { group("Stat tiles") {
                    HStack(spacing: Layout.gutter) {
                        byteTile("Used", 346_040_000_000, symbol: "internaldrive.fill", tint: accent.color)
                        countTile("Updates", 6, symbol: "arrow.down.circle.fill", tint: AccentHue.updater.color)
                        GlassStatTile("CPU", value: "12", unit: "%", numeric: 12, symbol: "cpu.fill", tint: AccentHue.performance.color)
                    }
                } }

                if on(2) { group("Data formats") {
                    Grid(alignment: .leading, horizontalSpacing: Spacing.xl, verticalSpacing: Spacing.s) {
                        GridRow { label("Size"); Text(Formats.size(12_345_678_901)); Text(Formats.size(0)) }
                        GridRow { label("Count"); Text(Formats.count(1, "file")); Text(Formats.count(2_412, "copy", "copies")) }
                        GridRow { label("Date (hover)"); DateLabel(.now.addingTimeInterval(-3 * 86400)); DateLabel(.now.addingTimeInterval(-400)) }
                        GridRow { label("Duration"); Text(Formats.duration(.milliseconds(420))); Text(Formats.duration(.seconds(95))) }
                        GridRow {
                            label("Path (hover)")
                            PathLabel(NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData/Macnolia-abcdef/Build").frame(width: 260)
                            Text(" ")
                        }
                    }
                    .font(.system(size: 12.5))
                } }

                if on(2) { group("Rows and section header") {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionHeader("In this folder", count: 3) { Text("12.4 GB").font(.caption).foregroundStyle(Palette.secondaryText) }
                        VStack(spacing: Layout.rowGap) {
                            ListRow("Developer") { IconTile(symbol: "hammer", accent: .developer, size: 28) }
                                subtitle: { Text("~/Developer") } trailing: { SizeText(29_960_000_000) }
                            ListRow("Movies", selected: true) { IconTile(symbol: "film", accent: .largeFiles, size: 28) }
                                subtitle: { Text("Selected row") } trailing: { SizeText(852_500_000) }
                            ListRow("Small files") { IconTile(symbol: "square.stack.3d.up", accent: .brand, size: 28) }
                                trailing: { SizeText(12_000_000, dimmed: true) }
                        }
                        .padding(Spacing.xs)
                        .surface(.card)
                    }
                    .frame(width: 460)
                } }

                if on(2) { group("States") {
                    HStack(alignment: .top, spacing: Layout.gutter) {
                        StateView(.empty, symbol: "square.on.square", accent: .duplicates, title: "No duplicates",
                                  detail: "None of 1 MB or more in Home")
                            .surface(.card)
                        StateView(.loading, symbol: "arrow.triangle.2.circlepath", accent: .updater,
                                  orbit: AppModule.updater.orbit, title: "Checking for updates…", detail: "18 of 44")
                            .surface(.card)
                        StateView(.permission, symbol: "lock", accent: .smartScan, title: "Full Disk Access is off",
                                  detail: "Caches in Mail, Safari and Messages stay hidden") {
                            Button("Open System Settings", systemImage: "gearshape") {}.buttonStyle(.action(.primary))
                        }
                        .surface(.card)
                    }
                } }

                if on(3) { group("Flow sheet: confirm, working, done") {
                    GalleryFlowDemo()
                } }

                if on(5) { group("Scanning scenes: one motif per kind of module") {
                    let motifs: [(ScanMotif, AppModule, String)] = [
                        (.rings, .spaceMap, "Rings"), (.pairs, .duplicates, "Pairs"), (.devices, .simulators, "Devices"),
                        (.folders, .projects, "Folders"), (.bars, .oldLargeFiles, "Bars"), (.refresh, .updater, "Refresh"),
                        (.apps, .uninstaller, "Apps"), (.sweep, .models, "Sweep"),
                    ]
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.m), count: 4), spacing: Spacing.m) {
                        ForEach(motifs, id: \.2) { m in
                            VStack(spacing: Spacing.s) {
                                ScanMotifView(motif: m.0, accent: m.1.accent).frame(width: 230, height: 170)
                                Text(m.2).font(Typography.cardDetail).foregroundStyle(Palette.secondaryText)
                            }
                            .padding(Spacing.s)
                            .surface(.card)
                        }
                    }
                } }

                if on(5) { group("Scanning scene") {
                    ScanScene(module: .duplicates, motif: .pairs, title: "Comparing files…",
                              detail: "Same size first, then the first bytes, then every byte.",
                              counters: [.init(label: "Files", value: "12 408"), .init(label: "Pairs so far", value: "37")],
                              current: "~/Pictures/Exports/2024/IMG_2231.jpg", progress: 0.42, cancel: {})
                        .frame(height: 620)
                        .surface(.panel)
                } }

                if on(4) { group("Dev backdrop: Flow, idle and scanning") {
                    HStack(spacing: Spacing.m) {
                        ForEach([ParticleMode.idle, .scanning], id: \.self) { mode in
                            FlowField(mode: mode, density: .full, focus: CGPoint(x: 260, y: 130))
                                .frame(height: 220)
                                .background(Color(hex: 0x050B18))
                                .clipShape(.rect(cornerRadius: Radius.card))
                        }
                    }
                } }

                if on(4) { group("Module landing: what every module shows before it starts") {
                    ModuleLanding(module: .duplicates)
                        .frame(height: 620)
                        .surface(.panel)
                } }

                if on(6) { group("Every module's landing (all \(AppModule.allCases.count) share ModuleLanding)") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Spacing.m)], spacing: Spacing.m) {
                        ForEach(AppModule.allCases) { m in
                            ModuleLanding(module: m)
                                .frame(width: 980, height: 660)
                                .scaleEffect(0.3, anchor: .topLeading)
                                .frame(width: 294, height: 198, alignment: .topLeading)
                                .clipped()
                                .surface(.card)
                                .allowsHitTesting(false)
                        }
                    }
                } }

                if on(2) { group("Module tiles and emblems") {
                    HStack(spacing: Spacing.l) {
                        ForEach(AppModule.allCases) { m in
                            VStack(spacing: Spacing.s) {
                                IconTile(symbol: m.symbol, accent: m.accent, size: 32)
                                Text(m.title).font(.system(size: 10)).foregroundStyle(Palette.secondaryText).lineLimit(1)
                            }
                            .frame(width: 84)
                        }
                    }
                } }
            }
            .padding(Layout.page)
        }
        .moduleAccent(accent)
        .background {
            FluidBackdrop(accent: accent, state: .idle)
                .ignoresSafeArea()
        }
        .frame(minWidth: 980, minHeight: 700)
        .task {
            // Opened from the command line next to the main window: make it the key window so
            // prominent glass shows its active colour in screenshots.
            try? await Task.sleep(for: .milliseconds(600))
            NSApp.windows.first { $0.title == "Design Gallery" }?.makeKeyAndOrderFront(nil)
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(Palette.secondaryText)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(0.6).foregroundStyle(Palette.secondaryText)
            content()
        }
    }
}
/// The shared flow sheet with made-up rows, in each stage, and a Play button that runs the
/// stages with timers. Nothing here touches a file.
private struct GalleryFlowDemo: View {
    private struct Row: Identifiable {
        var id: String { title }
        var title: String, detail: String, symbol: String, accent: AccentHue, bytes: Int64
    }

    private let rows: [Row] = [
        .init(title: "App caches", detail: "12 items · Safari, Slack, Spotify and 9 more", symbol: "square.stack.3d.up",
              accent: .systemJunk, bytes: 1_840_000_000),
        .init(title: "Xcode", detail: "2 items · DerivedData, module cache", symbol: "hammer", accent: .developer, bytes: 6_210_000_000),
        .init(title: "Package caches", detail: "3 items · SwiftPM, Cargo, Gradle", symbol: "shippingbox", accent: .projects,
              bytes: 2_400_000_000),
        .init(title: "Logs and crash reports", detail: "7 items · older than two weeks", symbol: "doc.text.magnifyingglass",
              accent: .performance, bytes: 96_000_000),
    ]
    @State private var stage: FlowStage = {
        switch AppSettings.args.first(where: { $0.hasPrefix("--flow-stage=") })?.split(separator: "=").last {
        case "working": .working
        case "done": .done
        default: .confirm
        }
    }()
    @State private var finished: Int = {
        AppSettings.args.contains("--flow-stage=working") ? 2 : AppSettings.args.contains("--flow-stage=done") ? 4 : 0
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                Picker("Stage", selection: $stage) {
                    Text("Confirm").tag(FlowStage.confirm)
                    Text("Working").tag(FlowStage.working)
                    Text("Done").tag(FlowStage.done)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Button("Play", systemImage: "play.fill") { Task { await play() } }
                    .buttonStyle(.action(.secondary, .small))
            }
            sheet
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        }
    }

    private var moved: Int64 {
        stage == .confirm ? rows.map(\.bytes).reduce(0, +)
            : rows.prefix(finished).enumerated().map { $0.offset == 3 && stage == .done ? 0 : $0.element.bytes }.reduce(0, +)
    }

    private var sheet: some View {
        FlowSheet(stage: stage, accent: .smartScan, symbol: "trash",
                  title: stage == .confirm ? "Move 24 items to the Trash" : stage == .working ? "Moving to the Trash" : "Moved to the Trash",
                  subtitle: stage == .confirm ? "Caches, logs and build files that rebuild on their own."
                      : stage == .working ? "Checking and moving \(rows[min(finished, rows.count - 1)].title)"
                      : "1 item left alone, listed below with the reason.",
                  total: moved, totalCaption: stage == .confirm ? "to move" : stage == .working ? "moved so far" : "moved to the Trash",
                  progress: Double(finished) / Double(rows.count), cheer: "Lighter already.") {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                if i > 0 { Divider().padding(.leading, 54).opacity(0.5) }
                FlowRow(r.title, detail: stage == .done && i == 3 ? "Left alone: it changed after the scan" : r.detail,
                        bytes: r.bytes, state: state(i), expanded: false) {
                    SymbolBadge(symbol: r.symbol, accent: r.accent, size: 30)
                }
            }
        } note: {
            FlowNote(stage == .done ? "Until you empty the Trash, everything here can be put back where it was."
                     : "Goes to the Trash, where you can put it back. Each item is checked again just before it moves.",
                     symbol: "arrow.uturn.backward.circle", tint: AccentHue.success.color)
        } leading: {
            if stage == .done {
                Button("Show Receipt", systemImage: "doc.text") {}.buttonStyle(.action(.tertiary, .regular))
                Button("Put Back All", systemImage: "arrow.uturn.backward") {}.buttonStyle(.action(.secondary, .large))
            }
        } trailing: {
            switch stage {
            case .confirm:
                Button("Cancel") {}.buttonStyle(.action(.secondary, .large))
                Button("Move to Trash", systemImage: "trash") { Task { await play() } }.buttonStyle(.action(.primary, .large))
            case .working:
                Button("Stop", systemImage: "stop.fill") {}.buttonStyle(.action(.secondary, .large))
            case .done:
                Button("Done") { stage = .confirm; finished = 0 }.buttonStyle(.action(.primary, .large))
            }
        }
    }

    private func state(_ i: Int) -> FlowRowState {
        switch stage {
        case .confirm: .listed
        case .working: i < finished ? .done : i == finished ? .working : .waiting
        case .done: i == 3 ? .partly : .done
        }
    }

    @MainActor private func play() async {
        finished = 0
        withAnimation(Motion.morph) { stage = .working }
        for i in 1...rows.count {
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(Motion.settle) { finished = i }
        }
        withAnimation(Motion.morph) { stage = .done }
    }
}
#endif
