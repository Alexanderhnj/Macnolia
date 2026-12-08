import SwiftUI

/// What the backdrop is expressing.
public enum BackdropState: Sendable, Hashable {
    case idle, scanning, done
}

/// The signature element: a slow, living mesh of colour behind the glass.
/// Idle drifts, scanning breathes faster and brighter, done settles toward a calm green.
/// With Reduce Motion it stands still; with Reduce Transparency it becomes a quiet gradient.
public struct FluidBackdrop: View {
    public var accent: AccentHue
    public var state: BackdropState
    /// Stops the animation clock, for when the window cannot be seen.
    public var paused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    public init(accent: AccentHue, state: BackdropState = .idle, paused: Bool = false) {
        self.accent = accent
        self.state = state
        self.paused = paused
    }

    public var body: some View {
        Group {
            if reduceTransparency {
                LinearGradient(colors: [base, accent.deep.opacity(colorScheme == .dark ? 0.55 : 0.18)],
                               startPoint: .top, endPoint: .bottom)
            } else if reduceMotion {
                mesh(BackdropClock.Reading(phase: 0, pulse: 0, sweep: 0.35, energy: targetEnergy))
            } else {
                // The mesh moves slowly: 20 frames a second at rest, 30 while scanning.
                TimelineView(.animation(minimumInterval: state == .scanning ? 1.0 / 30.0 : 1.0 / 20.0, paused: paused)) { context in
                    mesh(BackdropClock.fluid.advance(to: context.date, energy: targetEnergy))
                }
            }
        }
        .animation(.easeInOut(duration: 1.2), value: state)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var base: Color {
        colorScheme == .dark ? Color(hue: accent.hue, saturation: 0.35, brightness: 0.07)
                             : Color(hue: accent.hue, saturation: 0.06, brightness: 0.97)
    }

    private var targetEnergy: Double {
        switch state { case .idle: 0; case .scanning: 1; case .done: 0.4 }
    }

    /// `clock.phase` already runs faster with more energy, so the mesh speeds up and slows
    /// down without ever jumping.
    private func mesh(_ clock: BackdropClock.Reading) -> some View {
        let t = clock.phase, energy = clock.energy
        let amp: Float = 0.07 + Float(energy) * 0.05
        func wobble(_ x: Float, _ y: Float, _ phase: Double) -> SIMD2<Float> {
            let a = Float(sin(t + phase))
            let b = Float(cos(t * 0.8 + phase * 1.3))
            return SIMD2(x + a * amp, y + b * amp)
        }
        let points: [SIMD2<Float>] = [
            [0, 0], [0.5, 0], [1, 0],
            [0, 0.5], wobble(0.5, 0.5, 0), [1, 0.5],
            [0, 1], [0.5, 1], [1, 1],
        ].enumerated().map { i, p in
            // Edge points slide along their edge only, so the mesh never tears.
            guard i != 4 else { return p }
            let phase = Double(i) * 1.7
            var q = p
            if p.x > 0, p.x < 1 { q.x += Float(sin(t * 0.9 + phase)) * amp * 0.8 }
            if p.y > 0, p.y < 1 { q.y += Float(cos(t * 0.7 + phase)) * amp * 0.8 }
            return q
        }

        let target = state == .done ? AccentHue.success : accent
        let a = target
        let b = target.rotated(0.04)
        let c = target.rotated(-0.045)
        let dark = colorScheme == .dark
        let glow = 0.55 + energy * 0.35
        func tone(_ h: AccentHue, _ strength: Double) -> Color {
            dark ? Color(hue: h.hue, saturation: h.saturation * 0.9, brightness: 0.18 + 0.40 * strength * glow)
                 : Color(hue: h.hue, saturation: h.saturation * (0.10 + 0.26 * strength * glow), brightness: 0.985)
        }
        let pulse = 0.5 + 0.5 * sin(clock.pulse)
        let colors: [Color] = [
            base, tone(b, 0.55), base,
            tone(c, 0.70), tone(a, 0.75 + 0.25 * pulse * energy), tone(b, 0.45),
            tone(a, 0.40), tone(c, 0.60), base,
        ]
        return MeshGradient(width: 3, height: 3, points: points, colors: colors, smoothsColors: true)
    }
}

/// The backdrops' clock. Each motion has its own counter, advanced by the time since the last
/// frame at the speed the current state asks for, and the energy eases toward its target the
/// same way. A change of state therefore changes how fast the backdrop moves, never where it is.
/// A reference type on purpose: the timeline reads and advances it without causing view updates.
@MainActor final class BackdropClock {
    struct Reading {
        var phase: Double, pulse: Double, sweep: Double, energy: Double
    }

    /// One clock per backdrop kind, shared by every instance, so a backdrop that is replaced
    /// (a new hue, a new mode) carries on where the old one was.
    static let fluid = BackdropClock()
    static let dev = BackdropClock()

    private var last: Date?
    private var phase: Double = 0
    private var pulse: Double = 0
    private var sweep: Double = 0.2
    private var energy: Double = 0

    /// `phaseSpeed`, `pulseSpeed` and `sweepPeriod` say how fast each counter runs at rest (first
    /// value) and at full energy (second).
    func advance(to date: Date, energy target: Double, phaseSpeed: (Double, Double) = (0.16, 0.36),
                 pulseSpeed: (Double, Double) = (0.4, 1.5), sweepPeriod: (Double, Double) = (11, 4)) -> Reading {
        let dt = last.map { min(0.25, max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        // Eases toward the target over about a second.
        energy += (target - energy) * min(1, dt * 2.6)
        func speed(_ s: (Double, Double)) -> Double { s.0 + (s.1 - s.0) * energy }
        phase += dt * speed(phaseSpeed)
        pulse += dt * speed(pulseSpeed)
        sweep = (sweep + dt / speed(sweepPeriod)).truncatingRemainder(dividingBy: 1)
        return Reading(phase: phase, pulse: pulse, sweep: sweep, energy: energy)
    }
}
