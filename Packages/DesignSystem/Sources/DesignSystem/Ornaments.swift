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

/// The illustration at the top of every module: the icon tile, large, floating in a soft glow
/// of its own hue, with a slow orbit of small symbols around it. While `active`, the orbit turns
/// faster and a ring pulses outward.
public struct ModuleEmblem: View {
    public var symbol: String
    public var accent: AccentHue
    public var size: CGFloat
    public var orbit: [String]
    public var active: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(symbol: String, accent: AccentHue, size: CGFloat = 64, orbit: [String] = [], active: Bool = false) {
        self.symbol = symbol
        self.accent = accent
        self.size = size
        self.orbit = orbit
        self.active = active
    }

    public var body: some View {
        let glowOpacity = colorScheme == .dark ? 0.55 : 0.38
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.color.opacity(glowOpacity), accent.color.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: size * 0.95))
                .frame(width: size * 1.9, height: size * 1.9)
            if active && !reduceMotion {
                PulseRing(color: accent.color, size: size)
            }
            // Below 60 points the orbiting symbols are too small to read, so small emblems go without.
            if !orbit.isEmpty && size >= 60 {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                    let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                    ZStack {
                        ForEach(Array(orbit.enumerated()), id: \.offset) { i, name in
                            let a = t * (active ? 0.9 : 0.22) + Double(i) * 2 * .pi / Double(orbit.count)
                            let r = size * 0.78
                            Image(systemName: name)
                                .font(.system(size: size * 0.2, weight: .semibold))
                                .foregroundStyle(accent.color.opacity(0.85))
                                .offset(x: cos(a) * r, y: sin(a) * r * 0.62)
                                .scaleEffect(0.75 + 0.25 * (sin(a) + 1) / 2)
                                .zIndex(sin(a))
                        }
                    }
                }
            }
            IconTile(symbol: symbol, accent: accent, size: size)
                .shadow(color: accent.deep.opacity(0.35), radius: size * 0.18, y: size * 0.1)
                .symbolEffect(.bounce, value: active)
        }
        .frame(width: size * 1.9, height: size * 1.5)
        .accessibilityHidden(true)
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
        .glassEffect(.regular, in: .rect(cornerRadius: 16, style: .continuous))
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
