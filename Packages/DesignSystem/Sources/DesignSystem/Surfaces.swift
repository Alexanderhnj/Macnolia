import SwiftUI

/// The five surfaces every screen is built from. None of them is an opaque grey: each is a
/// translucent wash over the window's living backdrop, faintly tinted with the module's hue,
/// with a hairline edge and (for raised surfaces) a soft shadow.
///
/// - window: the backdrop itself. Nothing is drawn; content sits straight on it.
/// - panel: a large region that holds other content (a side list, the release notes pane).
/// - card: a raised block of content (a list of rows, a chart, a form).
/// - row: one line inside a card, drawn only when hovered or selected.
/// - inset: a recessed well inside a card (notes text, a code line, a gauge track).
public enum Surface: Sendable, Hashable {
    case window, panel, card, row, inset
}

/// Shared measurements for the surfaces.
public enum Radius {
    public static let panel: CGFloat = 20
    public static let card: CGFloat = 16
    public static let row: CGFloat = 10
    public static let inset: CGFloat = 10
}

extension EnvironmentValues {
    /// The hue of the module on screen. Surfaces, buttons and segmented controls take their
    /// tint from it, so each screen is one family of colour.
    @Entry public var moduleAccent: AccentHue = .brand
    /// Dev mode's technical look: numbers, sizes and paths are set in SF Mono.
    @Entry public var technical: Bool = false
}

extension View {
    /// Draws one of the named surfaces behind this view.
    public func surface(_ kind: Surface, radius: CGFloat? = nil, selected: Bool = false, hovered: Bool = false) -> some View {
        modifier(SurfaceStyle(kind: kind, radius: radius, selected: selected, hovered: hovered))
    }

    /// Tells backdrop effects to stay quiet under this view (text that sits on the backdrop
    /// directly, such as a landing's title). Panels and cards do this on their own.
    public func backdropMask() -> some View {
        background {
            GeometryReader { g in
                Color.clear.preference(key: BackdropMaskKey.self, value: [g.frame(in: .global).insetBy(dx: -12, dy: -8)])
            }
        }
    }

    /// Switches numbers, sizes and paths below this view to the technical (monospaced) look.
    public func technical(_ on: Bool) -> some View {
        environment(\.technical, on)
    }

    /// Sets the hue that surfaces and controls below this view take on.
    public func moduleAccent(_ accent: AccentHue) -> some View {
        environment(\.moduleAccent, accent)
    }
}

/// The window-space frames of every panel and card, collected at the root so backdrop effects
/// (Flow) can dim themselves under content.
public struct BackdropMaskKey: PreferenceKey {
    public static let defaultValue: [CGRect] = []
    public static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

struct SurfaceStyle: ViewModifier {
    var kind: Surface
    var radius: CGFloat?
    var selected: Bool
    var hovered: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.moduleAccent) private var accent
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? defaultRadius, style: .continuous)
        content
            .background {
                if kind != .window {
                    shape.fill(fill)
                        .overlay { shape.fill(tint) }
                        .shadow(color: shadow, radius: shadowRadius, y: shadowRadius * 0.35)
                }
            }
            .overlay {
                if let edge {
                    shape.strokeBorder(edge, lineWidth: scheme == .dark ? 0.75 : 0.6)
                }
            }
            .background {
                // Panels and cards tell the backdrop where they are, so effects stay quiet under them.
                if kind == .panel || kind == .card {
                    GeometryReader { g in
                        Color.clear.preference(key: BackdropMaskKey.self, value: [g.frame(in: .global)])
                    }
                }
            }
    }

    private var dark: Bool { scheme == .dark }

    private var defaultRadius: CGFloat {
        switch kind {
        case .window: 0
        case .panel: Radius.panel
        case .card: Radius.card
        case .row: Radius.row
        case .inset: Radius.inset
        }
    }

    /// The translucent base. Light mode washes toward white, dark mode toward a faint lift.
    /// With Reduce Transparency the same surfaces become nearly opaque.
    private var fill: Color {
        let solid = reduceTransparency
        switch kind {
        case .window: return .clear
        case .panel: return dark ? .white.opacity(solid ? 0.10 : 0.055) : .white.opacity(solid ? 0.94 : 0.62)
        case .card: return dark ? .white.opacity(solid ? 0.12 : ContrastTokens.cardDark) : .white.opacity(solid ? 0.96 : ContrastTokens.cardLight)
        case .row:
            if selected { return dark ? .white.opacity(0.09) : .white.opacity(0.72) }
            if hovered { return dark ? .white.opacity(0.05) : .white.opacity(0.42) }
            return .clear
        case .inset: return dark ? .black.opacity(solid ? 0.45 : 0.22) : .white.opacity(solid ? 0.88 : 0.62)
        }
    }

    /// The module hue laid over the base, so surfaces are never neutral grey.
    private var tint: Color {
        let c = accent.color
        switch kind {
        case .window: return .clear
        case .panel: return c.opacity(dark ? 0.05 : 0.04)
        case .card: return c.opacity(dark ? 0.045 : 0.035)
        case .row: return selected ? c.opacity(dark ? 0.16 : 0.12) : (hovered ? c.opacity(0.05) : .clear)
        case .inset: return c.opacity(dark ? 0.06 : 0.07)
        }
    }

    private var edge: Color? {
        switch kind {
        case .window: nil
        case .panel, .card: dark ? .white.opacity(0.11) : .black.opacity(0.08)
        case .row: selected ? accent.color.opacity(dark ? 0.35 : 0.30) : nil
        case .inset: dark ? .white.opacity(0.06) : .black.opacity(0.06)
        }
    }

    private var shadow: Color {
        switch kind {
        case .card: .black.opacity(dark ? 0.24 : 0.09)
        case .panel: .black.opacity(dark ? 0.18 : 0.07)
        default: .clear
        }
    }

    private var shadowRadius: CGFloat {
        switch kind {
        case .card: 14
        case .panel: 18
        default: 0
        }
    }
}

/// A card: padded content on the card surface. The one content container in the app.
public struct SolidCard: ViewModifier {
    public var padding: CGFloat

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .surface(.card)
    }
}

extension View {
    /// Content on the card surface. (Named before the surfaces existed; it is `surface(.card)`.)
    public func solidCard(padding: CGFloat = Spacing.l) -> some View {
        modifier(SolidCard(padding: padding))
    }
}

/// Hover state for a row, kept in the row itself.
public struct RowHover: ViewModifier {
    var selected: Bool
    var radius: CGFloat
    @State private var hovering = false

    public func body(content: Content) -> some View {
        content
            .surface(.row, radius: radius, selected: selected, hovered: hovering)
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}

extension View {
    /// The row surface with its own hover tracking.
    public func rowSurface(selected: Bool = false, radius: CGFloat = Radius.row) -> some View {
        modifier(RowHover(selected: selected, radius: radius))
    }
}
