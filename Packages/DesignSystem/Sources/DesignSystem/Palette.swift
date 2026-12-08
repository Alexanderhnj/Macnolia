import CleanerCore
import SwiftUI

/// A module's accent, as a hue so the backdrop can derive a whole family from it.
public struct AccentHue: Sendable, Hashable {
    public var hue: Double
    public var saturation: Double

    public init(hue: Double, saturation: Double = 0.72) {
        self.hue = hue
        self.saturation = saturation
    }

    public var color: Color { Color(hue: hue, saturation: saturation, brightness: 0.92) }
    public var deep: Color { Color(hue: hue, saturation: min(1, saturation + 0.15), brightness: 0.42) }
    public var soft: Color { Color(hue: hue, saturation: saturation * 0.45, brightness: 0.98) }
    /// Accent-coloured text on dark glass: light enough for 4.5:1 on every dark backdrop.
    public var onDark: Color { Color(hue: hue, saturation: saturation * ContrastTokens.accentTextSaturation, brightness: 1) }
    /// Accent-coloured text for the current appearance: `deep` in light mode, `onDark` in dark.
    public func text(dark: Bool) -> Color { dark ? onDark : deep }

    /// Shift around the colour wheel, wrapping.
    public func rotated(_ amount: Double) -> AccentHue {
        AccentHue(hue: (hue + amount).truncatingRemainder(dividingBy: 1).magnitude, saturation: saturation)
    }

    // Module accents, derived around the brand blue (DESIGN.md section 1). Cool hues sit close to
    // the brand; the two warm ones (sand, amber, coral) are its complements and mark the modules
    // about your own files. No pink or purple anywhere.
    /// The Macnolia brand: the icon's glacier blue, from ocean bases to ice-white tips.
    /// Its neighbours (rotated +-0.06) are lagoon cyan and deep ocean, so the backdrop drifts
    /// between exactly the icon's colours.
    public static let brand = AccentHue(hue: 0.585, saturation: 0.62)
    /// Pale ice, the petal highlights. For quiet fills only.
    public static let frost = AccentHue(hue: 0.56, saturation: 0.22)
    public static let smartScan = brand
    public static let systemJunk = AccentHue(hue: 0.52, saturation: 0.66)   // lagoon
    public static let developer = AccentHue(hue: 0.625, saturation: 0.62)   // deep ocean
    public static let spaceMap = AccentHue(hue: 0.125, saturation: 0.58)    // sand
    public static let largeFiles = AccentHue(hue: 0.075, saturation: 0.66)  // amber
    public static let duplicates = AccentHue(hue: 0.645, saturation: 0.46)  // periwinkle
    public static let uninstaller = AccentHue(hue: 0.015, saturation: 0.58) // coral
    public static let updater = AccentHue(hue: 0.37, saturation: 0.50)      // kelp
    public static let performance = AccentHue(hue: 0.465, saturation: 0.58) // seafoam
    public static let memory = AccentHue(hue: 0.505, saturation: 0.62)      // glacier teal
    /// Dev mode's accent: electric cyan within the blue family.
    public static let dev = AccentHue(hue: 0.535, saturation: 0.86)
    // Dev modules: the cyan-to-ocean end of the family, with one warm note for growth.
    public static let projects = AccentHue(hue: 0.575, saturation: 0.72)    // sky
    public static let worktrees = AccentHue(hue: 0.495, saturation: 0.72)   // teal
    public static let simulators = AccentHue(hue: 0.61, saturation: 0.66)   // cobalt
    public static let devProcesses = AccentHue(hue: 0.45, saturation: 0.64) // signal green
    public static let models = AccentHue(hue: 0.655, saturation: 0.50)      // indigo ice
    public static let whatGrew = AccentHue(hue: 0.105, saturation: 0.70)    // amber
    public static let success = AccentHue(hue: 0.40, saturation: 0.55)
}

public enum Palette {
    public static func tier(_ tier: SafetyTier) -> Color {
        switch tier {
        case .safe: Color(hue: 0.40, saturation: 0.60, brightness: 0.82)
        case .review: Color(hue: 0.11, saturation: 0.75, brightness: 0.95)
        case .personal: Color(hue: 0.60, saturation: 0.20, brightness: 0.80)
        }
    }

    public static func tierSymbol(_ tier: SafetyTier) -> String {
        switch tier {
        case .safe: "checkmark.shield"
        case .review: "eye"
        case .personal: "lock"
        }
    }

    public static let hairline = Color.primary.opacity(0.08)

    /// Secondary text. The system's secondary label is near 4:1 on a light window and less on
    /// the tinted backdrop; this keeps it above 4.5:1 on every surface in light and dark.
    public static let secondaryText = Color.primary.opacity(ContrastTokens.secondaryAlpha)
    /// Hints and footnotes: still above 4.5:1 on cards, quieter than secondary.
    public static let tertiaryText = Color.primary.opacity(ContrastTokens.tertiaryAlpha)
}

/// The numbers behind text and surface contrast, kept in one place so a test can check them
/// against the brightest and darkest backdrops each mode draws.
public enum ContrastTokens {
    public static let secondaryAlpha = 0.78
    public static let tertiaryAlpha = 0.70
    /// White laid over the backdrop for a card, light and dark.
    public static let cardLight = 0.80
    public static let cardDark = 0.075
    /// Saturation scale for accent text on dark glass (`AccentHue.onDark`).
    public static let accentTextSaturation = 0.45

    /// Linear-light luminance of an sRGB colour (WCAG 2).
    public static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        func c(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * c(r) + 0.7152 * c(g) + 0.0722 * c(b)
    }

    public static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// `top` at `alpha` laid over `bottom`, per channel.
    public static func over(_ top: (Double, Double, Double), _ alpha: Double, _ bottom: (Double, Double, Double)) -> (Double, Double, Double) {
        (top.0 * alpha + bottom.0 * (1 - alpha), top.1 * alpha + bottom.1 * (1 - alpha), top.2 * alpha + bottom.2 * (1 - alpha))
    }
}
