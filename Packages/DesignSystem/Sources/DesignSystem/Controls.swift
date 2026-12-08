import AppKit
import SwiftUI

// MARK: Buttons

/// What a button does on its screen. Every button in the app has one of these four roles.
public enum ActionRole: Sendable, Hashable, CaseIterable {
    /// The one main action of a screen: prominent glass in the module hue. At most one per screen.
    case primary
    /// Everything else a user might want next: clear glass.
    case secondary
    /// Small, frequent, low-stakes actions in rows and headers: text with an icon, no glass.
    case tertiary
    /// Removal. Reserved for phase 3; nothing uses it yet.
    case destructive
}

/// Three heights, shared by buttons and segmented controls so they line up in any row.
public enum ActionSize: Sendable, Hashable, CaseIterable {
    case small, regular, large

    public var height: CGFloat {
        switch self {
        case .small: 24
        case .regular: 30
        case .large: 38
        }
    }

    public var font: Font {
        switch self {
        case .small: .system(size: 11.5, weight: .semibold)
        case .regular: .system(size: 13, weight: .semibold)
        case .large: .system(size: 14.5, weight: .semibold, design: .rounded)
        }
    }

    public var horizontalPadding: CGFloat {
        switch self {
        case .small: 10
        case .regular: 14
        case .large: 20
        }
    }

    var iconSpacing: CGFloat { self == .small ? 4 : 6 }
}

/// The app's one button style. Icons always sit before the title. Each button is its own glass
/// shape: keep clear space between neighbours and never put them in a GlassEffectContainer.
public struct ActionButtonStyle: ButtonStyle {
    public var role: ActionRole
    public var size: ActionSize

    public init(role: ActionRole, size: ActionSize) {
        self.role = role
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        ActionButtonBody(configuration: configuration, role: role, size: size)
    }
}

private struct ActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let role: ActionRole
    let size: ActionSize
    @Environment(\.isEnabled) private var enabled
    @Environment(\.moduleAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        configuration.label
            .labelStyle(LeadingIconLabel(spacing: size.iconSpacing))
            .font(size.font)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, role == .tertiary ? size.horizontalPadding * 0.6 : size.horizontalPadding)
            .frame(height: size.height)
            .background { background }
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.45)
            .animation(Motion.pop, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }

    private var foreground: AnyShapeStyle {
        switch role {
        case .primary, .destructive: AnyShapeStyle(.white)
        case .secondary: AnyShapeStyle(.primary)
        case .tertiary: AnyShapeStyle(scheme == .dark ? accent.soft : accent.deep)
        }
    }

    @ViewBuilder private var background: some View {
        switch role {
        case .primary:
            // A solid tinted fill on top of the glass keeps white text at 4.5:1 even when the
            // window is inactive and the glass turns grey.
            Capsule().fill(accent.prominent(scheme).gradient)
                .overlay(Capsule().strokeBorder(.white.opacity(hovering && enabled ? 0.28 : 0.16), lineWidth: 0.75))
                .glassEffect(.regular.interactive(enabled), in: .capsule)
        case .secondary:
            Capsule().fill(.clear)
                .glassEffect(.regular.interactive(enabled), in: .capsule)
        case .tertiary:
            Capsule().fill(accent.color.opacity(hovering && enabled ? 0.12 : 0))
        case .destructive:
            Capsule().fill(Color(hue: 0.0, saturation: 0.72, brightness: 0.74).gradient)
                .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                .glassEffect(.regular.interactive(enabled), in: .capsule)
        }
    }
}

private struct LeadingIconLabel: LabelStyle {
    var spacing: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: spacing) {
            configuration.icon
            configuration.title
        }
    }
}

extension ButtonStyle where Self == ActionButtonStyle {
    /// `Button(...).buttonStyle(.action(.primary))`
    public static func action(_ role: ActionRole, _ size: ActionSize = .regular) -> ActionButtonStyle {
        ActionButtonStyle(role: role, size: size)
    }
}

extension AccentHue {
    /// The tint for a primary button: deep enough for white text in both modes.
    /// Light hues (lagoon, kelp, seafoam, sand) are darkened until white text reaches 4.5:1.
    public func prominent(_ scheme: ColorScheme) -> Color {
        Color(hue: hue, saturation: min(1, saturation + 0.1), brightness: prominentBrightness(scheme))
    }

    public func prominentBrightness(_ scheme: ColorScheme) -> Double {
        let sat = min(1, saturation + 0.1)
        var bri = scheme == .dark ? 0.62 : 0.68
        while bri > 0.35, Self.contrastWithWhite(hue: hue, saturation: sat, brightness: bri) < 4.5 { bri -= 0.02 }
        return bri
    }

