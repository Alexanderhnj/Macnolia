import AppKit
import Metal
import QuartzCore
import SwiftUI

/// What the particles are doing.
public enum ParticleMode: Sendable, Hashable {
    /// Slow drifting motes, like pollen in still air.
    case idle
    /// Streaming in toward the focus point (the scan control).
    case scanning
    /// A soft outward bloom from the focus point, then back to idle.
    case done
    /// Cancelled or failed: the motes slow down and dim.
    case calm
    /// The user just pressed Start: energy gathers toward the start control.
    case gather
    /// An action (moving to the Trash, quitting, freeing memory) is running: a steady, gentler stream.
    case acting
    /// An action finished: one soft wave, then a calm settle.
    case settled
}

/// How the field looks. The behaviour (drift, stream, bloom) is the same in each.
public enum ParticleStyle: Int, Sendable, Hashable {
    /// Motes drifting like pollen in still air.
    case pollen
    /// A slow spiral galaxy; the scan stream curves in and the finish swirls out.
    case galaxy
    /// Falling columns of dot-matrix hex digits, for Dev mode.
    case rain
    /// Magnolia petals drifting down through fine pollen.
    case petals
}

/// The colour ground drawn under the particles in the same pass, so the whole backdrop is one
/// draw on the effects thread and the app does nothing per frame.
public struct BackdropGround: Sendable, Equatable {
    var base: SIMD3<Float>, a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>
    var energy: Float
    var dark: Bool

    /// The colours for a hue and a state. Working is brighter, a finished action brings
    /// in some fresh green, and everything else stays in the module's own family.
    public init(accent: AccentHue, state: BackdropState, dark: Bool) {
        self.dark = dark
        let done = state == .done
        let glow = state == .idle ? 0.55 : state == .scanning ? 0.90 : 0.69
        func rgb(_ h: Double, _ s: Double, _ b: Double) -> SIMD3<Float> {
            let c = NSColor(hue: h, saturation: min(1, max(0, s)), brightness: b, alpha: 1).usingColorSpace(.sRGB) ?? .white
            return SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
        }
        func tone(_ h: AccentHue, _ strength: Double) -> SIMD3<Float> {
            dark ? rgb(h.hue, h.saturation * 0.9, 0.16 + 0.38 * strength * glow)
                : rgb(h.hue, h.saturation * (0.10 + 0.30 * strength * glow), 0.985)
        }
        // Over a whole window coral reads as pink and a blue turned further as lavender, and the
        // app is neither: red hues sit on apricot, and blues only drift toward teal.
        let accent = accent.hue < 0.06 || accent.hue > 0.9 ? AccentHue(hue: 0.065, saturation: accent.saturation * 0.8) : accent
        let near = accent.hue > 0.5 ? -0.018 : 0.018
        base = dark ? rgb(accent.hue, 0.40, 0.07) : rgb(accent.hue, 0.06, 0.975)
        a = tone(accent, 0.95)
        // Full green turns muddy on dark, so there it leans to sea green and stays quieter.
        let fresh = dark ? AccentHue(hue: 0.47, saturation: AccentHue.success.saturation) : AccentHue.success
        b = done ? tone(fresh, dark ? 0.50 : 0.75) : tone(accent.rotated(near), 0.55)
        c = done ? tone(fresh, dark ? 0.38 : 0.55) : tone(accent.rotated(-0.035), 0.75)
        energy = state == .scanning ? 1 : state == .done ? 0.4 : 0
    }

    func eased(to other: BackdropGround, _ k: Float) -> BackdropGround {
        var g = other
        g.base = base + (other.base - base) * k
        g.a = a + (other.a - a) * k
        g.b = b + (other.b - b) * k
        g.c = c + (other.c - c) * k
        g.energy = energy + (other.energy - energy) * k
        return g
    }
}

public enum ParticleDensity: String, Sendable, CaseIterable, Identifiable {
    case full = "Full", subtle = "Subtle", off = "Off"
    public var id: String { rawValue }
}

