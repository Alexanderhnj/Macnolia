import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// The sidebar: the Macnolia mark, the modules in four groups with a live figure each, and a
/// small disk gauge with Settings at the bottom. It sits straight on the window's backdrop, so
/// there is no seam between it, the toolbar and the content. The selection is a glass pill that
/// slides from row to row.
struct SidebarView: View {
    @Binding var selection: AppModule?
    @Environment(AppModel.self) private var model
    @Namespace private var pill
    @State private var hovered: AppModule?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    brand
                    VStack(alignment: .leading, spacing: Spacing.l) {
                        ForEach(model.mode.sections, id: \.self) { section in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.rawValue.uppercased())
                                    .font(.system(size: 10, weight: .semibold, design: model.mode == .dev ? .monospaced : .default))
                                    .tracking(0.7)
                                    .foregroundStyle(Palette.tertiaryText)
                                    .padding(.leading, Spacing.m)
                                    .padding(.bottom, Spacing.xs)
                                ForEach(section.modules) { row($0) }
                            }
                        }
                    }
                    .id(model.mode)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: model.mode == .dev ? 18 : -18)),
                        removal: .opacity))
                }
                .padding(.horizontal, Spacing.m)
                .padding(.bottom, Spacing.l)
            }
            .scrollIndicators(.never)
            .scrollEdgeEffectStyle(.hard, for: .bottom)
            SidebarFooter()
                .padding(.horizontal, Spacing.m)
                .padding(.bottom, Spacing.m)
        }
    }

    private var brand: some View {
        HStack(spacing: Spacing.s) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 30, height: 30)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.logoFrame = $0 }
                .accessibilityHidden(true)
            Text(AppBrand.displayName)
                .font(.system(size: 16, weight: .bold, design: .rounded))
        }
        .padding(.leading, Spacing.xs)
        .padding(.top, Spacing.xs)
    }

    private func row(_ module: AppModule) -> some View {
        let selected = (selection ?? model.mode.firstModule) == module
        return Button {
            withAnimation(Motion.pill) { selection = module }
        } label: {
            HStack(spacing: Spacing.s + 2) {
                IconTile(symbol: module.symbol, accent: module.accent, size: 24)
                    .scaleEffect(hovered == module && !selected ? 1.06 : 1)
                Text(module.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: Spacing.xs)
                SidebarFigure(module: module)
            }
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 6)
            .contentShape(.rect)
            .background {
                if selected {
                    Color.clear
                        .glassEffect(.regular.tint(module.accent.color.opacity(0.16)).interactive(),
                                     in: .rect(cornerRadius: 11, style: .continuous))
                        .matchedGeometryEffect(id: "pill", in: pill)
                } else if hovered == module {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                }
            }
        }
        .buttonStyle(.plain)
        .help(module.summary)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { hovered = inside ? module : (hovered == module ? nil : hovered) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The live figure on the right of a sidebar row, or a pulsing dot while that module works.
private struct SidebarFigure: View {
    let module: AppModule
    @Environment(ScanStore.self) private var scan
    @Environment(DiskMapStore.self) private var map
    @Environment(MenuBarModel.self) private var disk
    @Environment(OldLargeStore.self) private var oldLarge
    @Environment(DuplicatesStore.self) private var duplicates
    @Environment(AppsStore.self) private var apps
    @Environment(PerformanceStore.self) private var performance

    var body: some View {
        Group {
            if busy {
                ActivityDot(color: module.accent.color)
            } else if let figure {
                Text(figure.text)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText(value: figure.value))
                    .animation(Motion.count, value: figure.value)
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.8)))
        .animation(Motion.settle, value: busy)
    }

    private var busy: Bool {
        switch module {
        case .smartScan, .systemJunk, .developerAI: scan.phase == .scanning
        case .spaceMap: map.phase == .indexing
        case .oldLargeFiles: oldLarge.phase == .indexing
        case .duplicates: duplicates.phase == .indexing || duplicates.phase == .hashing
        case .uninstaller: apps.phase == .listing
        case .updater: apps.checking
        case .performance, .memory: false
        case .smartDevClean, .projects, .worktrees, .simulators, .devProcesses, .models, .whatGrew: false
        }
    }

    private var figure: (text: String, value: Double)? {
        func bytes(_ b: ByteCount) -> (String, Double)? { b.bytes > 0 ? (b.formatted, Double(b.bytes)) : nil }
        switch module {
        case .smartScan:
            guard scan.phase == .done else { return nil }
            return bytes(scan.selectedTotal(nil))
        case .systemJunk:
            guard scan.phase == .done else { return nil }
            return bytes(scan.selectedTotal(.systemJunk))
        case .developerAI:
            guard scan.phase == .done else { return nil }
            return bytes(scan.selectedTotal(.developerAI))
        case .spaceMap:
            guard let v = disk.volume, v.total > 0 else { return nil }
            let free = Double(v.free) / Double(v.total)
            return ("\(Int((free * 100).rounded()))% free", free * 100)
        case .oldLargeFiles:
            // The same number as the Files tile: what the current filters show.
            guard oldLarge.phase == .done, !oldLarge.shown.isEmpty else { return nil }
            return ("\(oldLarge.shown.count)", Double(oldLarge.shown.count))
        case .duplicates:
            guard duplicates.phase == .done else { return nil }
            return bytes(ByteCount(duplicates.report.reclaimable))
        case .uninstaller:
            guard apps.phase == .done else { return nil }
            return ("\(apps.userApps.count)", Double(apps.userApps.count))
        case .updater:
            guard apps.checkedAt != nil else { return nil }
            let n = apps.available.count
            return n == 0 ? ("✓", 0) : ("\(n)", Double(n))
        case .performance:
            guard let cpu = performance.cpu else { return nil }
            let v = (cpu.total * 100).rounded()
            return ("\(Int(v))%", v)
        case .memory:
            guard let m = performance.memory, m.total > 0 else { return nil }
            let v = (Double(m.used) / Double(m.total) * 100).rounded()
            return ("\(Int(v))% used", v)
        case .smartDevClean, .projects, .worktrees, .simulators, .devProcesses, .models, .whatGrew:
            return nil
        }
    }
}

