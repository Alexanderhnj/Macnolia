import AppKit
import SwiftUI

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
