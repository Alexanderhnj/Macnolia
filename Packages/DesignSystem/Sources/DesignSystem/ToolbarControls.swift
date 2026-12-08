import SwiftUI

extension EnvironmentValues {
    /// The tint of the window chrome: brand blue in General, cyan in Dev.
    @Entry public var chromeAccent: AccentHue = .brand
}

/// The one toolbar button: a compact glass circle, tinted with the chrome accent, icon only
/// (the title stays for VoiceOver and the tooltip). Each sits in its own toolbar item with the
/// system's shared background hidden, so neighbours never merge.
public struct ToolbarIconStyle: ButtonStyle {
    public static let diameter: CGFloat = 28
    @Environment(\.chromeAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(scheme == .dark ? accent.soft : accent.deep)
            .frame(width: Self.diameter, height: Self.diameter)
            .contentShape(.circle)
            .glassEffect(.regular.tint(accent.color.opacity(scheme == .dark ? 0.20 : 0.30)).interactive(), in: .circle)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(enabled ? 1 : 0.4)
            .animation(Motion.pop, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == ToolbarIconStyle {
    /// `Button { } label: { Label("Scan Again", systemImage: "arrow.clockwise") }.buttonStyle(.toolbarIcon)`
    public static var toolbarIcon: ToolbarIconStyle { ToolbarIconStyle() }
}

/// Wraps toolbar item content so buttons and menus inside take the toolbar icon style.
public struct ToolbarIcon<Content: View>: View {
    private let content: Content
    public init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    public var body: some View {
        content
            .buttonStyle(.toolbarIcon)
            .menuStyle(.button)
            .menuIndicator(.hidden)
    }
}