/// A field of soft glowing motes, drawn by a Metal shader (Particles.metal) in its own view
/// with its own display link on the effects thread. Neither SwiftUI nor the main thread is
/// involved frame to frame: each frame the effects thread works out a few numbers and issues
/// one draw, and the GPU finds the motes for each pixel by hashing grid cells, so the cost does
/// not grow with the number of motes and a busy app never holds a frame back.
public struct ParticleField: View {
    public var mode: ParticleMode
    public var accent: AccentHue
    public var density: ParticleDensity
    public var style: ParticleStyle
    /// Where scanning particles stream to and the bloom starts, in this view's coordinates.
    public var focus: CGPoint?
    /// Times at which something was found; each makes a brief spark.
    public var sparks: [Date]
    public var paused: Bool
    /// The colour ground to draw underneath; nil leaves the layer clear.
    public var ground: BackdropState?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(mode: ParticleMode, accent: AccentHue, density: ParticleDensity, style: ParticleStyle = .pollen,
                focus: CGPoint? = nil, sparks: [Date] = [], paused: Bool = false, ground: BackdropState? = nil) {
        self.ground = ground
        self.mode = mode
        self.accent = accent
        self.density = density
        self.style = style
        self.focus = focus
        self.sparks = sparks
        self.paused = paused
    }

    public var body: some View {
        Group {
            if density == .off && ground == nil {
                Color.clear
            } else {
                ParticleMetalView(settings: settings)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var settings: ParticleSettings {
        let dark = colorScheme == .dark
        let a = accent, b = accent.rotated(0.07)
        func rgb(_ h: Double, _ sat: Double, _ bri: Double) -> SIMD3<Float> {
            let c = NSColor(hue: h, saturation: min(1, sat), brightness: bri, alpha: 1).usingColorSpace(.sRGB) ?? .white
            return SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
        }
        if style == .rain {
            // Blue to cyan, with a pale cyan head, whatever the module hue.
            return ParticleSettings(
                mode: mode, style: style,
                tintA: SIMD3(0.16, 0.42, 0.95), tintB: SIMD3(0.62, 0.96, 1.0),
                strength: dark ? 0.55 : 0.5,
                density: density == .full ? 0.7 : 0.32,
                focus: focus, sparks: sparks, paused: paused, still: reduceMotion)
        }
        return ParticleSettings(
            mode: mode, style: style,
            tintA: dark ? rgb(a.hue, a.saturation * 0.85, 1) : rgb(a.hue, a.saturation * 1.1, 0.62),
            tintB: dark ? rgb(b.hue, b.saturation * 0.6, 1) : rgb(b.hue, b.saturation * 1.2, 0.7),
            strength: dark ? 0.62 : 0.42,
            density: density == .full ? 0.7 : 0.32,
            focus: focus, sparks: sparks,
            paused: paused, still: reduceMotion, particles: density != .off,
            ground: ground.map { BackdropGround(accent: accent, state: $0, dark: dark) })
    }
}

struct ParticleSettings: Equatable {
    var mode: ParticleMode
    var style: ParticleStyle
    var tintA: SIMD3<Float>
    var tintB: SIMD3<Float>
    var strength: Float
    var density: Float
    var focus: CGPoint?
    var sparks: [Date]
    var paused: Bool
    var still: Bool
    var particles = true
    var ground: BackdropGround?
}

private struct ParticleMetalView: NSViewRepresentable {
    var settings: ParticleSettings

    func makeNSView(context: Context) -> EffectView {
        let view = EffectView(renderer: context.coordinator.renderer)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: EffectView, context: Context) {
        context.coordinator.renderer.apply(settings)
        view.driver.configure(paused: settings.paused, still: settings.still, lively: settings.mode.isLively,
                              opaque: settings.ground != nil, detail: settings.style == .petals ? 0.7 : 1)
    }

    static func dismantleNSView(_ view: EffectView, coordinator: ParticlePointer) {
        coordinator.detach()
        view.driver.shutDown()
    }

    func makeCoordinator() -> ParticlePointer { ParticlePointer() }
}

/// Follows the pointer and clicks over the field on the main thread and hands them to the renderer.
@MainActor final class ParticlePointer {
    let renderer = ParticleRenderer()
    private weak var view: EffectView?
    private var monitor: Any?

    func attach(to view: EffectView) {
        self.view = view
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerEvent(event) }
            return event
        }
    }

    func detach() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func pointerEvent(_ event: NSEvent) {
        guard let view, let window = view.window, event.window === window else { return }
        window.acceptsMouseMovedEvents = true
        let p = view.convert(event.locationInWindow, from: nil)
        guard view.bounds.contains(p) else { return }
        // The shader's origin is the top-left corner.
        let point = CGPoint(x: p.x, y: view.isFlipped ? p.y : view.bounds.height - p.y)
        renderer.pointer(at: point, click: event.type == .leftMouseDown)
    }
}

/// Draws the particle shader. Settings arrive from the main thread; frames are drawn on the
/// effects thread; `lock` guards everything the two share.
final class ParticleRenderer: EffectRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: ParticleSettings?
    private let clock = ModeClock()
    /// The pointer in view coordinates, and when it last moved (it fades out when it rests).
    private var pointer = CGPoint(x: -1000, y: -1000)
    private var pointerMoved = Date.distantPast
    /// Clicks: where and when, drawn like sparks.
    private var pokes: [(CGPoint, Date)] = []
    private let pipeline: MTLRenderPipelineState?
    private let queue: MTLCommandQueue?
    private var lastLogged = 0
    /// The ground as drawn, easing toward the one asked for. Effects thread only.
    private var shownGround: BackdropGround?
    private var lastFrame = Date.distantPast
    static let logStats = ProcessInfo.processInfo.arguments.contains("--effects-stats")

