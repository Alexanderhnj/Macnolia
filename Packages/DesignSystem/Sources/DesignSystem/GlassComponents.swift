import SwiftUI

/// A small glass capsule with an icon and a line of text: the status layer.
public struct StatusCapsule: View {
    public var symbol: String
    public var text: String
    public var tint: Color?

    public init(symbol: String, text: String, tint: Color? = nil) {
        self.symbol = symbol
        self.text = text
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint ?? .secondary)
                .contentTransition(.symbolEffect(.replace))
            Text(text)
                .font(Typography.capsule)
                .contentTransition(.interpolate)
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s + 2)
        .glassEffect(.regular, in: .capsule)
    }
}

/// The floating bar at the bottom of a screen. Every control in it is its own glass shape with
/// clear space around it: neighbouring glass never melts together. (Only the Smart Scan
/// control morphs, and only between its own states.)
public struct FloatingActionBar<Leading: View, Trailing: View>: View {
    private let leading: Leading
    private let trailing: Trailing

    public init(@ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        // Every control in the bar is `ActionSize.large` (38 pt), so the row is centred with the
        // same space above and below it: the bar never hugs the edge of the scroll band.
        HStack(spacing: Spacing.m) {
            leading
            Spacer(minLength: Spacing.l)
            trailing
        }
        .labelStyle(FooterLabelStyle())
        .frame(minHeight: Self.height - 2 * Spacing.m)
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.m)
    }

    /// The bar's height: one large control plus 12 pt above and below it.
    public static var height: CGFloat { ActionSize.large.height + 2 * Spacing.m }
}

/// A fact in the action bar ("Trash only", "3 ticked · 4,73 GB"). Plain text with an icon, in
/// regular weight and no glass, so it never looks like something to click. It keeps a large
/// button's height so the row still lines up. `tint` colours the icon when `symbolTint` is nil.
public struct FooterChip: View {
    public var text: String
    public var symbol: String?
    public var tint: Color?
    public var symbolTint: Color?

    public init(_ text: String, symbol: String? = nil, tint: Color? = nil, symbolTint: Color? = nil) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
        self.symbolTint = symbolTint
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(symbolTint ?? tint.map { $0.opacity(1) } ?? Palette.secondaryText)
                    .contentTransition(.symbolEffect(.replace))
            }
            if !text.isEmpty {
                Text(text)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .font(.system(size: 12.5, weight: .regular))
        .lineLimit(1)
        .frame(height: ActionSize.large.height)
    }
}

private struct FooterLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

/// A round symbol on a soft tint, used in rows and placeholders.
public struct SymbolBadge: View {
    public var symbol: String
    public var accent: AccentHue
    public var size: CGFloat

    public init(symbol: String, accent: AccentHue, size: CGFloat = 32) {
        self.symbol = symbol
        self.accent = accent
        self.size = size
    }

    @Environment(\.colorScheme) private var scheme

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(scheme == .dark ? accent.color : accent.glyphOnLight)
            .frame(width: size, height: size)
            .background(accent.color.opacity(0.14), in: .rect(cornerRadius: size * 0.3, style: .continuous))
    }
}

extension AccentHue {
    /// A symbol on a pale tile in light mode: the pale hues (sand, kelp, seafoam) would fade
    /// into the tile at full brightness, so the glyph goes a step darker there.
    public var glyphOnLight: Color { Color(hue: hue, saturation: min(1, saturation + 0.12), brightness: 0.66) }
}
