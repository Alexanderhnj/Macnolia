import DesignSystem
import SwiftUI

// MARK: - Bloom

/// The Macnolia magnolia from the app icon (Tools/icon/make_icon.py, candidate D3, glacier
/// palette), drawn as vector layers in the icon's 1024-point space so each petal can unfold.
struct MagnoliaBloom: View {
    /// 0 is a closed bud, 1 is the open flower as in the icon.
    var open: Bool
    var size: CGFloat
    var dark: Bool
    var animated = true

    private struct Petal {
        var angle: Double, length: CGFloat, width: CGFloat, cup: CGFloat, x: CGFloat, y: CGFloat
        var inner: Bool, delay: Double
    }

    private static let center = CGPoint(x: 512, y: 724)
    // Back petals open first (middle, then sides), the front ones after, outer before inner.
    private static let back: [Petal] = [
        .init(angle: -17, length: 450, width: 146, cup: 0, x: -40, y: 0, inner: true, delay: 0.10),
        .init(angle: 17, length: 450, width: 146, cup: 0, x: 40, y: 0, inner: true, delay: 0.10),
        .init(angle: 0, length: 470, width: 146, cup: 0, x: 0, y: 0, inner: true, delay: 0.0),
    ]
    private static let front: [Petal] = [
        .init(angle: -36, length: 385, width: 142, cup: 0.16, x: -70, y: 36, inner: false, delay: 0.26),
        .init(angle: 36, length: 385, width: 142, cup: 0.16, x: 70, y: 36, inner: false, delay: 0.26),
        .init(angle: -12, length: 365, width: 150, cup: 0.16, x: -30, y: 74, inner: false, delay: 0.40),
        .init(angle: 12, length: 365, width: 150, cup: 0.16, x: 30, y: 74, inner: false, delay: 0.40),
    ]