    init() {
        let device = EffectDriver.device
        let library = try? device?.makeDefaultLibrary(bundle: .module)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library?.makeFunction(name: "particleVertex")
        desc.fragmentFunction = library?.makeFunction(name: "particleFragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try? device?.makeRenderPipelineState(descriptor: desc)
        queue = device?.makeCommandQueue()
    }

    func apply(_ new: ParticleSettings) {
        lock.withLock {
            let old = settings
            settings = new
            if old?.mode != new.mode { clock.switchTo(new.mode) }
            if let old, new.sparks.count > old.sparks.count || new.sparks.last != old.sparks.last { clock.sparked() }
        }
    }

    func pointer(at point: CGPoint, click: Bool) {
        lock.withLock {
            guard settings?.still == false else { return }
            pointer = point
            pointerMoved = Date()
            if click {
                pokes = pokes.filter { Date().timeIntervalSince($0.1) < 0.9 }.suffix(3) + [(point, Date())]
            }
        }
    }

    func render(into drawable: CAMetalDrawable, size: CGSize, cost: FrameCost) {
        let date = Date()
        let snapshot: (ParticleSettings, ModeClock.Uniforms, CGPoint, Date, [(CGPoint, Date)])? = lock.withLock {
            guard let settings else { return nil }
            let u = settings.still ? ModeClock.Uniforms.still : clock.uniforms(at: date)
            return (settings, u, pointer, pointerMoved, pokes)
        }
        guard let (settings, u, pointer, pointerMoved, pokes) = snapshot, let pipeline, let queue,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: .clearing(drawable)) else { return }
        let scale = Float(CGFloat(drawable.texture.width) / max(1, size.width))
        let focus = settings.focus ?? CGPoint(x: size.width * 0.58, y: size.height * 0.45)
        var sparkData: [Float] = []
        for (p, t) in pokes {
            let age = date.timeIntervalSince(t)
            guard age >= 0, age < 0.9 else { continue }
            sparkData += [Float(p.x), Float(p.y), Float(age)]
        }
        for s in settings.sparks.suffix(6 - sparkData.count / 3) {
            let age = date.timeIntervalSince(s)
            guard age >= 0, age < 0.9 else { continue }
            let seed = s.timeIntervalSinceReferenceDate * 7.31
            let angle = fract(seed) * .pi * 2
            let ring = 95 + fract(seed * 3.7) * 70
            sparkData += [Float(focus.x + cos(angle) * ring), Float(focus.y + sin(angle) * ring), Float(age)]
        }
        // Rain reads its own clock, which already runs faster while scanning.
        let time = settings.style == .rain ? u.rainTime : u.time
        var values: [Float] = [Float(size.width), Float(size.height), time, settings.density,
                               u.idle, u.scan, u.scanFlow, u.bloom, u.bloomFlow,
                               settings.strength * u.dim, Float(focus.x), Float(focus.y), scale,
                               Float(sparkData.count / 3),
                               settings.tintA.x, settings.tintA.y, settings.tintA.z, 1,
                               settings.tintB.x, settings.tintB.y, settings.tintB.z, 1]
        values += sparkData
        values += [Float](repeating: 0, count: max(0, 22 + 18 - values.count))
        values += [Float(settings.style.rawValue), u.bloomSpin, Float(size.width * 0.64), Float(size.height * 0.40)]
        // The pointer: present while it moves, fading over two seconds once it rests.
        let rest = date.timeIntervalSince(pointerMoved)
        let presence = settings.still ? 0 : Float(max(0, 1 - max(0, rest - 0.6) / 2.0))
        values += [Float(pointer.x), Float(pointer.y), presence]
        // A new hue or state washes in over about a second, wherever the last one had got to.
        let dt = min(0.25, max(0, date.timeIntervalSince(lastFrame)))
        lastFrame = date
        if let wanted = settings.ground {
            let g = settings.still ? wanted : (shownGround ?? wanted).eased(to: wanted, Float(1 - exp(-dt * 2.6)))
            shownGround = g
            values += [1, g.base.x, g.base.y, g.base.z, g.a.x, g.a.y, g.a.z, g.b.x, g.b.y, g.b.z, g.c.x, g.c.y, g.c.z,
                       u.fieldTime * 0.55, g.energy, g.dark ? 1 : 0]
        } else {
            values += [Float](repeating: 0, count: 15) + [settings.tintB.x + settings.tintB.y > 1.5 ? 1 : 0]
        }
        values.append(settings.particles ? 1 : 0)
        encoder.setRenderPipelineState(pipeline)
        values.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        #if DEBUG
        if Self.logStats, cost.frames > 0, cost.frames % 300 == 0, cost.frames != lastLogged {
            lastLogged = cost.frames
            print(String(format: "effects-gpu style=%d mode=%@ avg=%.3fms drawable=%dx%d", settings.style.rawValue,
                         "\(settings.mode)", cost.average, drawable.texture.width, drawable.texture.height))
        }
        #endif
        buffer.addCompletedHandler { b in
            let ms = (b.gpuEndTime - b.gpuStartTime) * 1000
            if ms > 0 { cost.add(ms) }
        }
        buffer.present(drawable)
        buffer.commit()
    }
}

