import AppKit
import CoreText
import Metal
import QuartzCore
import SwiftUI

/// Dev mode's "Flow" background: small monospaced characters on a grid, each picked from a
/// brightness ramp (` .:-=+*#%@`, with a few code glyphs) driven by a smooth animated flow field,
/// so it reads as ASCII-art fluid. Calm drift when idle; while scanning the flow speeds up and
/// swirls into the scan control; a finished scan sends one wave out from it.
///
/// Drawn by Flow.metal with one full-screen draw and a glyph atlas made once, in its own Metal
/// view with its own display link on the effects thread, like `ParticleField`. It halves its resolution above the 2 ms
/// GPU budget, pauses when the window is hidden, and draws one still frame under Reduce Motion.
public struct FlowField: View {
    public var mode: ParticleMode
    public var density: ParticleDensity
    /// Where the scan pulls the flow, in this view's coordinates.
    public var focus: CGPoint?
    /// Width of the leading strip (the sidebar) drawn quieter.
    public var dimLeading: CGFloat
    /// Panels and cards (window coordinates) to stay quiet under; at most 16 are used.
    public var masks: [CGRect]
    public var paused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(mode: ParticleMode, density: ParticleDensity, focus: CGPoint? = nil, dimLeading: CGFloat = 0,
                masks: [CGRect] = [], paused: Bool = false) {
        self.masks = masks
        self.mode = mode
        self.density = density
        self.focus = focus
        self.dimLeading = dimLeading
        self.paused = paused
    }

    public var body: some View {
        Group {
            if density == .off {
                Color.clear
            } else {
                FlowMetalView(settings: FlowSettings(mode: mode, strength: density == .full ? 0.34 : 0.2,
                                                     focus: focus, dimLeading: dimLeading, masks: masks,
                                                     paused: paused, still: reduceMotion))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct FlowSettings: Equatable {
    var mode: ParticleMode
    var strength: Float
    var focus: CGPoint?
    var dimLeading: CGFloat
    var masks: [CGRect]
    var paused: Bool
    var still: Bool
}

private struct FlowMetalView: NSViewRepresentable {
    var settings: FlowSettings

    func makeNSView(context: Context) -> EffectView { EffectView(renderer: context.coordinator) }

    func updateNSView(_ view: EffectView, context: Context) {
        context.coordinator.apply(settings)
        view.driver.configure(paused: settings.paused, still: settings.still, lively: settings.mode.isLively)
    }

    static func dismantleNSView(_ view: EffectView, coordinator: FlowRenderer) {
        view.driver.shutDown()
    }

    func makeCoordinator() -> FlowRenderer { FlowRenderer() }
}

/// The glyphs, in shader order: the ramp from blank to dense, then the code glyphs.
enum FlowGlyphs {
    static let all: [String] = [" ", ".", ":", "-", "=", "+", "*", "#", "%", "@", "/", "\\", "|", "<", ">", "{", "}"]
    /// The cell in points: 9 pt monospaced type.
    static let cell = CGSize(width: 6.2, height: 11)
    static let atlasScale: CGFloat = 3
    static let maxMasks = 16

    /// White glyphs on black in a single-channel texture, one cell per glyph in a row.
    static func makeAtlas(device: MTLDevice) -> MTLTexture? {
        let cw = Int((cell.width * atlasScale).rounded()), ch = Int((cell.height * atlasScale).rounded())
        let w = cw * all.count, h = ch
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let font = NSFont.monospacedSystemFont(ofSize: 9 * atlasScale, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CGColor(gray: 1, alpha: 1)]
        for (i, g) in all.enumerated() where g != " " {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: g, attributes: attrs))
            let bounds = CTLineGetBoundsWithOptions(line, [])
            ctx.textPosition = CGPoint(x: CGFloat(i * cw) + (CGFloat(cw) - bounds.width) / 2 - bounds.minX,
                                       y: (CGFloat(ch) - font.capHeight) / 2)
            CTLineDraw(line, ctx)
        }
        guard let data = ctx.data else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w)
        return texture
    }
}

/// Draws Flow.metal. Shares the mode clock, the cost meter and the effects thread with the
/// particles: settings arrive from the main thread, frames are drawn on the effects thread.
final class FlowRenderer: EffectRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: FlowSettings?
    private let clock = ModeClock()
    private let pipeline: MTLRenderPipelineState?
    private let queue: MTLCommandQueue?
    private let atlas: MTLTexture?
    private var lastLogged = 0

    init() {
        let device = EffectDriver.device
        let library = try? device?.makeDefaultLibrary(bundle: .module)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library?.makeFunction(name: "flowVertex")
        desc.fragmentFunction = library?.makeFunction(name: "flowFragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try? device?.makeRenderPipelineState(descriptor: desc)
        queue = device?.makeCommandQueue()
        atlas = device.flatMap { FlowGlyphs.makeAtlas(device: $0) }
    }

    func apply(_ new: FlowSettings) {
        lock.withLock {
            let old = settings
            settings = new
            if old?.mode != new.mode { clock.switchTo(new.mode) }
        }
    }

    func render(into drawable: CAMetalDrawable, size: CGSize, cost: FrameCost) {
        let date = Date()
        let snapshot: (FlowSettings, ModeClock.Uniforms)? = lock.withLock {
            guard let settings else { return nil }
            return (settings, settings.still ? ModeClock.Uniforms.still : clock.uniforms(at: date))
        }
        guard let (settings, u) = snapshot, let pipeline, let queue, let atlas,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: .clearing(drawable)) else { return }
        let focus = settings.focus ?? CGPoint(x: size.width * 0.58, y: size.height * 0.45)
        let reach = hypot(size.width, size.height)
        // A finished scan or action sends one wave out from the control.
        let bloomRadius = easeOut(min(1, u.bloomAge / 2.4)) * reach
        let bloom = Float(max(0, 1 - u.bloomAge / 3.0)) * min(1, u.bloom * 1.5)
        let a = SIMD3<Float>(0.18, 0.45, 0.95), b = SIMD3<Float>(0.55, 0.92, 1.0)
        var values: [Float] = [Float(size.width), Float(size.height), u.fieldTime, settings.strength * u.dim,
                               u.idle, u.scan, u.scanFlow, bloom, Float(bloomRadius),
                               Float(focus.x), Float(focus.y), Float(CGFloat(drawable.texture.width) / max(1, size.width)),
                               Float(FlowGlyphs.cell.width), Float(FlowGlyphs.cell.height), Float(FlowGlyphs.all.count),
                               Float(settings.dimLeading),
                               a.x, a.y, a.z, b.x, b.y, b.z, settings.still ? 1 : 0]
        // Up to 16 masks, largest first: x, y, width, height each, after the count.
        let masks = settings.masks.filter { $0.width > 1 && $0.height > 1 && $0.intersects(CGRect(origin: .zero, size: size)) }
            .sorted { $0.width * $0.height > $1.width * $1.height }.prefix(FlowGlyphs.maxMasks)
        values.append(Float(masks.count))
        for m in masks { values += [Float(m.minX), Float(m.minY), Float(m.width), Float(m.height)] }
        values += [Float](repeating: 0, count: (FlowGlyphs.maxMasks - masks.count) * 4)
        encoder.setRenderPipelineState(pipeline)
        values.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setFragmentTexture(atlas, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        #if DEBUG
        if ParticleRenderer.logStats, cost.frames > 0, cost.frames % 300 == 0, cost.frames != lastLogged {
            lastLogged = cost.frames
            print(String(format: "effects-gpu style=flow mode=%@ avg=%.3fms drawable=%dx%d",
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
