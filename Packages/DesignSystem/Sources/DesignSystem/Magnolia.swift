import AppKit
import QuartzCore
import SwiftUI

/// What the flower is doing.
public enum MagnoliaMood: Sendable, Hashable {
    /// Swaying a little, as in still air.
    case resting
    /// Looking for something: the glow breathes.
    case searching
    /// Letting go: petals drift off it.
    case shedding
}

/// The magnolia from the app icon, alive: a bud that opens petal by petal as `open` goes from 0
/// to 1, sways while it rests, leans toward the pointer and lets petals go when clicked.
///
/// Every petal is drawn once into a bitmap and then only moved by Core Animation, so the motion
/// runs in the window server at 30 frames a second and the app itself does nothing per frame.
public struct Magnolia: View {
    public var open: Double
    public var size: CGFloat
    public var accent: AccentHue
    public var mood: MagnoliaMood
    /// Each new value lets a handful of petals fly.
    public var burst: Int
    /// Leans toward the pointer and answers a click. Off for small flowers.
    public var responds: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(open: Double, size: CGFloat, accent: AccentHue = .brand, mood: MagnoliaMood = .resting,
                burst: Int = 0, responds: Bool = true) {
        self.open = open
        self.size = size
        self.accent = accent
        self.mood = mood
        self.burst = burst
        self.responds = responds
    }

    public var body: some View {
        MagnoliaLayers(look: .init(size: size, accent: accent, dark: colorScheme == .dark, still: reduceMotion, responds: responds),
                       open: min(1, max(0, open)), mood: mood, burst: burst)
            .frame(width: size, height: size * MagnoliaShape.aspect)
            .accessibilityHidden(true)
    }
}

/// The flower's geometry in the icon's 1024-point space (Tools/icon/make_icon.py), shared by the
/// living flower and the small still ones.
public enum MagnoliaShape {
    struct Petal {
        var angle: Double, length: CGFloat, width: CGFloat, cup: CGFloat, x: CGFloat, y: CGFloat
        var inner: Bool
        /// When, on the way from bud to flower, this petal starts to open (0...1).
        var start: Double
    }

    /// The part of the icon's square the open flower fills.
    static let bounds = CGRect(x: 52, y: 190, width: 920, height: 640)
    public static let aspect: CGFloat = 640 / 920
    static let base = CGPoint(x: 512, y: 724)

    // Back petals open first (middle, then sides), then the outer pair, then the front ones.
    static let back: [Petal] = [
        .init(angle: -68, length: 400, width: 108, cup: 0.04, x: -44, y: 26, inner: false, start: 0.30),
        .init(angle: 68, length: 400, width: 108, cup: 0.04, x: 44, y: 26, inner: false, start: 0.34),
        .init(angle: -20, length: 452, width: 146, cup: 0, x: -40, y: 0, inner: true, start: 0.10),
        .init(angle: 20, length: 452, width: 146, cup: 0, x: 40, y: 0, inner: true, start: 0.14),
        .init(angle: 0, length: 470, width: 146, cup: 0, x: 0, y: 0, inner: true, start: 0),
    ]
    static let front: [Petal] = [
        .init(angle: -41, length: 392, width: 142, cup: 0.16, x: -70, y: 36, inner: false, start: 0.42),
        .init(angle: 41, length: 392, width: 142, cup: 0.16, x: 70, y: 36, inner: false, start: 0.46),
        .init(angle: -14, length: 350, width: 146, cup: 0.16, x: -30, y: 74, inner: false, start: 0.58),
        .init(angle: 14, length: 350, width: 146, cup: 0.16, x: 30, y: 74, inner: false, start: 0.62),
    ]

