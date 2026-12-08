import AppKit
import DesignSystem
import ScanEngine
import SwiftUI

/// The storage overview behind the sidebar's free-space badge: one bar of the whole disk in the
/// categories Apple's Storage settings use, each with a short explanation and the module that
/// helps with it. Measured read-only; System Data is an estimate and says so.
@MainActor @Observable
final class StorageOverviewStore {
    static let shared = StorageOverviewStore()

    private(set) var breakdown: StorageBreakdown?
    private(set) var measuring = false
    private(set) var measuredAt: Date?
    private var pending: Set<StorageCategory> = []
    private var task: Task<Void, Never>?

    /// Measures again unless a result from the last ten minutes is still fresh.
    func refresh(force: Bool = false) {
        if !force, let at = measuredAt, Date().timeIntervalSince(at) < 600 { return }
        guard !measuring, let v = VolumeInfo.read(for: URL(fileURLWithPath: NSHomeDirectory())) else { return }
        let fda = FullDiskAccess.check() == .granted
        var b = StorageBreakdown.empty(total: v.total, available: v.available, purgeable: v.purgeable, fullDiskAccess: fda)
        // Keep earlier numbers on screen while measuring again.
        if let old = breakdown {
            for i in b.rows.indices { b.rows[i].bytes = old.rows.first { $0.category == b.rows[i].category }?.bytes }
        }
        breakdown = b
        measuring = true
        let locked = Set(b.rows.filter(\.locked).map(\.category))
        pending = Set(StorageCategory.allCases.filter { $0 != .systemData && !locked.contains($0) })
        let home = FileManager.default.homeDirectoryForCurrentUser
        task = Task { [weak self] in
            let (stream, sink) = AsyncStream.makeStream(of: (StorageCategory, Int64?).self)
            Task.detached(priority: .userInitiated) {
                await StorageBreakdown.measure(home: home, fullDiskAccess: fda) { sink.yield(($0, $1)) }
                sink.finish()
            }
            for await (category, bytes) in stream {
                guard let self else { return }
                self.land(category, bytes)
            }
            guard let self else { return }
            animate(Motion.settle) {
                self.breakdown?.settle()
                self.measuring = false
            }
            self.measuredAt = Date()
        }
    }

    private func land(_ category: StorageCategory, _ bytes: Int64?) {
        pending.remove(category)
        guard var b = breakdown, let i = b.rows.firstIndex(where: { $0.category == category }) else { return }
        b.rows[i].bytes = bytes ?? 0
        if pending.isEmpty { b.settle() }
        animate(Motion.settle) { breakdown = b }
    }
}

extension StorageCategory {
    var color: Color {
        switch self {
        case .applications: AccentHue.uninstaller.color
        case .documents: AccentHue.largeFiles.color
        case .photos: AccentHue(hue: 0.92, saturation: 0.55).color
        case .media: AccentHue(hue: 0.78, saturation: 0.5).color
        case .iCloud: AccentHue.brand.color
        case .developer: AccentHue.dev.color
        case .mail: AccentHue.duplicates.color
        case .trash: AccentHue.performance.color
        case .macOS: Color.gray
        case .systemData: Color.gray.opacity(0.55)
        }
    }

    var symbol: String {
        switch self {
        case .applications: "app.badge"
        case .documents: "doc.on.doc"
        case .photos: "photo.on.rectangle"
        case .media: "music.note.tv"
        case .iCloud: "icloud"
        case .developer: "hammer"
        case .mail: "envelope"
        case .trash: "trash"
        case .macOS: "apple.logo"
        case .systemData: "gearshape.2"
        }
    }

    /// Where Macnolia helps with this kind of space.
    var help: (label: String, module: AppModule)? {
        switch self {
        case .applications: ("Uninstaller", .uninstaller)
        case .documents, .media: ("Old & Large Files", .oldLargeFiles)
        case .photos: ("Duplicates", .duplicates)
        case .iCloud, .mail: ("Space Map", .spaceMap)
        case .developer: ("Smart Dev Clean", .smartDevClean)
        case .systemData: ("System Junk", .systemJunk)
        case .trash, .macOS: nil
        }
    }
}