/// Keeps the blend between modes and every moving quantity continuous from frame to frame.
/// Nothing here multiplies a clock by a changing speed: each motion has its own counter that
/// is advanced by the time since the last frame, so a change of mode changes how fast things
/// move and never where they are. Used under its renderer's lock.
final class ModeClock {
    struct Uniforms {
        var time: Float, idle: Float, scan: Float, scanFlow: Float, bloom: Float, bloomFlow: Float, dim: Float, bloomSpin: Float
        /// Rain's clock (faster while scanning) and the flow field's clock.
        var rainTime: Float, fieldTime: Float
        /// Seconds since the last bloom began.
        var bloomAge: Double
        static let still = Uniforms(time: 1000, idle: 1, scan: 0, scanFlow: 0, bloom: 0, bloomFlow: 0, dim: 1, bloomSpin: 0,
                                    rainTime: 1000, fieldTime: 320, bloomAge: 100)
    }

    struct Weights {
        var idle: Double, scan: Double, bloom: Double, dim: Double
        static let rest = Weights(idle: 1, scan: 0, bloom: 0, dim: 1)

        func mixed(to other: Weights, _ k: Double) -> Weights {
            Weights(idle: idle + (other.idle - idle) * k, scan: scan + (other.scan - scan) * k,
                    bloom: bloom + (other.bloom - bloom) * k, dim: dim + (other.dim - dim) * k)
        }
    }

    private(set) var mode: ParticleMode = .idle
    private var since = Date()
    /// What was on screen when the mode last changed: the blend starts from there, so a change
    /// in the middle of another change never jumps.
    private var from = Weights.rest
    private var shown = Weights.rest
    private var bloomStart = Date.distantPast
    private var lastFrame: Date?
    private var time: Double = 40
    private var flow: Double = 0
    private var rainTime: Double = 40
    private var fieldTime: Double = 13
    private var recentSparks: [Date] = []

