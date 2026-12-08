import CleanerCore
import DesignSystem
import SwiftUI

/// The one header anatomy: emblem, title, at most one short line of real information (a
/// state, not a description), an optional info button for the details, and glass stat tiles
/// on the right whose numbers roll. The tiles wrap below the title when the window is narrow.
struct ModuleHeader<Tiles: View>: View {
    let module: AppModule
    /// A short line of state ("Checked 2 minutes ago"). Leave it out when it would only describe.
    var subtitle: String?
    /// Details that matter but not at a glance: shown in a popover from the info button.
    var info: String?
    var active = false
    @ViewBuilder var tiles: Tiles
    @State private var showInfo = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Layout.gutter) {
                titleBlock
                Spacer(minLength: Spacing.l)
                HStack(spacing: Layout.gutter) { tiles }.fixedSize()
            }
            VStack(alignment: .leading, spacing: Spacing.m) {
                titleBlock
                HStack(spacing: Layout.gutter) { tiles }.fixedSize()
            }
        }
        .animation(Motion.settle, value: active)
    }

    private var titleBlock: some View { titleContent.backdropMask() }

    private var titleContent: some View {
        HStack(spacing: Spacing.xs) {
            ModuleEmblem(symbol: module.symbol, accent: module.accent, size: 46, orbit: module.orbit, active: active)
                .frame(width: 84, height: 70)
                .padding(.leading, -Spacing.m)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(module.title)
                        .font(Typography.screenTitle)
                    if let info {
                        Button { showInfo.toggle() } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.secondaryText)
                        .help("About \(module.title)")
                        .popover(isPresented: $showInfo, arrowEdge: .bottom) {
                            Text(info)
                                .font(.system(size: 12.5))
                                .lineSpacing(2)
                                .frame(width: 300, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(Spacing.l)
                        }
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                }
            }
        }
    }
}

extension ModuleHeader where Tiles == EmptyView {
    init(module: AppModule, subtitle: String? = nil, info: String? = nil, active: Bool = false) {
        self.init(module: module, subtitle: subtitle, info: info, active: active) { EmptyView() }
    }
}

/// A stat tile for a byte count: the number rolls, the unit follows.
@MainActor func byteTile(_ title: String, _ bytes: Int64, symbol: String, tint: Color) -> GlassStatTile {
    let parts = Formats.sizeParts(bytes)
    return GlassStatTile(title, value: parts.value, unit: parts.unit, numeric: Double(bytes), symbol: symbol, tint: tint)
}

/// A stat tile for memory, in binary units like Activity Monitor.
@MainActor func memoryTile(_ title: String, _ bytes: Int64, symbol: String, tint: Color) -> GlassStatTile {
    let parts = Formats.memoryParts(bytes)
    return GlassStatTile(title, value: parts.value, unit: parts.unit, numeric: Double(bytes), symbol: symbol, tint: tint)
}

/// A stat tile for a plain count.
@MainActor func countTile(_ title: String, _ n: Int, unit: String? = nil, symbol: String, tint: Color) -> GlassStatTile {
    GlassStatTile(title, value: n.formatted(), unit: unit, numeric: Double(n), symbol: symbol, tint: tint)
}

/// A module's empty, loading or permission state: the shared StateView, marked as the point
/// the scanning particles stream toward.
struct ModuleStatus<Extra: View>: View {
    let module: AppModule
    let title: String
    var detail: String?
    var detailValue: Double = 0
    var kind: StateKind = .loading
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            StateView(kind, symbol: module.symbol, accent: module.accent, orbit: module.orbit, title: title,
                      detail: detail, detailValue: detailValue) { extra }
                .ambienceFocus()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }
}

extension ModuleStatus where Extra == EmptyView {
    init(module: AppModule, title: String, detail: String? = nil, detailValue: Double = 0, kind: StateKind = .loading) {
        self.init(module: module, title: title, detail: detail, detailValue: detailValue, kind: kind) { EmptyView() }
    }
}
