import AppKit
import Metal
import QuartzCore

/// Draws one frame of a background effect. `render` is called on the effects thread, never on
/// the main thread, so everything it reads must be guarded by the renderer's own lock.
protocol EffectRenderer: AnyObject, Sendable {
    func render(into drawable: CAMetalDrawable, size: CGSize, cost: FrameCost)
}

/// The one thread every background effect draws on. The effects have their own display links
/// here, so a busy main thread (a long list updating, a scan result arriving, a clean running)
/// can never hold a frame back.
final class EffectThread: @unchecked Sendable {
    static let shared = EffectThread()
    private let runLoop: CFRunLoop

    private init() {
        final class Box: @unchecked Sendable { var loop: CFRunLoop? }
        let box = Box()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.loop = CFRunLoopGetCurrent()
            // A run loop with no source returns at once: this timer keeps it alive.
            let keep = Timer(timeInterval: 3600, repeats: true) { _ in }
            RunLoop.current.add(keep, forMode: .default)
            ready.signal()
            while true { RunLoop.current.run(mode: .default, before: .distantFuture) }
        }
        thread.name = "Macnolia effects"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = box.loop!
    }

    func perform(_ block: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }
}

/// Owns an effect's display link on the effects thread. The view tells it its size and whether
/// it should run; the driver starts, stops and restarts the link, picks the resolution from the
/// measured GPU cost, and restarts a link that has gone quiet (after sleep, a display change or
/// a Space switch a link can stop while it still counts as running).
final class EffectDriver: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    /// GPU milliseconds a frame may cost before the effect drops to half resolution.
    static let budget: Double = 2.0
    static let device = MTLCreateSystemDefaultDevice()

    let layer: CAMetalLayer
    private let renderer: EffectRenderer
    private let lock = NSLock()
    // Guarded by `lock`: written on the main thread, read on the effects thread.
    private var size = CGSize.zero
    private var scale: CGFloat = 2
    private var attached = false
    private var paused = false
    private var still = false
    private var lively = false
    // Effects thread only.
    private var link: CAMetalDisplayLink?
    private var watchdog: Timer?
    private var lastDraw = CFAbsoluteTimeGetCurrent()
    private var linkStarted = CFAbsoluteTimeGetCurrent()
    private let cost = FrameCost()
    private var half = false

    init(renderer: EffectRenderer) {
        self.renderer = renderer
        let layer = CAMetalLayer()
        layer.device = Self.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.contentsGravity = .resize
        self.layer = layer
        super.init()
    }

    /// The view's size in points, its backing scale, and whether it sits in a window.
    func update(size: CGSize, scale: CGFloat, attached: Bool) {
        lock.withLock {
            self.size = size
            self.scale = scale
            self.attached = attached
        }
        sync()
    }

    /// `paused`: the window cannot be seen. `still`: Reduce Motion, one frame per change.
    /// `lively`: the effect is moving fast enough to deserve 60 frames a second.
    func configure(paused: Bool, still: Bool, lively: Bool) {
        lock.withLock {
            self.paused = paused
            self.still = still
            self.lively = lively
        }
        sync()
    }

    /// Stops for good, when the view goes away.
    func shutDown() {
        lock.withLock { attached = false }
        sync()
    }

    private func sync() {
        EffectThread.shared.perform { [self] in apply() }
    }

    private func apply() {
        let (size, attached, paused, still, lively) = lock.withLock { (size, attached, paused, still, lively) }
        let visible = attached && size.width > 1 && size.height > 1
        guard visible, !paused, !still else {
            stopLink()
            // Reduce Motion: one still frame whenever something changes.
            if visible, still, !paused { drawStill() }
            return
        }
        if link == nil { startLink() }
        let rate: Float = lively ? 60 : 30
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: rate)
    }

    private func startLink() {
        let link = CAMetalDisplayLink(metalLayer: layer)
        link.delegate = self
        link.preferredFrameLatency = 1
        link.add(to: .current, forMode: .default)
        self.link = link
        linkStarted = CFAbsoluteTimeGetCurrent()
        lastDraw = linkStarted
        if watchdog == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkAlive() }
            RunLoop.current.add(timer, forMode: .default)
            watchdog = timer
        }
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        watchdog?.invalidate()
        watchdog = nil
    }

    /// Frames stopped coming although the effect should be running: make a new link.
    private func checkAlive() {
        guard link != nil, CFAbsoluteTimeGetCurrent() - lastDraw > 1.5 else { return }
        link?.invalidate()
        link = nil
        startLink()
    }

    private func drawStill() {
        fitDrawable()
        guard let drawable = layer.nextDrawable() else { return }
        draw(drawable)
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        fitDrawable()
        draw(update.drawable)
    }

    /// Full resolution, or half when the effect costs more than its budget (the shapes are
    /// soft, so it looks the same); back to full when the cost is well below it again.
    private func fitDrawable() {
        let ms = cost.average
        if !half, ms > Self.budget { half = true } else if half, ms < Self.budget * 0.25 { half = false }
        let (size, scale) = lock.withLock { (size, scale) }
        let factor = scale * (half ? 0.5 : 1)
        let want = CGSize(width: max(1, (size.width * factor).rounded()), height: max(1, (size.height * factor).rounded()))
        if layer.drawableSize != want { layer.drawableSize = want }
    }

    private func draw(_ drawable: CAMetalDrawable) {
        let size = lock.withLock { size }
        lastDraw = CFAbsoluteTimeGetCurrent()
        renderer.render(into: drawable, size: size, cost: cost)
    }

    var isHalfResolution: Bool { half }
}

/// The view an effect draws into: a Metal layer and its driver. It only reports its size and
/// window; the drawing happens on the effects thread.
final class EffectView: NSView {
    let driver: EffectDriver

    init(renderer: EffectRenderer) {
        driver = EffectDriver(renderer: renderer)
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { driver.layer }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        report()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        report()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        report()
    }

    private func report() {
        driver.update(size: bounds.size, scale: window?.backingScaleFactor ?? 2, attached: window != nil)
    }
}

extension MTLRenderPassDescriptor {
    /// A pass that clears the drawable to transparent and draws into it.
    static func clearing(_ drawable: CAMetalDrawable) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        return pass
    }
}
