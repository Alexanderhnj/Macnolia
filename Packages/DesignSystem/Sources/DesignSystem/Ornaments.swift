import SwiftUI

/// The module's icon as a small coloured tile: a vertical gradient in the module hue with a
/// white symbol, like an app icon in miniature. Used in the sidebar and in row headers.
public struct IconTile: View {
    public var symbol: String
    public var accent: AccentHue
    public var size: CGFloat

    public init(symbol: String, accent: AccentHue, size: CGFloat = 24) {
        self.symbol = symbol
        self.accent = accent
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background {
                shape.fill(LinearGradient(colors: [accent.rotated(-0.015).bright, accent.rotated(0.025).mid],
                                          startPoint: .top, endPoint: .bottom))
            }
            .overlay { shape.strokeBorder(.white.opacity(0.28), lineWidth: 0.5) }
            .shadow(color: accent.deep.opacity(0.25), radius: size * 0.08, y: size * 0.04)
    }
}

/// The illustration of a module. Large, it is a magnolia in the module's hue with the module's
/// tile at its foot; small, in a header, the tile alone in a soft glow. While `active`, the
/// flower opens and closes and the small tile sends out a ring.
public struct ModuleEmblem: View {
    public var symbol: String
    public var accent: AccentHue
    public var size: CGFloat
    public var active: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var wide = false

    public init(symbol: String, accent: AccentHue, size: CGFloat = 64, active: Bool = false) {
        self.symbol = symbol
        self.accent = accent
        self.size = size
        self.active = active
    }

    public var body: some View {
        Group {
            // Below 60 points a flower is too small to read.
            if size >= 60 { flower } else { tile }
        }
        .accessibilityHidden(true)
    }

    private var flower: some View {
        VStack(spacing: -size * 0.16) {
            Magnolia(open: active ? (wide ? 0.86 : 0.38) : 1, size: size * 2.4, accent: accent, mood: active ? .searching : .resting)
            IconTile(symbol: symbol, accent: accent, size: size * 0.52)
                .shadow(color: accent.deep.opacity(0.35), radius: size * 0.12, y: size * 0.06)
        }
        .task(id: active) {
            guard active, !reduceMotion else { return }
            while !Task.isCancelled {
                wide.toggle()
                try? await Task.sleep(for: .seconds(1.9))
            }
        }
    }

    private var tile: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.color.opacity(colorScheme == .dark ? 0.55 : 0.38), accent.color.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: size * 0.95))
                .frame(width: size * 1.9, height: size * 1.9)
            if active && !reduceMotion { PulseRing(color: accent.color, size: size) }
            IconTile(symbol: symbol, accent: accent, size: size)
                .shadow(color: accent.deep.opacity(0.35), radius: size * 0.18, y: size * 0.1)
                .symbolEffect(.bounce, value: active)
        }
        .frame(width: size * 1.9, height: size * 1.5)
    }
}

private struct PulseRing: View {
    var color: Color
    var size: CGFloat
    @State private var go = false

    var body: some View {
        Circle()
            .strokeBorder(color.opacity(go ? 0 : 0.6), lineWidth: 1.5)
            .frame(width: size, height: size)
            .scaleEffect(go ? 1.9 : 1)
            .onAppear {
                withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { go = true }
            }
    }
}

/// A small glass tile with a label and a big rolling number. Each tile is its own glass shape:
/// put tiles in a plain stack with spacing, never in a GlassEffectContainer.
public struct GlassStatTile: View {
    public var title: String
    public var value: String
    public var unit: String?
    public var numeric: Double
    public var symbol: String
    public var tint: Color
    /// Takes the width it is offered instead of hugging its text (for tiles sharing a row).
    public var fills = false
    @Environment(\.technical) private var technical

    public func filling() -> GlassStatTile {
        var copy = self
        copy.fills = true
        return copy
    }

    public init(_ title: String, value: String, unit: String? = nil, numeric: Double, symbol: String, tint: Color) {
        self.title = title
        self.value = value
        self.unit = unit
        self.numeric = numeric
        self.symbol = symbol
        self.tint = tint
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
                .labelStyle(TintedIconLabel(tint: tint))
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(Typography.number(22, technical: technical))
                    .contentTransition(.numericText(value: numeric))
                if let unit {
                    Text(unit)
                        .font(.system(size: 12, weight: .medium, design: technical ? .monospaced : .rounded))
                        .foregroundStyle(Palette.secondaryText)
                        .contentTransition(.interpolate)
                }
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minWidth: 118, maxWidth: fills ? .infinity : nil, alignment: .leading)
        .glass(.rect(cornerRadius: 16, style: .continuous))
        .animation(Motion.count, value: numeric)
        .accessibilityElement(children: .combine)
    }
}

private struct TintedIconLabel: LabelStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

extension AccentHue {
    /// Lighter top of an icon tile gradient.
    var bright: Color { Color(hue: hue, saturation: saturation * 0.78, brightness: 0.98) }
    /// Darker bottom of an icon tile gradient.
    var mid: Color { Color(hue: hue, saturation: min(1, saturation * 1.12), brightness: 0.72) }
}
