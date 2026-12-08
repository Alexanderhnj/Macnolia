import SwiftUI

public enum Typography {
    /// The giant number in the hero.
    public static let heroNumber = Font.system(size: 76, weight: .semibold, design: .rounded).monospacedDigit()
    public static let heroUnit = Font.system(size: 30, weight: .medium, design: .rounded)
    public static let heroTitle = Font.system(size: 34, weight: .bold, design: .rounded)
    public static let heroSubtitle = Font.system(size: 15, weight: .regular)
    public static let screenTitle = Font.system(size: 24, weight: .bold, design: .rounded)
    public static let sectionTitle = Font.system(size: 13, weight: .semibold).smallCaps()
    public static let cardTitle = Font.system(size: 14, weight: .semibold)
    public static let cardDetail = Font.system(size: 12, weight: .regular)
    public static let size = Font.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit()
    public static let capsule = Font.system(size: 13, weight: .medium)
    public static let button = Font.system(size: 15, weight: .semibold, design: .rounded)
}

extension Typography {
    /// A number in the house style: SF Rounded, or SF Mono in Dev mode. Digits are always
    /// monospaced so rolling numbers do not jitter.
    public static func number(_ size: CGFloat, _ weight: Font.Weight = .semibold, technical: Bool) -> Font {
        technical ? .system(size: size * 0.92, weight: weight == .semibold ? .medium : weight, design: .monospaced)
                  : .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

public enum Spacing {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
    public static let xxxl: CGFloat = 48
    public static let cardRadius: CGFloat = 16
    public static let contentWidth: CGFloat = 720
}

public enum Motion {
    /// Default for state changes: settles quickly with no wobble.
    public static let settle = Animation.spring(response: 0.48, dampingFraction: 0.86)
    /// The sidebar selection sliding between rows.
    public static let pill = Animation.spring(response: 0.38, dampingFraction: 0.78)
    /// For morphs between glass shapes.
    public static let morph = Animation.spring(response: 0.62, dampingFraction: 0.80)
    /// Small, lively feedback.
    public static let pop = Animation.spring(response: 0.32, dampingFraction: 0.68)
    /// Rolling numbers.
    public static let count = Animation.snappy(duration: 0.35)
    /// Delay between items arriving in a list.
    public static let stagger: Double = 0.055

    public static func staggered(_ index: Int, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : settle.delay(Double(min(index, 12)) * stagger)
    }
}

/// The page grid. Every screen uses these, so edges and gutters line up from module to module.
public enum Layout {
    /// Space between the window edge (or the sidebar) and content.
    public static let page: CGFloat = Spacing.xl
    /// Space between columns and between neighbouring cards and tiles.
    public static let gutter: CGFloat = Spacing.m + 2
    /// Space between rows inside a card.
    public static let rowGap: CGFloat = 2
    /// Padding inside a card.
    public static let cardPadding: CGFloat = Spacing.m
    /// Width of a side column (the Space Map folder list, the Updater list).
    public static let sideColumn: CGFloat = 340
    /// Room kept free at the bottom for the floating action bar.
    public static let actionBarClearance: CGFloat = 84
}