    /// WCAG contrast ratio of white against an HSB colour (sRGB).
    public static func contrastWithWhite(hue: Double, saturation: Double, brightness: Double) -> Double {
        let h = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let c = brightness * saturation, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = brightness - c
        let (r, g, b): (Double, Double, Double) = switch Int(h) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * lin(r + m) + 0.7152 * lin(g + m) + 0.0722 * lin(b + m)
        return 1.05 / (l + 0.05)
    }
}

// MARK: Segmented control

/// One option of a segmented control.
public struct Segment<Value: Hashable>: Identifiable {
    public var value: Value
    public var title: String
    public var symbol: String?
    public var id: Value { value }

    public init(_ value: Value, _ title: String, symbol: String? = nil) {
        self.value = value
        self.title = title
        self.symbol = symbol
    }
}

/// The app's one segmented control: a glass capsule with a tinted pill that slides between
/// options on a spring. Same heights as buttons. The pill is a solid tint, not glass, so glass
/// never sits on glass.
public struct SegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    var segments: [Segment<Value>]
    var size: ActionSize
    var label: String

    @Namespace private var space
    @Environment(\.moduleAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Value?

    public init(_ label: String, selection: Binding<Value>, segments: [Segment<Value>], size: ActionSize = .regular) {
        self.label = label
        self._selection = selection
        self.segments = segments
        self.size = size
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                let on = segment.value == selection
                Button {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.pill) { selection = segment.value }
                } label: {
                    HStack(spacing: size.iconSpacing) {
                        if let symbol = segment.symbol { Image(systemName: symbol) }
                        Text(segment.title)
                    }
                    .font(size.font)
                    .lineLimit(1)
                    .foregroundStyle(on ? AnyShapeStyle(scheme == .dark ? Color.white : accent.deep) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, size.horizontalPadding * 0.85)
                    .frame(height: size.height - 4)
                    .background {
                        if on {
                            Capsule()
                                .fill(scheme == .dark ? accent.color.opacity(0.30) : Color.white.opacity(0.85))
                                .overlay { Capsule().fill(accent.color.opacity(scheme == .dark ? 0 : 0.12)) }
                                .overlay { Capsule().strokeBorder(accent.color.opacity(scheme == .dark ? 0.45 : 0.30), lineWidth: 0.75) }
                                .shadow(color: accent.deep.opacity(0.18), radius: 3, y: 1)
                                .matchedGeometryEffect(id: "pill", in: space)
                        } else if hovered == segment.value {
                            Capsule().fill(Color.primary.opacity(0.05))
                        }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .onHover { h in hovered = h ? segment.value : (hovered == segment.value ? nil : hovered) }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .frame(height: size.height)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

extension SegmentedControl where Value: CaseIterable & Identifiable, Value.AllCases: RandomAccessCollection {
    /// For an enum: one segment per case.
    public init(_ label: String, selection: Binding<Value>, size: ActionSize = .regular,
                title: (Value) -> String, symbol: (Value) -> String? = { _ in nil }) {
        self.init(label, selection: selection,
                  segments: Value.allCases.map { Segment($0, title($0), symbol: symbol($0)) }, size: size)
    }
}

// MARK: Badge

/// A small capsule for a status, tier or source. The one badge in the app.
public struct Badge: View {
    public var text: String
    public var symbol: String?
    public var tint: Color?
    @Environment(\.colorScheme) private var scheme

    public init(_ text: String, symbol: String? = nil, tint: Color? = nil) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)) }
            Text(text)
        }
        .font(.system(size: 10, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .foregroundStyle(tint.map { AnyShapeStyle(scheme == .dark ? $0 : Self.ink($0)) } ?? AnyShapeStyle(.secondary))
        .background((tint ?? .primary).opacity(tint == nil ? 0.07 : 0.15), in: .capsule)
        .fixedSize()
    }

    /// The tint darkened for text on a light background, so pale hues (amber, blue-grey) stay legible.
    static func ink(_ c: Color) -> Color {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .labelColor
        return Color(nsColor: ns.blended(withFraction: 0.55, of: .black) ?? ns)
    }
}

// MARK: Section header

/// The label above a group of rows: a short noun and, when it helps, a count.
public struct SectionHeader<Trailing: View>: View {
    var title: String
    var count: Int?
    var trailing: Trailing

    public init(_ title: String, count: Int? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.count = count
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .kerning(0.6)
                .foregroundStyle(Palette.secondaryText)
            if let count {
                Text(count.formatted())
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.tertiaryText)
                    .contentTransition(.numericText(value: Double(count)))
            }
            Spacer(minLength: Spacing.s)
            trailing
        }
        .padding(.horizontal, Spacing.xs)
        .padding(.top, Spacing.m)
        .padding(.bottom, Spacing.xxs)
    }
}

extension SectionHeader where Trailing == EmptyView {
    public init(_ title: String, count: Int? = nil) {
        self.init(title, count: count) { EmptyView() }
    }
}
