import AppKit
import DesignSystem
import SwiftUI

/// The one living background behind the whole window: the colour ground and the particle field.
/// Screens do not draw their own backdrop any more; they report their hue and what they are
/// doing, and the window's background follows.
@MainActor @Observable
final class Ambience {
    private(set) var accent: AccentHue = .brand
    /// What the screen in front reports.
    private(set) var state: BackdropState = .idle
    /// What the gradient backdrop shows: an action in hand counts as work, a finished one as
    /// done, whatever the screen behind it reports meanwhile.
    var backdrop: BackdropState {
        switch moment {
        case .acting, .gather: .scanning
        case .settled: .done
        default: state
        }
    }
    /// What the screens' own state asks for.
    private var base: ParticleMode = .idle
    /// A short override: Start just pressed, or an action running or finished.
    private var moment: ParticleMode?
    private var momentToken = 0
    /// What the backdrop shows: the moment if there is one, else the screen's state.
    var particles: ParticleMode { moment ?? base }
    private(set) var sparks: [Date] = []
    /// Where scanning particles stream to, in window coordinates.
    var focus: CGPoint?
    private var reporter: String?

    func report(_ id: String, accent: AccentHue, state: BackdropState, calm: Bool = false) {
        var state = state
        #if DEBUG
        // Measuring helper: --effects-state=scanning holds every screen in that state.
        if let forced = AppSettings.args.first(where: { $0.hasPrefix("--effects-state=") })?.split(separator: "=").last {
            state = forced == "scanning" ? .scanning : forced == "done" ? .done : .idle
        }
        #endif
        let sameScreen = reporter == id
        let wasScanning = self.state == .scanning
        reporter = id
        withAnimation(.easeInOut(duration: 0.9)) { self.accent = accent }
        self.state = state
        let next: ParticleMode = if calm {
            .calm
        } else {
            switch state {
            case .idle: .idle
            case .scanning: .scanning
            // Bloom only when this screen's own work just finished, not when arriving on a done screen.
            case .done: sameScreen && wasScanning ? .done : .idle
            }
        }
        // A screen that looks again after an action must not bloom a second time: the action's
        // own finish already did.
        if next == .done, moment == .acting || moment == .settled { base = .idle } else if next != base { base = next }
        // A screen that starts scanning takes over from the gather moment.
        if moment == .gather, next == .scanning { moment = nil }
        if !sameScreen { focus = nil }
    }

    /// Start was pressed: energy gathers toward the start control until the scan takes over.
    func gather() { setMoment(.gather, for: 1.6) }

    /// An action on the results began, or ended. Every module's action sheet reports here, so
    /// the backdrop reacts the same way everywhere.
    func action(running: Bool) {
        if running { setMoment(.acting, for: nil) } else if moment == .acting { setMoment(.settled, for: 6) }
    }

    private func setMoment(_ mode: ParticleMode, for seconds: Double?) {
        momentToken += 1
        let token = momentToken
        moment = mode
        guard let seconds else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard self.momentToken == token else { return }
            // The bloom has faded by now; whatever the screen did meanwhile, carry on at rest.
            if self.base == .done { self.base = .idle }
            self.moment = nil
        }
    }

    /// The flow on the window was closed: back to the screen's own state.
    func actionClosed() {
        guard moment == .acting || moment == .settled else { return }
        momentToken += 1
        if base == .done { base = .idle }
        moment = nil
    }

    /// Something was found or removed: a brief spark near the control.
    func spark() {
        let now = Date()
        sparks = sparks.filter { now.timeIntervalSince($0) < 1 } + [now]
    }
}

/// Whether the main window can be seen at all. Animation pauses when it cannot.
@MainActor @Observable
final class WindowPresence {
    static let shared = WindowPresence()
    private(set) var visible = true
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                          NSWindow.didDeminiaturizeNotification, NSApplication.didHideNotification,
                                          NSApplication.didUnhideNotification, NSWindow.willCloseNotification,
                                          NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification,
                                          NSApplication.didBecomeActiveNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                // Closing windows still count until the run loop turns.
                DispatchQueue.main.async { MainActor.assumeIsolated { WindowPresence.shared.refresh() } }
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WindowPresence.shared.refresh() }
        })
        // A missed notification must never leave the backdrop frozen: check again now and then.
        let timer = Timer(timeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { WindowPresence.shared.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }

    func refresh() {
        let now = Self.mainWindowVisible
        if now != visible { visible = now }
    }

    /// The main window is on screen and not hidden, minimised or fully covered.
    static var mainWindowVisible: Bool {
        #if DEBUG
        // Measuring helper: keep effects running when the window is on another Space.
        if AppSettings.args.contains("--effects-ignore-visibility") { return true }
        #endif
        guard !NSApp.isHidden else { return false }
        return NSApp.windows.contains { w in
            w.identifier?.rawValue == "main" && w.isVisible && !w.isMiniaturized
                && w.occlusionState.contains(.visible)
        }
    }
}

