import AppKit
import DesignSystem
import SwiftUI

/// The General / Dev switch in the window's top-right corner: a compact glass capsule with two
/// icon segments and a solid pill that slides to the chosen mode. ⇧⌘D toggles it from anywhere
/// (View menu). The names live in the tooltip and for VoiceOver.
struct ModeSwitch: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space
    @State private var hovered: AppMode?

    static let segment = CGSize(width: 30, height: 22)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppMode.allCases) { mode in
                let on = model.mode == mode
                Button {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.morph) { model.switchMode(to: mode) }
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(on ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
                        .frame(width: Self.segment.width, height: Self.segment.height)
                        .background {
                            if on {
                                Capsule()
                                    .fill(mode.accent.prominent(scheme))
                                    .shadow(color: mode.accent.color.opacity(0.4), radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "mode", in: space)
                            } else if hovered == mode {
                                Capsule().fill(Color.primary.opacity(0.07))
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .onHover { h in hovered = h ? mode : (hovered == mode ? nil : hovered) }
                .help(mode == .general ? "General: your files, apps and the Mac (⇧⌘D)" : "Dev: projects, worktrees, simulators, models (⇧⌘D)")
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode")
    }
}

/// The Mac's own appearance, which the main window stops following while Dev mode makes it dark.
@MainActor @Observable
final class SystemAppearance {
    static let shared = SystemAppearance()
    private(set) var isDark = false
    private var token: NSKeyValueObservation?

    private init() {
        refresh()
        token = NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { SystemAppearance.shared.refresh() } }
        }
    }

    func refresh() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if dark != isDark { isDark = dark }
    }

    /// Dev mode draws the main window dark in both appearances; General follows the Mac.
    static func apply(_ mode: AppMode) {
        refreshSoon()
        for window in NSApp.windows where window.identifier?.rawValue == "main" {
            window.appearance = mode == .dev ? NSAppearance(named: .darkAqua) : nil
        }
    }

    private static func refreshSoon() { shared.refresh() }
}
