import DesignSystem
import Testing

/// Text tokens against the extremes of what each mode draws behind them. The backdrops are the
/// worst cases measured from screenshots: the darkest tint of the light fluid backdrop, and the
/// brightest glow of the dark and Dev backdrops.
@Suite("Contrast")
struct ContrastTests {
    typealias RGB = (Double, Double, Double)
    static let black: RGB = (0, 0, 0)
    static let white: RGB = (1, 1, 1)
    /// Light appearance: the most saturated, darkest patch of the General backdrop.
    static let lightBackdrops: [RGB] = [(0.70, 0.80, 0.90), (0.74, 0.88, 0.80), (0.86, 0.80, 0.92)]
    /// Dark appearance and Dev mode: the brightest glow behind content.
    static let darkBackdrops: [RGB] = [(0.10, 0.22, 0.34), (0.08, 0.30, 0.30), (0.16, 0.20, 0.36)]

    func ratio(text alpha: Double, of ink: RGB, on surface: RGB) -> Double {
        let t = ContrastTokens.over(ink, alpha, surface)
        return ContrastTokens.ratio(ContrastTokens.luminance(t.0, t.1, t.2), ContrastTokens.luminance(surface.0, surface.1, surface.2))
    }

    @Test(arguments: [ContrastTokens.secondaryAlpha, ContrastTokens.tertiaryAlpha])
    func lightTextOnCards(alpha: Double) {
        for backdrop in Self.lightBackdrops {
            let card = ContrastTokens.over(Self.white, ContrastTokens.cardLight, backdrop)
            #expect(ratio(text: alpha, of: Self.black, on: card) >= 4.5, "light card over \(backdrop)")
        }
    }

    @Test(arguments: [ContrastTokens.secondaryAlpha, ContrastTokens.tertiaryAlpha])
    func darkTextOnCards(alpha: Double) {
        for backdrop in Self.darkBackdrops {
            let card = ContrastTokens.over(Self.white, ContrastTokens.cardDark, backdrop)
            #expect(ratio(text: alpha, of: Self.white, on: card) >= 4.5, "dark card over \(backdrop)")
        }
    }

    /// Secondary text straight on the backdrop (headers, captions under the hero number).
    @Test func secondaryTextOnBackdrop() {
        for b in Self.lightBackdrops { #expect(ratio(text: ContrastTokens.secondaryAlpha, of: Self.black, on: b) >= 4.5) }
        for b in Self.darkBackdrops { #expect(ratio(text: ContrastTokens.secondaryAlpha, of: Self.white, on: b) >= 4.5) }
    }

    static let accents: [AccentHue] = [.brand, .systemJunk, .developer, .spaceMap, .largeFiles, .duplicates, .uninstaller,
                                       .updater, .performance, .dev, .projects, .worktrees, .simulators, .devProcesses,
                                       .models, .whatGrew, .success]

    static func rgb(hue: Double, saturation: Double, brightness: Double) -> RGB {
        let i = Int(hue * 6) % 6, f = hue * 6 - Double(Int(hue * 6))
        let v = brightness, p = v * (1 - saturation), q = v * (1 - f * saturation), t = v * (1 - (1 - f) * saturation)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    /// Accent-coloured links: `onDark` on dark cards, `deep` on light cards.
    @Test func accentTextOnCards() {
        for a in Self.accents {
            let onDark = Self.rgb(hue: a.hue, saturation: a.saturation * ContrastTokens.accentTextSaturation, brightness: 1)
            for b in Self.darkBackdrops {
                let card = ContrastTokens.over(Self.white, ContrastTokens.cardDark, b)
                #expect(ratio(text: 1, of: onDark, on: card) >= 4.5, "onDark hue \(a.hue) over \(b)")
            }
            let deep = Self.rgb(hue: a.hue, saturation: min(1, a.saturation + 0.15), brightness: 0.42)
            for b in Self.lightBackdrops {
                let card = ContrastTokens.over(Self.white, ContrastTokens.cardLight, b)
                #expect(ratio(text: 1, of: deep, on: card) >= 4.5, "deep hue \(a.hue) over \(b)")
            }
        }
    }

    /// Primary text everywhere.
    @Test func primaryText() {
        for b in Self.lightBackdrops { #expect(ratio(text: 1, of: Self.black, on: b) >= 7) }
        for b in Self.darkBackdrops { #expect(ratio(text: 1, of: Self.white, on: b) >= 7) }
    }
}
