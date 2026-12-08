import DesignSystem
import SwiftUI

// MARK: - Landing copy

/// What each module says on its landing screen: one line on what it does, three short points,
/// and the button that starts it. Minimal on purpose; details live in each module's info button.
struct LandingCopy {
    var summary: String
    var points: [(symbol: String, text: String)]
    var action: String
    var actionSymbol: String
}

extension AppModule {
    var landing: LandingCopy {
        switch self {
        case .smartScan:
            .init(summary: "Clean up, free memory, tune up and update, in one run.",
                  points: [("trash.circle", "Junk that is safe to clean"),
                           ("memorychip", "Memory, upkeep and app updates"),
                           ("hand.raised", "You see every step before it runs")],
                  action: "Scan My Mac", actionSymbol: "sparkle.magnifyingglass")
        case .systemJunk:
            .init(summary: "App caches, logs and leftovers that rebuild on their own.",
                  points: [("archivebox", "Caches and logs of every app"),
                           ("xmark.bin", "Leftovers of apps you removed"),
                           ("checkmark.shield", "Only what rebuilds is ticked")],
                  action: "Scan System Junk", actionSymbol: "cube")
        case .developerAI:
            .init(summary: "Build files, package caches and AI app data you can rebuild.",
                  points: [("shippingbox", "npm, pip, Cargo, Gradle and more"),
                           ("hammer", "Xcode DerivedData and archives"),
                           ("lock.shield", "Projects and history stay")],
                  action: "Scan Caches", actionSymbol: "hammer")
        case .spaceMap:
            .init(summary: "See what fills your disk, folder by folder.",
                  points: [("chart.pie", "A map of your home folder by size"),
                           ("hand.tap", "Click any ring to go deeper"),
                           ("checkmark.shield", "Every item marked safe or not")],
                  action: "Map My Disk", actionSymbol: "chart.pie")
        case .oldLargeFiles:
            .init(summary: "Big files you have not opened in half a year, largest first.",
                  points: [("calendar.badge.clock", "100 MB+, unopened 6 months"),
                           ("eye", "Quick Look before you decide"),
                           ("hand.raised", "Never ticked for you")],
                  action: "Find Large Files", actionSymbol: "doc.badge.clock")
        case .duplicates:
            .init(summary: "Identical files and look-alike photos, side by side.",
                  points: [("square.on.square", "Exact copies, checked byte for byte"),
                           ("photo.on.rectangle", "Similar photos, best one suggested"),
                           ("hand.raised", "You choose what goes")],
                  action: "Find Duplicates", actionSymbol: "square.on.square")
        case .uninstaller:
            .init(summary: "Your apps with everything they keep, and what removed apps left behind.",
                  points: [("app.badge", "Each app's size, support files included"),
                           ("archivebox", "Leftovers of apps already gone"),
                           ("lock.shield", "System apps stay untouched")],
                  action: "List My Apps", actionSymbol: "xmark.app")
        case .updater:
            .init(summary: "Every app with a newer version, updated in one click.",
                  points: [("arrow.down.circle", "One click per app, or Update All"),
                           ("checkmark.shield", "Each download's signature checked first"),
                           ("arrow.uturn.backward", "The old version kept in the Trash")],
                  action: "Check for Updates", actionSymbol: "arrow.triangle.2.circlepath")
        case .performance:
            .init(summary: "What uses your Mac's memory and processor right now.",
                  points: [("gauge.with.dots.needle.67percent", "Live CPU, memory and pressure"),
                           ("memorychip", "Free Up Memory in one step"),
                           ("power", "Login items and background tasks")],
                  action: "Show Performance", actionSymbol: "gauge.with.dots.needle.67percent")
        case .memory:
            .init(summary: "What holds your memory right now, and the honest ways to free it.",
                  points: [("chart.bar.fill", "Pressure, and where every gigabyte goes"),
                           ("app.badge", "Each app's share, with Quit"),
                           ("memorychip", "Free Up Memory in one step")],
                  action: "Check Memory", actionSymbol: "memorychip")
        case .smartDevClean:
            .init(summary: "Every Dev module at once, in one plan.",
                  points: [("hammer", "Caches, toolchains and build folders"),
                           ("iphone.gen3", "Simulators, processes and models"),
                           ("lock.shield", "Unpushed work never appears")],
                  action: "Scan Everything", actionSymbol: "wand.and.sparkles")
        case .projects:
            .init(summary: "Your code projects and the build files they can rebuild.",
                  points: [("folder.badge.gearshape", "Size, branch and last change of each"),
                           ("arrow.clockwise", "Rebuildable folders such as node_modules"),
                           ("lock.shield", "Uncommitted or unpushed work is protected")],
                  action: "Find Projects", actionSymbol: "folder.badge.gearshape")
        case .worktrees:
            .init(summary: "Git worktrees that agents and tools left around.",
                  points: [("arrow.triangle.branch", "Merged, idle or still in use"),
                           ("internaldrive", "How much each one holds"),
                           ("lock.shield", "Unpushed work is never offered")],
                  action: "Find Worktrees", actionSymbol: "arrow.triangle.branch")
        case .simulators:
            .init(summary: "iOS simulators, runtimes and their caches.",
                  points: [("iphone.gen3", "Each device and its size"),
                           ("square.stack.3d.up", "Runtimes you no longer use"),
                           ("power", "Booted ones are left alone")],
                  action: "Check Simulators", actionSymbol: "iphone.gen3")
        case .devProcesses:
            .init(summary: "Dev servers, watchers and tools still running.",
                  points: [("terminal", "What each process is and its port"),
                           ("memorychip", "Memory and processor it uses"),
                           ("hand.raised", "Quit only what you choose")],
                  action: "Show Processes", actionSymbol: "terminal")
        case .models:
            .init(summary: "Local AI models and the copies they share.",
                  points: [("brain", "Ollama, LM Studio, Hugging Face and more"),
                           ("square.on.square", "The same model stored twice"),
                           ("clock", "When each was last used")],
                  action: "Find Models", actionSymbol: "brain")
        case .whatGrew:
            .init(summary: "What took space since last time.",
                  points: [("chart.line.uptrend.xyaxis", "Growth between two checks"),
                           ("folder", "The folders that grew most"),
                           ("calendar", "A quiet record, kept on this Mac")],
                  action: "Compare", actionSymbol: "chart.line.uptrend.xyaxis")
        }
    }
}