/// The window background. Placed once, behind everything.
struct AmbientBackground: View {
    @Environment(Ambience.self) private var ambience
    @Environment(AppModel.self) private var model
    @AppStorage(Prefs.backgroundEffects) private var effects = ParticleDensity.full.rawValue
    @AppStorage(Prefs.generalEffect) private var generalEffect = GeneralEffect.automatic.rawValue
    @AppStorage(Prefs.devEffect) private var devEffect = DevEffect.automatic.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var presence = WindowPresence.shared

    /// Changes when the drawn style changes, so the switch crossfades.
    private var styleKey: String {
        model.mode == .dev ? (DevEffect(rawValue: devEffect) ?? .automatic).resolved(for: model.selection).rawValue
            : (GeneralEffect(rawValue: generalEffect) ?? .automatic).resolved(for: model.selection).rawValue
    }

    var body: some View {
        let density = ParticleDensity(rawValue: effects) ?? .full
        let paused = !presence.visible
        ZStack {
            if model.mode == .dev {
                DevBackdrop(accent: ambience.accent, state: ambience.backdrop, lifted: false,
                            paused: paused)
                    .transition(.opacity)
                switch (DevEffect(rawValue: devEffect) ?? .automatic).resolved(for: model.selection) {
                case .automatic: EmptyView()
                case .flow:
                    FlowField(mode: ambience.particles, density: density, focus: ambience.focus,
                              dimLeading: model.sidebarWidth, masks: model.backdropMasks, paused: paused)
                        .transition(.opacity)
                case .rain:
                    ParticleField(mode: ambience.particles, accent: ambience.accent, density: density, style: .rain,
                                  focus: ambience.focus, sparks: ambience.sparks, paused: paused)
                        .transition(.opacity)
                case .grid:
                    EmptyView()
                }
            } else {
                let style = (GeneralEffect(rawValue: generalEffect) ?? .automatic).resolved(for: model.selection).particles
                // Colour ground and particles in one pass on the effects thread. With Reduce
                // Transparency the ground is a plain gradient under the particles instead.
                if reduceTransparency { FluidBackdrop(accent: ambience.accent, state: ambience.backdrop, paused: true) }
                ParticleField(mode: ambience.particles, accent: ambience.accent, density: density,
                              style: style, focus: ambience.focus, sparks: ambience.sparks, paused: paused,
                              ground: reduceTransparency ? nil : ambience.backdrop)
                    .id(style)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.8), value: model.mode)
        .animation(.easeInOut(duration: 0.9), value: styleKey)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task {
            // The window may not exist yet when presence is first read.
            try? await Task.sleep(for: .milliseconds(300))
            presence.refresh()
        }
    }
}

extension View {
    /// Tells the window background which hue and state this screen stands for.
    func ambience(_ id: String, accent: AccentHue, state: BackdropState, calm: Bool = false) -> some View {
        modifier(AmbienceReporter(id: id, accent: accent, state: state, calm: calm))
    }

    /// Marks this view as the point scanning particles stream toward.
    func ambienceFocus() -> some View { modifier(AmbienceFocus()) }

}

private struct AmbienceReporter: ViewModifier {
    @Environment(Ambience.self) private var ambience
    var id: String
    var accent: AccentHue
    var state: BackdropState
    var calm: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { ambience.report(id, accent: accent, state: state, calm: calm) }
            .onChange(of: state) { ambience.report(id, accent: accent, state: state, calm: calm) }
            .onChange(of: calm) { ambience.report(id, accent: accent, state: state, calm: calm) }
    }
}

private struct AmbienceFocus: ViewModifier {
    @Environment(Ambience.self) private var ambience

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGPoint.self) { proxy in
            let f = proxy.frame(in: .global)
            return CGPoint(x: f.midX, y: f.midY)
        } action: { ambience.focus = $0 }
    }
}