/// The centred glass panel. Opened from the sidebar's free-space badge.
struct StorageOverview: View {
    @Environment(AppModel.self) private var model
    @Environment(MenuBarModel.self) private var disk
    @State private var store = StorageOverviewStore.shared
    @State private var hovered: StorageCategory?
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            header
            bar
            legend
            Divider().opacity(0.5)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(rows) { row in categoryRow(row) }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .frame(maxHeight: 340)
            footer
        }
        .padding(Spacing.xl)
        .frame(width: 640)
        .background(.thickMaterial, in: .rect(cornerRadius: 28))
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .shadow(color: .black.opacity(0.25), radius: 40, y: 16)
        .onAppear { store.refresh() }
    }

    private var breakdown: StorageBreakdown? { store.breakdown }

    private var rows: [StorageBreakdown.Row] {
        (breakdown?.rows ?? []).sorted { a, b in
            if (a.bytes ?? -1) != (b.bytes ?? -1) { return (a.bytes ?? -1) > (b.bytes ?? -1) }
            return a.category.rawValue < b.category.rawValue
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(VolumeInfo.read(for: URL(fileURLWithPath: NSHomeDirectory()))?.name ?? "Macintosh HD")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                if let v = disk.volume {
                    // The same live figure as the sidebar, not the one from when the panel measured.
                    Text("\(Formats.size(v.free)) free of \(Formats.size(v.total))")
                        .contentTransition(.numericText(value: Double(v.free)))
                        .animation(Motion.count, value: v.free)
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            Spacer()
            if store.measuring {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Measuring…").font(.system(size: 12)).foregroundStyle(Palette.secondaryText)
                }
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .keyboardShortcut(.cancelAction)
            .help("Close")
        }
    }

    /// One bar of the whole disk: each category in its colour, free space last.
    private var bar: some View {
        GeometryReader { geo in
            let b = breakdown
            let total = Double(max(1, b?.total ?? 1))
            HStack(spacing: 2) {
                ForEach(rows.filter { ($0.bytes ?? 0) > 0 }) { row in
                    let w = max(3, geo.size.width * Double(row.bytes ?? 0) / total - 2)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(row.category.color.gradient)
                        .frame(width: w)
                        .opacity(hovered == nil || hovered == row.category ? 1 : 0.35)
                        .help("\(row.category.title): \(Formats.size(row.bytes ?? 0))")
                }
                Spacer(minLength: 0)
            }
            .frame(height: 26)
            .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 7))
            .clipShape(.rect(cornerRadius: 7))
            .animation(Motion.settle, value: rows.map(\.bytes))
        }
        .frame(height: 26)
    }

    private var legend: some View {
        HStack(spacing: Spacing.m) {
            ForEach(rows.filter { ($0.bytes ?? 0) > 0 }.prefix(6)) { row in
                HStack(spacing: 5) {
                    Circle().fill(row.category.color).frame(width: 8, height: 8)
                    Text(row.category.title).font(.system(size: 11)).foregroundStyle(Palette.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                Circle().stroke(Color.primary.opacity(0.3)).frame(width: 8, height: 8)
                Text("Free").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
            }
        }
    }

    private func categoryRow(_ row: StorageBreakdown.Row) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: row.category.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(row.category.color.gradient, in: .rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.category.title).font(.system(size: 13, weight: .medium))
                    if row.estimated { Badge("Estimate") }
                }
                Text(row.locked ? "Measured once Macnolia has Full Disk Access. Until then it is part of System Data."
                                : explanation(row))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.s)
            Group {
                if row.locked {
                    Image(systemName: "lock").foregroundStyle(.tertiary)
                } else if let bytes = row.bytes {
                    Text(Formats.size(bytes)).monospacedDigit().contentTransition(.numericText(value: Double(bytes)))
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .frame(minWidth: 70, alignment: .trailing)
            if row.locked {
                Button("Allow Access") { FullDiskAccess.openSettings() }
                    .buttonStyle(.action(.tertiary, .small))
                    .frame(width: 128, alignment: .trailing)
                    .help("Opens Privacy & Security, where you can turn on Full Disk Access for Macnolia")
            } else if let help = row.category.help {
                Button(help.label) {
                    model.selection = help.module
                    close()
                }
                .buttonStyle(.action(.tertiary, .small))
                .frame(width: 128, alignment: .trailing)
            } else if row.category == .trash, !row.locked {
                Button("Show Trash") {
                    NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
                }
                .buttonStyle(.action(.tertiary, .small))
                .frame(width: 128, alignment: .trailing)
            } else {
                Color.clear.frame(width: 128, height: 1)
            }
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, 7)
        .background(hovered == row.category ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 10))
        .onHover { inside in hovered = inside ? row.category : (hovered == row.category ? nil : hovered) }
    }

    private func explanation(_ row: StorageBreakdown.Row) -> String {
        guard row.category == .systemData else { return row.category.explanation }
        let locked = rows.filter(\.locked).map(\.category.title)
        guard !locked.isEmpty else { return row.category.explanation }
        return "Caches, logs, app support files, virtual memory and snapshots, plus the \(locked.count) locked folders below until they can be measured."
    }

    private var footer: some View {
        HStack(spacing: Spacing.s) {
            if let v = disk.volume, v.purgeable > 0 {
                Image(systemName: "info.circle").foregroundStyle(Palette.secondaryText)
                Text("Of the free space, \(Formats.size(v.purgeable)) is still in use and macOS frees it on its own when needed.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
            }
            Spacer(minLength: 0)
            Button("Open Space Map", systemImage: "chart.pie") {
                model.selection = .spaceMap
                close()
            }
            .buttonStyle(.action(.secondary, .regular))
        }
    }
}

/// Dims the window and shows the overview in the middle; a click outside closes it.
struct StorageOverviewHost: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        content.overlay {
            if model.showStorage {
                ZStack {
                    Color.black.opacity(0.22)
                        .ignoresSafeArea()
                        .onTapGesture { close() }
                        .transition(.opacity)
                    StorageOverview(close: close)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                }
            }
        }
        .animation(Motion.morph, value: model.showStorage)
    }

    private func close() { model.showStorage = false }
}
