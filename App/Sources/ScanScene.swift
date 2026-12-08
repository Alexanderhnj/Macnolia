import DesignSystem
import SwiftUI

// MARK: - Scene

/// What a module's scanning scene draws in its centre.
enum ScanMotif {
    /// Space Map: rings of the disk building outward, segment by segment.
    case rings
    /// Duplicates: tiles drifting in from both sides and snapping into pairs.
    case pairs
    /// Simulators: a row of devices lighting up one after another.
    case devices
    /// Projects, worktrees: folders passing along a path while a cursor walks them.
    case folders
    /// Old & Large: bars rising and sorting themselves by height.
    case bars
    /// Updater: app tiles with a turning arrow ring.
    case refresh
    /// Uninstaller: app tiles opening to show the files they keep.
    case apps
    /// Anything else: a radar sweep.
    case sweep
}

/// One live figure in a scanning scene.
struct ScanCounter: Identifiable {
    var label: String
    var value: String
    var id: String { label }
}

/// The full-content scene a module shows while it works: an animated motif specific to the
/// module, what is being checked, live counters, the current item, and Cancel. Nothing of the
/// results layout shows until results exist.
struct ScanScene: View {
    let module: AppModule
    var motif: ScanMotif
    var title: String
    var detail: String
    var counters: [ScanCounter] = []
    var current: String?
    /// 0...1 when known; nil shows an indeterminate sweep.
    var progress: Double?
    var cancel: (() -> Void)?
    /// Extra live detail under the counters, such as which parts are done.
    var accessory: AnyView?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        let accent = module.accent
        VStack(spacing: Spacing.xl) {
            Spacer(minLength: 0)
            ScanMotifView(motif: motif, accent: accent, still: reduceMotion || AppSettings.reduceMotion)
                .frame(width: 280, height: 190)
                .scaleEffect(appeared ? 1 : 0.9)
                .opacity(appeared ? 1 : 0)
                .ambienceFocus()
            VStack(spacing: Spacing.s) {
                Text(title)
                    .font(Typography.heroTitle)
                    .contentTransition(.opacity)
                Text(detail)
                    .font(Typography.heroSubtitle)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }
            .backdropMask()
            progressLine(accent)
            if !counters.isEmpty {
                HStack(spacing: Spacing.m) {
                    ForEach(counters) { c in
                        VStack(spacing: Spacing.xxs) {
                            Text(c.value)
                                .font(.system(size: 22, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            Text(c.label)
                                .font(Typography.cardDetail)
                                .foregroundStyle(Palette.secondaryText)
                        }
                        .frame(minWidth: 120)
                        .padding(.vertical, Spacing.m)
                        .padding(.horizontal, Spacing.l)
                        .surface(.card)
                    }
                }
                .animation(Motion.count, value: counters.map(\.value))
            }
            if let accessory { accessory }
            if let current {
                Text(current)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Palette.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 520)
                    .backdropMask()
            }
            if let cancel {
                Button("Cancel", systemImage: "xmark", action: cancel)
                    .buttonStyle(.action(.secondary, .regular))
                    .keyboardShortcut(.cancelAction)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Layout.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .moduleAccent(accent)
        .onAppear {
            if reduceMotion { appeared = true } else { withAnimation(Motion.settle) { appeared = true } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title). \(detail)")
    }

    @ViewBuilder private func progressLine(_ accent: AccentHue) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Palette.tertiaryText.opacity(0.18))
            if let progress {
                Capsule().fill(accent.color.gradient)
                    .frame(width: max(8, 300 * min(1, max(0, progress))))
                    .animation(Motion.settle, value: progress)
            } else {
                TimelineView(.animation(paused: reduceMotion)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    let x = (sin(t * 1.6) * 0.5 + 0.5) * 220
                    Capsule().fill(accent.color.gradient).frame(width: 80).offset(x: x)
                }
            }
        }
        .frame(width: 300, height: 5)
        .clipShape(.capsule)
    }
}

// MARK: - Motifs

