import SwiftUI

/// Dev mode's backdrop: a deep blue-black field with a faint engineering grid, two slow glows
/// in the module hue and a soft scan line that sweeps down the window. It is dark in both
/// appearances; `lifted` (the Mac in light appearance) raises it to a slate navy so the two
/// still differ. Paused when the window cannot be seen; still with Reduce Motion.
public struct DevBackdrop: View {
    public var accent: AccentHue
    public var state: BackdropState
    public var lifted: Bool
    public var paused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(accent: AccentHue, state: BackdropState = .idle, lifted: Bool = false, paused: Bool = false) {
        self.accent = accent
        self.state = state
        self.lifted = lifted
        self.paused = paused
    }

    public var body: some View {
        ZStack {
            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            if !reduceTransparency {
                if reduceMotion {
                    layers(BackdropClock.Reading(phase: 0, pulse: 0, sweep: 0.35, energy: targetEnergy))
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { context in
                        layers(BackdropClock.dev.advance(to: context.date, energy: targetEnergy, phaseSpeed: (0.07, 0.22)))
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var top: Color {
        lifted ? Color(hue: 0.605, saturation: 0.52, brightness: 0.20) : Color(hue: 0.61, saturation: 0.62, brightness: 0.085)
    }

    private var bottom: Color {
        lifted ? Color(hue: 0.62, saturation: 0.58, brightness: 0.13) : Color(hue: 0.63, saturation: 0.72, brightness: 0.035)
    }

    private var targetEnergy: Double {
        switch state { case .idle: 0; case .scanning: 1; case .done: 0.3 }
    }

    /// The glows drift and the line sweeps on the clock's own counters (one sweep every 11 s at
    /// rest, every 4 s while scanning), which speed up and slow down without jumping.
    private func layers(_ clock: BackdropClock.Reading) -> some View {
        let t = clock.phase
        let glowA = UnitPoint(x: 0.72 + 0.10 * sin(t), y: 0.30 + 0.08 * cos(t * 0.8))
        let glowB = UnitPoint(x: 0.20 + 0.08 * cos(t * 0.7 + 1.3), y: 0.82 + 0.06 * sin(t * 0.9))
        let strength = 0.20 + 0.14 * clock.energy + (state == .done ? 0.03 : 0)
        let sweep = clock.sweep
        return ZStack {
            RadialGradient(colors: [accent.color.opacity(strength), .clear], center: glowA, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color(hue: 0.62, saturation: 0.8, brightness: 0.7).opacity(strength * 0.8), .clear],
                           center: glowB, startRadius: 0, endRadius: 460)
            DevGrid(tint: accent.color, lifted: lifted)
            GeometryReader { proxy in
                let h = proxy.size.height
                LinearGradient(colors: [.clear, accent.color.opacity(0.05 + 0.05 * clock.energy), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 140)
                    .offset(y: -140 + (h + 280) * sweep)
            }
            .blendMode(.plusLighter)
        }
    }
}

/// A faint grid: minor lines every 28 pt, major every fourth, fading toward the edges.
private struct DevGrid: View {
    var tint: Color
    var lifted: Bool

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 28
            var minor = Path()
            var major = Path()
            var i = 0
            var x: CGFloat = 0
            while x <= size.width {
                let line = Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }
                if i % 4 == 0 { major.addPath(line) } else { minor.addPath(line) }
                x += step; i += 1
            }
            i = 0
            var y: CGFloat = 0
            while y <= size.height {
                let line = Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }
                if i % 4 == 0 { major.addPath(line) } else { minor.addPath(line) }
                y += step; i += 1
            }
            context.stroke(minor, with: .color(.white.opacity(lifted ? 0.035 : 0.028)), lineWidth: 0.5)
            context.stroke(major, with: .color(tint.opacity(lifted ? 0.10 : 0.085)), lineWidth: 0.6)
        }
        .mask {
            RadialGradient(colors: [.white, .white.opacity(0.35), .clear], center: .init(x: 0.6, y: 0.4),
                           startRadius: 40, endRadius: 900)
        }
        .drawingGroup()
    }
}