    /// One petal pointing up from `o`: narrow base, broad tip. `scale` 1 is icon space.
    static func petalPath(length: CGFloat, width: CGFloat, cup: CGFloat, base o: CGPoint, scale: CGFloat) -> CGPath {
        let L = length * scale, W = width * scale, c = cup * W
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x, y: o.y + y) }
        let path = CGMutablePath()
        path.move(to: o)
        path.addCurve(to: p(W * 0.86, L * 0.74), control1: p(W * 0.55, L * 0.10), control2: p(W, L * 0.45))
        path.addCurve(to: p(0, L), control1: p(W * 0.70, L * 0.97 + c), control2: p(W * 0.20, L * 1.02))
        path.addCurve(to: p(-W * 0.86, L * 0.74), control1: p(-W * 0.20, L * 1.02), control2: p(-W * 0.70, L * 0.97 + c))
        path.addCurve(to: o, control1: p(-W, L * 0.45), control2: p(-W * 0.55, L * 0.10))
        path.closeSubpath()
        return path
    }

    /// The four colours of a petal, base to tip. The brand flower uses the icon's own glacier
    /// palette; every other hue gets the same steps in its own colour.
    static func colors(inner: Bool, dark: Bool, accent: AccentHue) -> [CGColor] {
        if accent == .brand {
            let hex: [Int] = switch (inner, dark) {
            case (false, false): [0x123C8C, 0x1F6FC4, 0xB9DDF8, 0xF8FCFF]
            case (false, true): [0x0C2C6C, 0x1760B0, 0x8EC3EE, 0xEDF6FF]
            case (true, false): [0x1C52A6, 0x3E90DA, 0xE0F0FD, 0xFFFFFF]
            case (true, true): [0x14408E, 0x2B7BC6, 0xBCDCF6, 0xF3F9FF]
            }
            return hex.map { CGColor(srgbRed: CGFloat(($0 >> 16) & 0xFF) / 255, green: CGFloat(($0 >> 8) & 0xFF) / 255, blue: CGFloat($0 & 0xFF) / 255, alpha: 1) }
        }
        let steps: [(Double, Double, Double)] = switch (inner, dark) {
        case (false, false): [(0.02, 0.86, 0.55), (0, 0.78, 0.78), (-0.01, 0.30, 0.96), (-0.01, 0.04, 1)]
        case (false, true): [(0.02, 0.88, 0.42), (0, 0.84, 0.68), (-0.01, 0.42, 0.92), (-0.01, 0.08, 1)]
        case (true, false): [(0.02, 0.80, 0.64), (0, 0.62, 0.86), (-0.01, 0.14, 0.99), (-0.01, 0.01, 1)]
        case (true, true): [(0.02, 0.84, 0.55), (0, 0.72, 0.78), (-0.01, 0.24, 0.96), (-0.01, 0.05, 1)]
        }
        return steps.map { shift, s, b in
            let h = (accent.hue + shift + 1).truncatingRemainder(dividingBy: 1)
            return NSColor(hue: h, saturation: min(1, s * (0.55 + accent.saturation * 0.6)), brightness: b, alpha: 1).cgColor
        }
    }

    /// One petal as a bitmap, its base in the middle of the bottom edge.
    static func petalImage(_ p: Petal, dark: Bool, accent: AccentHue, scale: CGFloat, pixels: CGFloat) -> (CGImage, CGSize)? {
        let size = CGSize(width: p.width * 2.1 * scale, height: p.length * 1.08 * scale)
        guard let ctx = context(size, pixels) else { return nil }
        let base = CGPoint(x: size.width / 2, y: 0)
        let path = petalPath(length: p.length, width: p.width, cup: p.cup, base: base, scale: scale)
        let c = colors(inner: p.inner, dark: dark, accent: accent)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: c as CFArray, locations: [0, 0.16, 0.55, 1]) {
            ctx.drawLinearGradient(g, start: base, end: CGPoint(x: base.x, y: size.height), options: [])
        }
        // A soft light from the left, so the petal reads as curved.
        if let shine = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [CGColor(gray: 1, alpha: dark ? 0.16 : 0.34), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1]) {
            let at = CGPoint(x: size.width * 0.36, y: size.height * 0.70)
            ctx.drawRadialGradient(shine, startCenter: at, startRadius: 0, endCenter: at, endRadius: size.width * 0.55, options: [])
        }
        // The faint midrib that makes a petal read as waxy.
        let rib = CGMutablePath()
        let L = p.length * scale
        rib.move(to: CGPoint(x: base.x, y: L * 0.08))
        rib.addCurve(to: CGPoint(x: base.x, y: L * 0.86), control1: CGPoint(x: base.x + 6 * scale, y: L * 0.35),
                     control2: CGPoint(x: base.x + 4 * scale, y: L * 0.62))
        ctx.addPath(rib)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: p.inner ? 0.24 : 0.16))
        ctx.setLineWidth(max(0.6, 4 * scale))
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
        // A glassy rim, as the icon's petals have.
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(max(0.6, 3.2 * scale))
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        if let rim = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                colors: [CGColor(gray: 1, alpha: 0.10), CGColor(gray: 1, alpha: 0.75)] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(rim, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
        ctx.restoreGState()
        return ctx.makeImage().map { ($0, size) }
    }

    /// The upright cone in the middle, base at the bottom.
    static func coneImage(dark: Bool, accent: AccentHue, scale: CGFloat, pixels: CGFloat) -> (CGImage, CGSize)? {
        let size = CGSize(width: 84 * scale, height: 170 * scale)
        guard let ctx = context(size, pixels) else { return nil }
        let x = size.width / 2, h = size.height, s = scale
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: h - 4 * s))
        path.addCurve(to: CGPoint(x: x + 32 * s, y: 12 * s), control1: CGPoint(x: x + 22 * s, y: h - 12 * s), control2: CGPoint(x: x + 34 * s, y: 80 * s))
        path.addCurve(to: CGPoint(x: x - 32 * s, y: 12 * s), control1: CGPoint(x: x + 16 * s, y: 0), control2: CGPoint(x: x - 16 * s, y: 0))
        path.addCurve(to: CGPoint(x: x, y: h - 4 * s), control1: CGPoint(x: x - 34 * s, y: 80 * s), control2: CGPoint(x: x - 22 * s, y: h - 12 * s))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.clip()
        let body = colors(inner: false, dark: dark, accent: accent)[2]
        let top = dark ? CGColor(srgbRed: 0.94, green: 0.90, blue: 0.70, alpha: 1) : CGColor(srgbRed: 0.97, green: 0.94, blue: 0.78, alpha: 1)
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [body, top] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h), options: [])
        }
        return ctx.makeImage().map { ($0, size) }
    }

    /// A single small loose petal for the ones that drift off.
    static func loosePetal(dark: Bool, accent: AccentHue, height: CGFloat, pixels: CGFloat) -> CGImage? {
        petalImage(.init(angle: 0, length: 400, width: 128, cup: 0.12, x: 0, y: 0, inner: true, start: 0),
                   dark: dark, accent: accent, scale: height / 432, pixels: pixels)?.0
    }

    private static func context(_ size: CGSize, _ pixels: CGFloat) -> CGContext? {
        let w = Int((size.width * pixels).rounded(.up)), h = Int((size.height * pixels).rounded(.up))
        guard w > 0, h > 0 else { return nil }
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.scaleBy(x: pixels, y: pixels)
        return ctx
    }
}