/// The animated drawing in the middle of a scanning scene. One Canvas per frame, no views per
/// element, so it stays cheap.
struct ScanMotifView: View {
    let motif: ScanMotif
    let accent: AccentHue
    var still = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { ctx in
            let t = still ? 1.4 : ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                draw(&g, size: size, t: t)
            }
        }
        .accessibilityHidden(true)
    }

    private var base: Color { accent.color }

    private func draw(_ g: inout GraphicsContext, size: CGSize, t: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        // A soft glow under every motif.
        g.fill(Path(ellipseIn: CGRect(x: c.x - 120, y: c.y - 90, width: 240, height: 180)),
               with: .radialGradient(Gradient(colors: [base.opacity(0.28), base.opacity(0)]), center: c, startRadius: 0, endRadius: 120))
        switch motif {
        case .rings: rings(&g, c: c, t: t)
        case .pairs: pairs(&g, c: c, t: t)
        case .devices: devices(&g, c: c, t: t)
        case .folders: folders(&g, c: c, t: t)
        case .bars: bars(&g, c: c, t: t)
        case .refresh: refresh(&g, c: c, t: t)
        case .apps: apps(&g, c: c, t: t)
        case .sweep: sweep(&g, c: c, t: t)
        }
    }

    private func rings(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        for ring in 0..<4 {
            let r = 26.0 + Double(ring) * 18
            let segments = 5 + ring * 3
            for s in 0..<segments {
                let start = Double(s) / Double(segments) * 360
                let span = 360 / Double(segments) - 3
                // Each segment grows in on its own beat, so the map seems to be measured.
                let phase = (t * 0.55 - Double(ring) * 0.22 - Double(s) * 0.07).truncatingRemainder(dividingBy: 3)
                let grow = min(1, max(0, phase < 0 ? phase + 3 : phase))
                guard grow > 0 else { continue }
                var p = Path()
                p.addArc(center: c, radius: r, startAngle: .degrees(start - 90), endAngle: .degrees(start - 90 + span * grow), clockwise: false)
                let hue = accent.rotated(Double(s) * 0.02 + Double(ring) * 0.03).color
                g.stroke(p, with: .color(hue.opacity(0.35 + 0.55 * grow)), style: StrokeStyle(lineWidth: 13, lineCap: .butt))
            }
        }
        g.fill(Path(ellipseIn: CGRect(x: c.x - 13, y: c.y - 13, width: 26, height: 26)), with: .color(base.opacity(0.9)))
    }

    private func tile(_ g: inout GraphicsContext, _ rect: CGRect, _ color: Color, symbol: Bool = true) {
        let shape = RoundedRectangle(cornerRadius: rect.width * 0.24, style: .continuous).path(in: rect)
        g.fill(shape, with: .linearGradient(Gradient(colors: [color.opacity(0.95), color.opacity(0.65)]),
                                            startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        g.stroke(shape, with: .color(.white.opacity(0.3)), lineWidth: 1)
        if symbol {
            let inner = rect.insetBy(dx: rect.width * 0.3, dy: rect.height * 0.3)
            g.fill(RoundedRectangle(cornerRadius: 2).path(in: inner), with: .color(.white.opacity(0.85)))
        }
    }

    private func pairs(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        // Three pairs: tiles drift in from the sides, meet, glow, and move on.
        for i in 0..<3 {
            let phase = (t * 0.45 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
            let y = c.y - 50 + Double(i) * 50
            let meet = min(1, phase / 0.55)
            let ease = 1 - pow(1 - meet, 3)
            let gap = 110 * (1 - ease) + 4
            let size = 34.0
            let alpha = phase > 0.85 ? (1 - phase) / 0.15 : min(1, phase / 0.1)
            var layer = g
            layer.opacity = alpha
            tile(&layer, CGRect(x: c.x - gap / 2 - size, y: y - size / 2, width: size, height: size), base)
            tile(&layer, CGRect(x: c.x + gap / 2, y: y - size / 2, width: size, height: size), accent.rotated(0.04).color)
            if meet >= 1 {
                let glow = min(1, (phase - 0.55) / 0.12)
                layer.stroke(RoundedRectangle(cornerRadius: 10).path(in: CGRect(x: c.x - size - 8, y: y - size / 2 - 5, width: size * 2 + 16, height: size + 10)),
                             with: .color(AccentHue.success.color.opacity(0.8 * glow)), lineWidth: 2)
            }
        }
    }

    private func devices(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        let count = 5
        for i in 0..<count {
            let x = c.x + (Double(i) - 2) * 50
            let lit = (t * 1.1 - Double(i) * 0.35).truncatingRemainder(dividingBy: 4)
            let on = lit > 0 && lit < 2.4 ? min(1, lit / 0.3) : 0
            let rect = CGRect(x: x - 17, y: c.y - 34, width: 34, height: 68)
            let body = RoundedRectangle(cornerRadius: 8, style: .continuous).path(in: rect)
            g.fill(body, with: .color(Color.black.opacity(0.35)))
            g.stroke(body, with: .color(base.opacity(0.5 + 0.5 * on)), lineWidth: 2)
            let screen = RoundedRectangle(cornerRadius: 5, style: .continuous).path(in: rect.insetBy(dx: 3.5, dy: 5))
            g.fill(screen, with: .linearGradient(Gradient(colors: [base.opacity(0.15 + 0.75 * on), accent.rotated(0.06).color.opacity(0.1 + 0.6 * on)]),
                                                  startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        }
    }

    private func folders(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        // Folders slide along a gentle arc; the one under the cursor lifts and glows.
        let n = 7
        for i in 0..<n {
            let u = (Double(i) / Double(n) + t * 0.12).truncatingRemainder(dividingBy: 1)
            let x = c.x - 140 + u * 280
            let lift = exp(-pow((u - 0.5) / 0.08, 2))
            let y = c.y + 18 - sin(u * .pi) * 30 - lift * 14
            let s = 30 + lift * 12
            let alpha = sin(u * .pi)
            var layer = g
            layer.opacity = alpha
            let r = CGRect(x: x - s / 2, y: y - s * 0.38, width: s, height: s * 0.76)
            var tab = Path()
            tab.addRoundedRect(in: CGRect(x: r.minX, y: r.minY - s * 0.1, width: s * 0.42, height: s * 0.2), cornerSize: CGSize(width: 3, height: 3))
            layer.fill(tab, with: .color(base.opacity(0.85)))
            layer.fill(RoundedRectangle(cornerRadius: 5, style: .continuous).path(in: r), with: .color((lift > 0.5 ? accent.rotated(0.05).color : base).opacity(0.75 + 0.25 * lift)))
        }
        // The cursor walking the folders.
        var caret = Path()
        caret.addRoundedRect(in: CGRect(x: c.x - 1.5, y: c.y + 40, width: 3, height: 14), cornerSize: CGSize(width: 1.5, height: 1.5))
        g.fill(caret, with: .color(base.opacity(0.5 + 0.5 * (sin(t * 6) * 0.5 + 0.5))))
    }

    private func bars(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        let n = 9
        let cycle = (t * 0.35).truncatingRemainder(dividingBy: 1)
        let sorted = min(1, max(0, (cycle - 0.45) / 0.35))
        let heights = (0..<n).map { i in 30 + abs(sin(Double(i) * 2.17 + 1.3)) * 90 }
        let order = heights.enumerated().sorted { $0.element > $1.element }.map(\.offset)
        for (i, h) in heights.enumerated() {
            let target = Double(order.firstIndex(of: i) ?? i)
            let slot = Double(i) + (target - Double(i)) * (sorted * sorted * (3 - 2 * sorted))
            let grow = min(1, cycle / 0.4)
            let height = h * (1 - pow(1 - grow, 3))
            let x = c.x - Double(n) * 13 + slot * 26
            let rect = CGRect(x: x, y: c.y + 70 - height, width: 18, height: height)
            g.fill(RoundedRectangle(cornerRadius: 4).path(in: rect),
                   with: .linearGradient(Gradient(colors: [accent.rotated(0.04).color, base.opacity(0.55)]),
                                         startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        }
    }

    private func refresh(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        var ring = Path()
        ring.addArc(center: c, radius: 62, startAngle: .degrees(t * 120), endAngle: .degrees(t * 120 + 280), clockwise: false)
        g.stroke(ring, with: .color(base.opacity(0.8)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        let head = Angle.degrees(t * 120 + 280).radians
        let hp = CGPoint(x: c.x + cos(head) * 62, y: c.y + sin(head) * 62)
        g.fill(Path(ellipseIn: CGRect(x: hp.x - 6, y: hp.y - 6, width: 12, height: 12)), with: .color(base))
        for i in 0..<3 {
            let a = Double(i) / 3 * 2 * .pi + t * 0.4
            let p = CGPoint(x: c.x + cos(a) * 26, y: c.y + sin(a) * 26)
            tile(&g, CGRect(x: p.x - 15, y: p.y - 15, width: 30, height: 30), accent.rotated(Double(i) * 0.05).color)
        }
    }

    private func apps(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        // An app tile opens and the files it keeps fan out beneath it.
        let open = (sin(t * 1.2) * 0.5 + 0.5)
        for i in 0..<5 {
            let a = (Double(i) - 2) * 0.32 * open
            let d = 40 + 40 * open
            let p = CGPoint(x: c.x + sin(a) * d, y: c.y + 10 + cos(a) * d * 0.6)
            let r = CGRect(x: p.x - 10, y: p.y - 13, width: 20, height: 26)
            var layer = g
            layer.opacity = 0.3 + 0.7 * open
            layer.fill(RoundedRectangle(cornerRadius: 3).path(in: r), with: .color(.white.opacity(0.75)))
            layer.fill(Path(CGRect(x: r.minX + 4, y: r.minY + 6, width: 12, height: 2)), with: .color(base.opacity(0.7)))
            layer.fill(Path(CGRect(x: r.minX + 4, y: r.minY + 11, width: 9, height: 2)), with: .color(base.opacity(0.5)))
        }
        tile(&g, CGRect(x: c.x - 28, y: c.y - 62 - 6 * open, width: 56, height: 56), base)
    }

    private func sweep(_ g: inout GraphicsContext, c: CGPoint, t: Double) {
        for r in stride(from: 30.0, through: 90, by: 30) {
            g.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(base.opacity(0.22)), lineWidth: 1)
        }
        let a = t * 1.4
        var wedge = Path()
        wedge.move(to: c)
        wedge.addArc(center: c, radius: 90, startAngle: .radians(a - 0.7), endAngle: .radians(a), clockwise: false)
        wedge.closeSubpath()
        g.fill(wedge, with: .conicGradient(Gradient(colors: [base.opacity(0), base.opacity(0.55)]), center: c, angle: .radians(a - 0.7)))
        for i in 0..<6 {
            let pa = Double(i) * 1.7 + 0.4, pr = 35 + Double(i * 37 % 50)
            let since = (a - pa).truncatingRemainder(dividingBy: 2 * .pi)
            let lit = since > 0 ? max(0, 1 - since / 2.5) : 0
            let p = CGPoint(x: c.x + cos(pa) * pr, y: c.y + sin(pa) * pr)
            g.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(accent.rotated(0.05).color.opacity(0.25 + 0.75 * lit)))
        }
    }
}

// MARK: - Reveal

/// Shows a module's scanning scene while it works and its results only once they exist. The
/// hand-over waits a short beat so the scene can finish, then the results build in from the top.
struct ScanStage<Scene: View, Results: View>: View {
    var scanning: Bool
    @ViewBuilder var scene: () -> Scene
    @ViewBuilder var results: () -> Results
    @State private var showScene: Bool
    @State private var reveal: CGFloat = 1

    init(scanning: Bool, @ViewBuilder scene: @escaping () -> Scene, @ViewBuilder results: @escaping () -> Results) {
        self.scanning = scanning
        self.scene = scene
        self.results = results
        _showScene = State(initialValue: scanning)
    }

    var body: some View {
        ZStack {
            if showScene {
                scene()
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 0.92))))
            } else {
                results()
                    .mask {
                        // A soft edge that sweeps down the page as the results build in.
                        GeometryReader { geo in
                            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.82),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: geo.size.height * (reveal * 1.25) + 1)
                        }
                    }
                    .transition(.opacity)
            }
        }
        .onChange(of: scanning) { _, now in
            if now {
                withAnimation(Motion.settle) { showScene = true }
            } else {
                let still = AppSettings.reduceMotion
                Task { @MainActor in
                    if !still { try? await Task.sleep(for: .milliseconds(260)) }
                    reveal = still ? 1 : 0
                    withAnimation(still ? .easeOut(duration: 0.2) : Motion.morph) { showScene = false }
                    withAnimation(still ? nil : .easeOut(duration: 0.75)) { reveal = 1 }
                }
            }
        }
    }
}