// MARK: - Gate

/// Shows a module's landing screen until the user starts it, then the module itself, which
/// begins its work only then. Modules with results from this session open straight on them.
struct ModuleGate<Content: View>: View {
    @Environment(AppModel.self) private var model
    let module: AppModule
    var hasResults: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        let open = hasResults || model.started.contains(module)
        ZStack {
            if open {
                content()
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.985)), removal: .opacity))
            } else {
                ModuleLanding(module: module)
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 1.03))))
            }
        }
        .animation(AppSettings.reduceMotion ? .easeInOut(duration: 0.2) : Motion.morph, value: open)
    }
}

// MARK: - Landing

/// One module's front page: its emblem in a glow, its name, one line, three points, one button.
/// Pressing the button sends a ripple out from the emblem, turns the button into a progress
/// capsule, and hands over to the module.
struct ModuleLanding: View {
    @Environment(AppModel.self) private var model
    @Environment(Ambience.self) private var ambience
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let module: AppModule
    @State private var launching = false
    @State private var appeared = false
    @Namespace private var glass

    var body: some View {
        let copy = module.landing
        let accent = module.accent
        VStack(spacing: Spacing.xl) {
            Spacer(minLength: 0)
            emblem(accent)
            VStack(spacing: Spacing.s) {
                Text(module.title)
                    .font(Typography.heroTitle)
                Text(copy.summary)
                    .font(Typography.heroSubtitle)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
            .backdropMask()
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 8)
            if !copy.points.isEmpty {
                HStack(alignment: .top, spacing: Spacing.m) {
                    ForEach(Array(copy.points.enumerated()), id: \.offset) { i, p in
                        VStack(spacing: Spacing.s) {
                            SymbolBadge(symbol: p.symbol, accent: accent, size: 30)
                            Text(p.text)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.secondaryText)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(Spacing.m)
                        .frame(width: 176)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .surface(.card)
                        .opacity(appeared ? 1 : 0)
                        .offset(y: appeared ? 0 : 12)
                        .animation(reduceMotion ? nil : Motion.settle.delay(0.08 + Double(i) * Motion.stagger), value: appeared)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            startButton(copy, accent)
                .opacity(appeared ? 1 : 0)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Layout.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .moduleAccent(accent)
        .ambience(module.rawValue, accent: accent, state: launching ? .scanning : .idle)
        .onAppear {
            if reduceMotion { appeared = true } else { withAnimation(Motion.settle) { appeared = true } }
        }
    }

    private func emblem(_ accent: AccentHue) -> some View {
        let dark = colorScheme == .dark
        return ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.color.opacity(dark ? 0.42 : 0.30), accent.color.opacity(0)],
                                     center: .center, startRadius: 30, endRadius: 150))
                .frame(width: 300, height: 300)
                .scaleEffect(launching ? 1.25 : 1)
            // The ripple: three rings leave the emblem when the module starts.
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .strokeBorder(accent.color.opacity(0.55), lineWidth: 1.5)
                    .frame(width: 132, height: 132)
                    .scaleEffect(launching ? 2.4 + Double(i) * 0.5 : 0.9)
                    .opacity(launching ? 0 : (i == 0 ? 0.35 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.9).delay(Double(i) * 0.12), value: launching)
            }
            IconTile(symbol: module.symbol, accent: accent, size: 104)
                .shadow(color: accent.color.opacity(0.45), radius: launching ? 34 : 22)
                .scaleEffect(launching ? 1.08 : (appeared ? 1 : 0.86))
                .rotation3DEffect(.degrees(appeared ? 0 : 12), axis: (x: 1, y: 0, z: 0))
        }
        .frame(height: 220)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func startButton(_ copy: LandingCopy, _ accent: AccentHue) -> some View {
        GlassEffectContainer {
            if launching {
                HStack(spacing: Spacing.s) {
                    FlowSpinner().frame(width: 18, height: 18)
                    Text("Starting").font(Typography.button)
                }
                .padding(.horizontal, Spacing.xl)
                .frame(height: 48)
                .background(Capsule().fill(accent.prominent(colorScheme).opacity(0.85).gradient))
                .foregroundStyle(.white)
                .glassEffect(.regular, in: .capsule)
                .glassEffectID("start", in: glass)
            } else {
                Button {
                    start()
                } label: {
                    Label(copy.action, systemImage: copy.actionSymbol)
                        .font(Typography.button)
                        .foregroundStyle(.white)
                        .padding(.horizontal, Spacing.xl + 4)
                        .frame(height: 48)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .background(Capsule().fill(accent.prominent(colorScheme).gradient)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75)))
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("start", in: glass)
                .keyboardShortcut(.defaultAction)
            }
        }
        .ambienceFocus()
    }

    private func start() {
        guard !launching else { return }
        if reduceMotion {
            model.started.insert(module)
            return
        }
        ambience.gather()
        withAnimation(Motion.morph) { launching = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            model.started.insert(module)
        }
    }
}
