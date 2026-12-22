import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// The sidebar: the Macnolia mark, five entries with a live figure each, the way into the
/// developer tools, and a small disk gauge with Settings at the bottom. It sits straight on the
/// window's backdrop, so there is no seam between it, the toolbar and the content. The selection
/// is a glass pill that slides from row to row.
struct SidebarView: View {
    @Binding var selection: AppModule?
    @Environment(AppModel.self) private var model
    @Namespace private var pill
    @State private var hovered: AppModule.Hub?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    brand
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.mode.hubs) { row($0) }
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
            .scrollBounceBehavior(.basedOnSize)
            ModeRow()
                .padding(.horizontal, Spacing.m)
                .padding(.bottom, Spacing.xs)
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

    private func row(_ hub: AppModule.Hub) -> some View {
        let selected = (selection ?? model.mode.firstModule).hub == hub
        return Button {
            withAnimation(Motion.pill) { model.open(hub) }
        } label: {
            HStack(spacing: Spacing.s + 2) {
                IconTile(symbol: hub.symbol, accent: hub.accent, size: 26)
                    .scaleEffect(hovered == hub && !selected ? 1.06 : 1)
                Text(hub.title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: Spacing.xs)
                SidebarFigure(hub: hub)
            }
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 7)
            .contentShape(.rect)
            .background {
                if selected {
                    Color.clear
                        .glass(.rect(cornerRadius: 13, style: .continuous), tint: hub.accent.color.opacity(0.16), interactive: true)
                        .matchedGeometryEffect(id: "pill", in: pill)
                } else if hovered == hub {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                }
            }
        }
        .buttonStyle(.plain)
        .help(hub.summary)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { hovered = inside ? hub : (hovered == hub ? nil : hovered) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The way between the two halves of the app, in words: developer tools from General, and back.
private struct ModeRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        let dev = model.mode == .dev
        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.morph) { model.toggleMode() }
        } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: dev ? "chevron.left" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26)
                Text(dev ? "Back to My Mac" : "Developer Tools").font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 0)
                if !dev { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.6) }
            }
            .foregroundStyle(hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.secondaryText))
            .padding(.horizontal, Spacing.s)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovered ? 0.055 : 0)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovered = h } }
        .help(dev ? "Your files, apps and the Mac (⇧⌘D)" : "Projects, worktrees, simulators and models (⇧⌘D)")
    }
}

/// The switch at the top of the window for an entry with more than one screen.
struct HubSwitch: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hub = (model.selection ?? model.mode.firstModule).hub
        if hub.modules.count > 1 {
            SegmentedControl(hub.title, selection: Binding(get: { model.selection ?? hub.modules[0] },
                                                           set: { new in withAnimation(Motion.settle) { model.selection = new } }),
                             segments: hub.modules.map { Segment($0, $0.tabTitle) })
                .moduleAccent((model.selection ?? hub.modules[0]).accent)
                .id(hub)
                .transition(.opacity)
        }
    }
}

/// The live figure on the right of a sidebar row, or a pulsing dot while something under it works.
private struct SidebarFigure: View {
    let hub: AppModule.Hub
    @Environment(ScanStore.self) private var scan
    @Environment(CareStore.self) private var care
    @Environment(CleanStore.self) private var clean
    @Environment(DiskMapStore.self) private var map
    @Environment(OldLargeStore.self) private var oldLarge
    @Environment(DuplicatesStore.self) private var duplicates
    @Environment(AppsStore.self) private var apps

    var body: some View {
        Group {
            if busy {
                ActivityDot(color: hub.accent.color)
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
        switch hub {
        case .home: scan.phase == .scanning || care.phase == .running
        case .space: map.phase == .indexing
        case .files: oldLarge.phase == .indexing || duplicates.phase == .indexing || duplicates.phase == .hashing
        case .apps: apps.phase == .listing || apps.checking
        default: false
        }
    }

    /// One figure, and only when it says there is something to do.
    private var figure: (text: String, value: Double)? {
        switch hub {
        case .home:
            guard scan.phase == .done, care.phase != .finished else { return nil }
            let b = clean.eligible(scan.selectedItems()).map(\.size).sum()
            return b.bytes >= Formats.cleanBelow ? (b.formatted, Double(b.bytes)) : nil
        case .files:
            let b = ByteCount(duplicates.phase == .done ? duplicates.report.reclaimable : 0)
            return b.bytes >= Formats.cleanBelow ? (b.formatted, Double(b.bytes)) : nil
        case .apps:
            let n = apps.checkedAt == nil ? 0 : apps.available.count
            return n > 0 ? (Formats.count(n, "update"), Double(n)) : nil
        default:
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
                        .lineLimit(1)
                        .fixedSize()
                        .animation(Motion.count, value: available.bytes)
                        Text(low ? "Space is low" : disk.volume.map { "of \(Formats.size($0.total))" } ?? " ")
                            .font(.system(size: 10.5))
                            .foregroundStyle(low ? AnyShapeStyle(Color.orange) : AnyShapeStyle(Palette.secondaryText))
                            .lineLimit(1)
                            .fixedSize()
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
            .glass(.circle, interactive: true)
            .help("Settings")
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.s)
        .accessibilityElement(children: .contain)
    }
}