    func switchTo(_ new: ParticleMode) {
        guard new != mode else { return }
        from = shown
        mode = new
        since = Date()
        if new == .done || new == .settled { bloomStart = since }
    }

    func sparked() {
        let now = Date()
        recentSparks = recentSparks.filter { now.timeIntervalSince($0) < 3 } + [now]
    }

    func uniforms(at date: Date) -> Uniforms {
        let dt = lastFrame.map { min(0.1, max(0, date.timeIntervalSince($0))) } ?? 0
        lastFrame = date
        let age = date.timeIntervalSince(since)
        shown = from.mixed(to: Self.weights(mode, age: age), smoothstep(0, 0.9, age))
        // The stream speeds up while things are being found or removed.
        recentSparks.removeAll { date.timeIntervalSince($0) >= 3 }
        let activity = min(1.2, Double(recentSparks.count) * 0.15)
        flow += dt * (Self.streamSpeed(mode) + activity)
        time += dt * (1 + 0.8 * shown.scan + 0.6 * shown.bloom)
        rainTime += dt * (1 + 1.6 * shown.scan)
        fieldTime += dt * (0.32 + 0.9 * shown.scan + 0.3 * shown.bloom)
        let bloomAge = date.timeIntervalSince(bloomStart)
        return Uniforms(time: Float(time.truncatingRemainder(dividingBy: 20_000)),
                        idle: Float(shown.idle), scan: Float(shown.scan), scanFlow: Float(flow),
                        bloom: Float(shown.bloom), bloomFlow: Float(-easeOut(min(1, bloomAge / 2.6)) * 9 + 2),
                        dim: Float(shown.dim), bloomSpin: Float(-easeOut(min(1, bloomAge / 3.2)) * 2.4),
                        rainTime: Float(rainTime.truncatingRemainder(dividingBy: 20_000)),
                        fieldTime: Float(fieldTime.truncatingRemainder(dividingBy: 20_000)), bloomAge: bloomAge)
    }

    /// How fast the inward stream runs, in grid cells a second.
    static func streamSpeed(_ mode: ParticleMode) -> Double {
        switch mode {
        case .scanning: 0.55
        case .gather: 1.3
        case .acting: 0.95
        case .idle, .calm, .done, .settled: 0.4
        }
    }

    /// Where each mode settles: how much drift, stream and bloom, and how bright.
    static func weights(_ mode: ParticleMode, age: Double) -> Weights {
        switch mode {
        case .idle: Weights(idle: 1, scan: 0, bloom: 0, dim: 1)
        case .scanning: Weights(idle: 0.35, scan: 1, bloom: 0, dim: 1)
        case .done: Weights(idle: smoothstep(0.8, 3.0, age), scan: 0, bloom: 1 - smoothstep(2.4, 4.4, age), dim: 1)
        case .calm: Weights(idle: 1, scan: 0, bloom: 0, dim: 0.5)
        case .gather: Weights(idle: 0.25, scan: 1, bloom: 0, dim: 1)
        case .acting: Weights(idle: 0.5, scan: 0.85, bloom: 0, dim: 1)
        case .settled: Weights(idle: smoothstep(1.0, 3.2, age), scan: 0, bloom: 1 - smoothstep(2.6, 5.0, age), dim: 1)
        }
    }
}

/// GPU milliseconds per frame, averaged over the last frames. Written from Metal's completion
/// thread, read on the effects thread.
final class FrameCost: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Double] = []
    private var total: Double = 0
    private var count = 0

    func add(_ ms: Double) {
        lock.lock(); defer { lock.unlock() }
        samples.append(ms)
        total += ms
        count += 1
        if samples.count > 90 { total -= samples.removeFirst() }
    }

    var frames: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    var average: Double {
        lock.lock(); defer { lock.unlock() }
        return samples.isEmpty ? 0 : total / Double(samples.count)
    }
}

extension ParticleMode {
    /// Modes that move enough to deserve 60 frames a second.
    var isLively: Bool {
        switch self {
        case .scanning, .done, .gather, .acting, .settled: true
        case .idle, .calm: false
        }
    }
}

@inline(__always) func fract(_ x: Double) -> Double { x - floor(x) }

@inline(__always) func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

@inline(__always) func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