private struct ActivityDot: View {
    let color: Color
    @State private var on = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .shadow(color: color.opacity(0.8), radius: on ? 4 : 1)
            .opacity(on ? 1 : 0.45)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { on = true }
            }
            .accessibilityLabel("Working")
    }
}

/// Free space as a small ring with rolling numbers, and the way to Settings.
private struct SidebarFooter: View {
    @Environment(MenuBarModel.self) private var disk
    @Environment(AppModel.self) private var model
    @AppStorage(Prefs.lowDiskThreshold) private var threshold = 0.10
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button { model.showStorage = true } label: {
                HStack(spacing: Spacing.s) {
                    let free = disk.freeFraction
                    // Same rule as the menu bar and the low-disk notification (share and 20 GB cap).
                    let low = threshold > 0 && disk.isLow
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.1), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: max(0.001, min(1, 1 - free)))
                            .stroke(low ? AnyShapeStyle(Color.orange.gradient) : AnyShapeStyle(AccentHue.brand.color.gradient),
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(Motion.settle, value: free)
                    }
                    .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        let available = ByteCount(disk.freeBytes)
                        let parts = available.bytes == 0 ? (value: "–", unit: "") : available.parts
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(parts.value)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: Double(available.bytes)))
                            Text(parts.unit + " free")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.secondaryText)
                        }
                        .animation(Motion.count, value: available.bytes)
                        Text(low ? "Space is low" : (disk.volume?.name ?? "Macintosh HD"))
                            .font(.system(size: 10))
                            .foregroundStyle(low ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                        .shadow(color: AccentHue.brand.color.opacity(hovering ? 0.35 : 0), radius: 10)
                }
                .offset(y: hovering ? -1.5 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Motion.settle) { hovering = h } }
            .help("See what uses your disk")
            .accessibilityLabel("Storage overview")
            Spacer(minLength: 0)
            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .help("Settings")
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.s)
        .accessibilityElement(children: .contain)
    }
}