    var body: some View {
        ZStack {
            glow
            ForEach(Array(Self.back.enumerated()), id: \.offset) { _, p in petal(p) }
            cone
            ForEach(Array(Self.front.enumerated()), id: \.offset) { _, p in petal(p) }
            heart
        }
        .frame(width: 1024, height: 1024)
        .scaleEffect(size / 1024)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func anim(_ delay: Double) -> Animation? {
        animated ? .spring(duration: 0.95, bounce: 0.28).delay(delay) : nil
    }

    private func colors(_ inner: Bool) -> [Color] {
        // deep, base, body, tip
        switch (inner, dark) {
        case (false, false): [0x123C8C, 0x1F6FC4, 0xB9DDF8, 0xF8FCFF].map(Color.init(hex:))
        case (false, true): [0x0C2C6C, 0x1760B0, 0x8EC3EE, 0xEDF6FF].map(Color.init(hex:))
        case (true, false): [0x1C52A6, 0x3E90DA, 0xE0F0FD, 0xFFFFFF].map(Color.init(hex:))
        case (true, true): [0x14408E, 0x2B7BC6, 0xBCDCF6, 0xF3F9FF].map(Color.init(hex:))
        }
    }

    private func petal(_ p: Petal) -> some View {
        let c = colors(p.inner)
        let h = p.length * 1.05
        return PetalShape(length: p.length, width: p.width, cup: p.cup)
            .fill(LinearGradient(stops: [.init(color: c[0], location: 0), .init(color: c[1], location: 0.16),
                                         .init(color: c[2], location: 0.55), .init(color: c[3], location: 1)],
                                 startPoint: .bottom, endPoint: .top))
            .overlay {
                // A glassy rim, as the icon's petals have.
                PetalShape(length: p.length, width: p.width, cup: p.cup)
                    .stroke(LinearGradient(colors: [.white.opacity(0.7), .white.opacity(0.15)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 3)
            }
            .overlay {
                // The faint midrib that makes a petal read as waxy.
                Path { path in
                    path.move(to: CGPoint(x: p.width, y: h - p.length * 0.08))
                    path.addCurve(to: CGPoint(x: p.width, y: h - p.length * 0.86),
                                  control1: CGPoint(x: p.width + 6, y: h - p.length * 0.35),
                                  control2: CGPoint(x: p.width + 4, y: h - p.length * 0.62))
                }
                .stroke(.white.opacity(p.inner ? 0.22 : 0.12), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            .opacity(open ? (p.inner ? 0.94 : 0.9) : 0)
            .frame(width: p.width * 2, height: h)
            .scaleEffect(x: open ? 1 : 0.45, y: open ? 1 : 0.3, anchor: .bottom)
            .rotationEffect(.degrees(open ? p.angle : p.angle * 0.15), anchor: .bottom)
            .scaleEffect(x: 1, y: 0.9, anchor: .bottom)
            .position(x: Self.center.x + p.x, y: Self.center.y + p.y - h / 2)
            .animation(anim(p.delay), value: open)
    }

    private var glow: some View {
        Ellipse()
            .fill(RadialGradient(colors: [Color(hex: dark ? 0x1C5CA6 : 0x1F6FC4).opacity(dark ? 0.55 : 0.7), .clear],
                                 center: .center, startRadius: 0, endRadius: 360))
            .frame(width: 880, height: 720)
            .position(x: 512, y: 554)
            .scaleEffect(open ? 1 : 0.4)
            .opacity(open ? 1 : 0)
            .animation(animated ? .easeOut(duration: 1.1) : nil, value: open)
    }

    private var cone: some View {
        ZStack {
            Ellipse()
                .fill(RadialGradient(stops: [.init(color: Color(hex: 0xFFF6DA).opacity(0.85), location: 0),
                                             .init(color: Color(hex: 0xA8D8FF).opacity(0.35), location: 0.45),
                                             .init(color: Color(hex: 0xA8D8FF).opacity(0), location: 1)],
                                     center: .center, startRadius: 0, endRadius: 120))
                .frame(width: 240, height: 216)
                .position(x: 512, y: 452)
            ConeShape()
                .fill(LinearGradient(colors: [Color(hex: dark ? 0xEFE6B4 : 0xF6F0C8), Color(hex: 0xA6D2F2)],
                                     startPoint: .top, endPoint: .bottom))
        }
        .frame(width: 1024, height: 1024)
        .offset(y: open ? 0 : 60)
        .opacity(open ? 1 : 0)
        .animation(anim(0.22), value: open)
    }

    private var heart: some View {
        Ellipse()
            .fill(RadialGradient(stops: [.init(color: Color(hex: dark ? 0xFFE7A8 : 0xFFF3C4), location: 0),
                                         .init(color: Color(hex: 0x8CCBFF).opacity(0.75), location: 0.35),
                                         .init(color: Color(hex: 0x8CCBFF).opacity(0), location: 1)],
                                 center: .center, startRadius: 0, endRadius: 140))
            .frame(width: 280, height: 220)
            .position(x: Self.center.x, y: Self.center.y - 150)
            .blendMode(.plusLighter)
            .opacity(open ? 0.28 : 0)
            .scaleEffect(open ? 1 : 0.5)
            .animation(animated ? .easeOut(duration: 0.9).delay(0.45) : nil, value: open)
    }
}

/// One petal pointing up from the bottom centre of its frame: narrow base, broad tip.
private struct PetalShape: Shape {
    var length: CGFloat, width: CGFloat, cup: CGFloat

    func path(in rect: CGRect) -> Path {
        let L = length, W = width, c = cup * W
        let o = CGPoint(x: rect.midX, y: rect.maxY)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x, y: o.y + y) }
        var path = Path()
        path.move(to: o)
        path.addCurve(to: p(W * 0.86, -L * 0.74), control1: p(W * 0.55, -L * 0.10), control2: p(W, -L * 0.45))
        path.addCurve(to: p(0, -L), control1: p(W * 0.70, -L * 0.97 - c), control2: p(W * 0.20, -L * 1.02))
        path.addCurve(to: p(-W * 0.86, -L * 0.74), control1: p(-W * 0.20, -L * 1.02), control2: p(-W * 0.70, -L * 0.97 - c))
        path.addCurve(to: o, control1: p(-W, -L * 0.45), control2: p(-W * 0.55, -L * 0.10))
        path.closeSubpath()
        return path
    }
}

/// The magnolia's upright cone, in the icon's 1024-point space.
private struct ConeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 512, y: 358))
        path.addCurve(to: CGPoint(x: 544, y: 502), control1: CGPoint(x: 534, y: 366), control2: CGPoint(x: 546, y: 442))
        path.addCurve(to: CGPoint(x: 480, y: 502), control1: CGPoint(x: 528, y: 514), control2: CGPoint(x: 496, y: 514))
        path.addCurve(to: CGPoint(x: 512, y: 358), control1: CGPoint(x: 478, y: 442), control2: CGPoint(x: 490, y: 366))
        path.closeSubpath()
        return path
    }
}

