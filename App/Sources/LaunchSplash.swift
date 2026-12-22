import DesignSystem
import SwiftUI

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

    private let bloomSize: CGFloat = 300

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

                Magnolia(open: stage >= .bloom ? 1 : 0, size: bloomSize, responds: false)
                    .scaleEffect(settled ? (logo.width * 0.8) / bloomSize : stage >= .bloom ? 1 : 0.8)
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