private struct MagnoliaLayers: NSViewRepresentable {
    var look: MagnoliaView.Look
    var open: Double
    var mood: MagnoliaMood
    var burst: Int

    func makeNSView(context: Context) -> MagnoliaView { MagnoliaView() }

    func updateNSView(_ view: MagnoliaView, context: Context) {
        view.apply(look: look, open: open, mood: mood, burst: burst)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MagnoliaView, context: Context) -> CGSize? {
        CGSize(width: look.size, height: look.size * MagnoliaShape.aspect)
    }
}

/// The flower's layers. Not flipped: petals grow upward from their base.
final class MagnoliaView: NSView {
    struct Look: Equatable {
        var size: CGFloat, accent: AccentHue, dark: Bool, still: Bool, responds: Bool
    }

    private final class PetalLayers {
        let petal: MagnoliaShape.Petal
        /// Turns a little back and forth, for ever; `body` inside it opens and closes.
        let sway = CALayer()
        let body = CALayer()
        init(_ petal: MagnoliaShape.Petal) { self.petal = petal }
    }

    private var look: Look?
    private var open: Double = -1
    private var mood: MagnoliaMood = .resting
    private var burst: Int?
    /// Everything but the glow and the loose petals: leans toward the pointer.
    private let flower = CALayer()
    private let glow = CAGradientLayer()
    private let cone = CALayer()
    private var petals: [PetalLayers] = []
    private let emitter = CAEmitterLayer()
    private var tracking: NSTrackingArea?
    private var drawnScale: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        layer?.addSublayer(glow)
        // Loose petals leave from behind the flower, so they never look like spots on it.
        layer?.addSublayer(emitter)
        layer?.addSublayer(flower)
        emitter.renderMode = .unordered
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Clicks go through to nothing else: the flower answers them itself, but never takes focus.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard look?.responds == true, let superview else { return nil }
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let look, let scale = window?.backingScaleFactor, scale != drawnScale { build(look) }
    }

    func apply(look new: Look, open: Double, mood: MagnoliaMood, burst: Int) {
        let rebuilt = new != look
        if rebuilt {
            look = new
            build(new)
        }
        if rebuilt || open != self.open {
            let first = self.open < 0 || rebuilt
            self.open = open
            pose(animated: !first)
        }
        if rebuilt || mood != self.mood {
            self.mood = mood
            breathe()
            shed(mood == .shedding && !new.still ? 5 : 0)
        }
        if let old = self.burst, old != burst, !new.still { puff() }
        self.burst = burst
    }

    // MARK: Building

    private var unit: CGFloat { (look?.size ?? 1) / MagnoliaShape.bounds.width }

    /// Icon space (y down) to this view's points (y up).
    private func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (x - MagnoliaShape.bounds.minX) * unit, y: (MagnoliaShape.bounds.maxY - y) * unit)
    }

    private func build(_ look: Look) {
        let pixels = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        drawnScale = pixels
        let size = CGSize(width: look.size, height: look.size * MagnoliaShape.aspect)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        flower.sublayers?.forEach { $0.removeFromSuperlayer() }
        flower.bounds = CGRect(origin: .zero, size: size)
        // Leans around its base, like a flower on a stem.
        flower.anchorPoint = CGPoint(x: 0.5, y: 0.16)
        flower.position = CGPoint(x: size.width / 2, y: size.height * 0.16)
        petals = []

        func add(_ p: MagnoliaShape.Petal) {
            guard let (image, s) = MagnoliaShape.petalImage(p, dark: look.dark, accent: look.accent, scale: unit, pixels: pixels) else { return }
            let l = PetalLayers(p)
            for layer in [l.sway, l.body] {
                layer.bounds = CGRect(origin: .zero, size: s)
                layer.anchorPoint = CGPoint(x: 0.5, y: 0)
            }
            l.sway.position = place(MagnoliaShape.base.x + p.x, MagnoliaShape.base.y + p.y)
            l.body.position = CGPoint(x: s.width / 2, y: 0)
            l.body.contents = image
            l.body.contentsScale = pixels
            l.body.opacity = p.inner ? 0.95 : 0.91
            l.sway.addSublayer(l.body)
            flower.addSublayer(l.sway)
            petals.append(l)
        }
        MagnoliaShape.back.forEach(add)
        if let (image, s) = MagnoliaShape.coneImage(dark: look.dark, accent: look.accent, scale: unit, pixels: pixels) {
            cone.bounds = CGRect(origin: .zero, size: s)
            cone.anchorPoint = CGPoint(x: 0.5, y: 0)
            cone.position = place(512, 512)
            cone.contents = image
            cone.contentsScale = pixels
            flower.addSublayer(cone)
        }
        MagnoliaShape.front.forEach(add)

        let hue = look.accent == .brand ? NSColor(srgbRed: 0.16, green: 0.50, blue: 0.84, alpha: 1)
            : NSColor(hue: look.accent.hue, saturation: look.accent.saturation, brightness: 0.86, alpha: 1)
        let strength = look.dark ? 0.52 : 0.40
        glow.colors = [hue.withAlphaComponent(strength).cgColor, hue.withAlphaComponent(strength * 0.42).cgColor,
                       hue.withAlphaComponent(0).cgColor]
        glow.locations = [0, 0.45, 1]
        glow.bounds = CGRect(x: 0, y: 0, width: look.size * 1.25, height: look.size * 1.05)
        glow.position = CGPoint(x: size.width / 2, y: size.height * 0.46)
        emitter.frame = CGRect(origin: .zero, size: size)
        emitter.emitterPosition = CGPoint(x: size.width / 2, y: size.height * 0.55)
        emitter.emitterSize = CGSize(width: size.width * 0.46, height: size.height * 0.36)
        emitter.emitterShape = .rectangle
        emitter.emitterCells = nil
        emitter.birthRate = 0
        looseImage = MagnoliaShape.loosePetal(dark: look.dark, accent: look.accent, height: max(12, look.size * 0.085), pixels: pixels)
        sway(look.still)
    }

    // MARK: Moving

    private static let frames = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)

    private func sway(_ still: Bool) {
        for (i, l) in petals.enumerated() {
            l.sway.removeAllAnimations()
            guard !still else { continue }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            let reach = (0.9 + 0.35 * Double(i % 3)) * .pi / 180
            a.fromValue = -reach
            a.toValue = reach
            a.duration = 3.4 + Double((i * 7) % 5) * 0.46
            a.timeOffset = Double(i) * 0.83
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.preferredFrameRateRange = Self.frames
            a.isRemovedOnCompletion = false
            l.sway.add(a, forKey: "sway")
        }
    }

    private func breathe() {
        glow.removeAnimation(forKey: "breathe")
        guard look?.still == false else { return }
        let a = CABasicAnimation(keyPath: "transform.scale")
        let lively = mood != .resting
        a.fromValue = lively ? 0.90 : 0.97
        a.toValue = lively ? 1.14 : 1.04
        a.duration = lively ? 1.3 : 4.2
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.preferredFrameRateRange = Self.frames
        a.isRemovedOnCompletion = false
        glow.add(a, forKey: "breathe")
    }

    /// Puts every petal where `open` says, springing there from where it is.
    private func pose(animated: Bool) {
        let still = look?.still == true
        for l in petals {
            let p = l.petal
            // Each petal opens over a window of its own on the way from bud to flower.
            let span = 0.38
            let t = min(1, max(0, (open - p.start * (1 - span)) / span))
            let e = t * t * (3 - 2 * t)
            let side = CGFloat(e)
            // Closed, the petals stand together as a slim bud; open, each takes its own angle.
            let angle = (0.10 + 0.90 * e) * p.angle
            let sx = 0.62 + 0.38 * side, sy = (p.inner ? 0.80 : 0.86) + (p.inner ? 0.10 : 0.04) * side
            var m = CATransform3DMakeTranslation(-p.x * unit * (1 - side) * 0.92, 0, 0)
            m = CATransform3DRotate(m, CGFloat(-angle * .pi / 180), 0, 0, 1)
            m = CATransform3DScale(m, sx, sy, 1)
            move(l.body, to: m, animated: animated && !still)
        }
        let c = CGFloat(min(1, max(0, (open - 0.2) / 0.4)))
        move(cone, to: CATransform3DScale(CATransform3DMakeTranslation(0, -46 * unit * (1 - c), 0), 0.8 + 0.2 * c, 0.7 + 0.3 * c, 1), animated: animated && !still)
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.9 : 0)
        glow.opacity = Float(0.45 + 0.55 * open)
        cone.opacity = Float(c)
        CATransaction.commit()
    }

    private func move(_ layer: CALayer, to transform: CATransform3D, animated: Bool) {
        let from = layer.presentation()?.transform ?? layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = transform
        CATransaction.commit()
        guard animated else { return }
        let a = CASpringAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: from)
        a.toValue = NSValue(caTransform3D: transform)
        a.mass = 1
        a.stiffness = 46
        a.damping = 9.5
        a.duration = a.settlingDuration
        layer.add(a, forKey: "pose")
    }

    // MARK: Loose petals

    private var looseImage: CGImage?

    private func cell(rate: Float, burst: Bool) -> CAEmitterCell? {
        guard let looseImage else { return nil }
        let s = look?.size ?? 200
        let c = CAEmitterCell()
        c.contents = looseImage
        c.contentsScale = drawnScale
        c.birthRate = rate
        c.lifetime = burst ? 3.2 : 4.6
        c.lifetimeRange = 1.2
        c.velocity = burst ? s * 0.62 : s * 0.20
        c.velocityRange = s * 0.22
        c.emissionLongitude = .pi / 2
        c.emissionRange = burst ? .pi * 1.1 : .pi * 0.7
        // Falls slowly and drifts to one side, as in a light wind.
        c.yAcceleration = burst ? -s * 0.22 : -s * 0.05
        c.xAcceleration = s * 0.045
        c.spin = 0.7
        c.spinRange = 2.4
        c.emissionLatitude = 0
        c.scale = burst ? 0.95 : 0.8
        c.scaleRange = 0.35
        c.scaleSpeed = -0.08
        c.alphaSpeed = -0.28
        c.alphaRange = 0.2
        return c
    }

    private func shed(_ rate: Float) {
        guard rate > 0, let c = cell(rate: rate, burst: false) else {
            emitter.birthRate = 0
            return
        }
        emitter.emitterCells = [c]
        emitter.beginTime = CACurrentMediaTime()
        emitter.birthRate = 1
    }

    /// A handful of petals at once: a finished clean, or a click on the flower.
    func puff() {
        guard look?.still == false, let c = cell(rate: 90, burst: true) else { return }
        emitter.emitterCells = [c]
        emitter.beginTime = CACurrentMediaTime()
        emitter.birthRate = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.emitter.birthRate = 0
                guard self.mood == .shedding else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    MainActor.assumeIsolated { if self?.mood == .shedding { self?.shed(5) } }
                }
            }
        }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        guard look?.responds == true else { return }
        let t = NSTrackingArea(rect: bounds.insetBy(dx: -60, dy: -40), options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) { lean(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { lean(nil) }

    private func lean(_ point: CGPoint?) {
        guard look?.still == false, bounds.width > 1 else { return }
        var m = CATransform3DIdentity
        if let point {
            let x = max(-1, min(1, (point.x - bounds.midX) / (bounds.width / 2)))
            let y = max(-1, min(1, (point.y - bounds.midY) / (bounds.height / 2)))
            m.m34 = -1 / (bounds.width * 3)
            m = CATransform3DRotate(m, x * 0.16, 0, 1, 0)
            m = CATransform3DRotate(m, -y * 0.10, 1, 0, 0)
            m = CATransform3DRotate(m, -x * 0.045, 0, 0, 1)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.5)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        flower.transform = m
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        guard look?.still == false else { return }
        puff()
        // The whole flower gives a little.
        let a = CASpringAnimation(keyPath: "transform.scale")
        a.fromValue = 0.94
        a.toValue = 1
        a.stiffness = 180
        a.damping = 8
        a.duration = a.settlingDuration
        flower.add(a, forKey: "press")
    }
}

/// One petal pointing up, for progress marks and legends.
public struct PetalMark: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let scale = rect.height / 410
        let up = MagnoliaShape.petalPath(length: 400, width: min(150, rect.width / 2 / scale), cup: 0.1, base: .zero, scale: scale)
        return Path(up).applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: rect.midX, ty: rect.maxY))
    }
}