extension Color {
    init(hex: Int) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Splash

/// The cold-launch splash inside the main window: the magnolia unfolds petal by petal, the name
/// glows in under it, then the flower flies to the sidebar logo while the app fades in.
/// About 2 seconds; a click or any key skips it; Reduce Motion shows a still and fades.
struct LaunchSplash: View {
    enum Stage: Int, Comparable {
        case bud, bloom, word, settle, done
        static func < (a: Stage, b: Stage) -> Bool { a.rawValue < b.rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var stage: Stage = .bud
    @State private var keyMonitor: Any?
    @State private var skipped = false
    var finished: () -> Void

    /// Shown once per process, on the first main window only.
    @MainActor static var shown = false

    static var enabled: Bool {
        let args = AppSettings.args
        if args.contains("--no-splash") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        return !shown
    }

    private let bloomSize: CGFloat = 260

    var body: some View {
        let dark = colorScheme == .dark
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            let centre = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2 - 40)
            // The logo's centre in this view's space; the icon's artwork fills 824 of its 1024 points.
            let logo = model.logoFrame
            let target = logo == .zero ? centre : CGPoint(x: logo.midX - frame.minX, y: logo.midY - frame.minY)
            let settled = stage >= .settle
            ZStack {
                backdrop(dark)
                    .opacity(settled ? 0 : 1)
                    .animation(.easeInOut(duration: 0.6), value: settled)

                MagnoliaBloom(open: stage >= .bloom, size: bloomSize, dark: dark, animated: !AppSettings.reduceMotion)
                    .scaleEffect(settled ? (logo.width * 0.8) / bloomSize : 1)
                    .position(settled ? target : centre)
                    .opacity(stage == .done ? 0 : 1)
                    .animation(settled ? .spring(duration: 0.7, bounce: 0.12) : nil, value: settled)
                    .animation(.easeOut(duration: 0.25), value: stage == .done)

                wordmark(dark)
                    .position(x: centre.x, y: centre.y + bloomSize * 0.5 + 34)
                    .opacity(stage >= .word && !settled ? 1 : 0)
                    .blur(radius: stage >= .word ? 0 : 14)
                    .scaleEffect(settled ? 0.94 : 1)
                    .animation(.easeOut(duration: settled ? 0.3 : 0.75), value: stage)
            }
        }
        .ignoresSafeArea()
        .contentShape(.rect)
        .onTapGesture { skip() }
        .allowsHitTesting(stage < .settle)
        .task { await run() }
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard stage < .settle else { return event }
                skip()
                return nil
            }
        }
        .onDisappear { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
        .accessibilityLabel(AppBrand.displayName)
    }

    private func backdrop(_ dark: Bool) -> some View {
        ZStack {
            (dark ? Color(hex: 0x050B18) : Color(hex: 0xEEF5FC))
            RadialGradient(colors: [Color(hex: dark ? 0x10417C : 0x9CCBF2).opacity(dark ? 0.75 : 0.55), .clear],
                           center: UnitPoint(x: 0.5, y: 0.42), startRadius: 0, endRadius: 520)
        }
    }

    private func wordmark(_ dark: Bool) -> some View {
        let ink = dark
            ? LinearGradient(colors: [Color(hex: 0xEAF5FF), Color(hex: 0x8CCBFF)], startPoint: .top, endPoint: .bottom)
            : LinearGradient(colors: [Color(hex: 0x1F6FC4), Color(hex: 0x123C8C)], startPoint: .top, endPoint: .bottom)
        return Text(AppBrand.displayName)
            .font(.system(size: 64, weight: .bold, design: .rounded))
            .tracking(stage >= .word ? 0.5 : 10)
            .foregroundStyle(ink)
            .shadow(color: Color(hex: dark ? 0x2F8FE0 : 0x5AA8EC).opacity(dark ? 0.85 : 0.55), radius: 22)
            .shadow(color: Color(hex: 0x8CCBFF).opacity(dark ? 0.5 : 0.3), radius: 6)
            .fixedSize()
    }

    private func run() async {
        #if DEBUG
        // Screenshots: --splash-stage=bud|bloom|word holds the splash at that stage.
        if let held = AppSettings.args.first(where: { $0.hasPrefix("--splash-stage=") })?.split(separator: "=").last {
            let target: Stage = held == "bud" ? .bud : held == "bloom" ? .bloom : .word
            if target >= .bloom { stage = .bloom }
            try? await Task.sleep(for: .milliseconds(1000))
            if target >= .word { stage = .word }
            return
        }
        #endif
        if AppSettings.reduceMotion {
            stage = .word
            try? await Task.sleep(for: .milliseconds(900))
            await finish()
            return
        }
        try? await Task.sleep(for: .milliseconds(120))
        stage = .bloom
        try? await Task.sleep(for: .milliseconds(700))
        guard !skipped else { return }
        stage = .word
        try? await Task.sleep(for: .milliseconds(850))
        guard !skipped else { return }
        await finish()
    }

    private func skip() {
        guard !skipped, stage < .settle else { return }
        skipped = true
        Task { await finish(fast: true) }
    }

    private func finish(fast: Bool = false) async {
        if stage < .bloom { stage = .bloom }
        stage = .settle
        model.splashing = false
        try? await Task.sleep(for: .milliseconds(fast ? 450 : 650))
        stage = .done
        try? await Task.sleep(for: .milliseconds(260))
        finished()
    }
}
