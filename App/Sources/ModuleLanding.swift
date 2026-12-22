import DesignSystem
import SwiftUI

// MARK: - Landing copy

/// What each module says on its landing screen: one line on what it does and the button that
/// starts it. Minimal on purpose; details live in each module's info button.
struct LandingCopy {
    var summary: String
    var action: String
    var actionSymbol: String
}

extension AppModule {
    var landing: LandingCopy {
        switch self {
        case .smartScan:
            .init(summary: "Finds what rebuilds itself and clears it.", action: "Look for Space", actionSymbol: "sparkle.magnifyingglass")
        case .developerAI:
            .init(summary: "Build files, package caches and AI app data you can rebuild.",
                  action: "Scan Caches", actionSymbol: "hammer")
        case .spaceMap:
            .init(summary: "See what fills your disk, folder by folder.",
                  action: "Map My Disk", actionSymbol: "chart.pie")
        case .oldLargeFiles:
            .init(summary: "Big files you have not opened in half a year, largest first.",
                  action: "Find Large Files", actionSymbol: "doc.badge.clock")
        case .duplicates:
            .init(summary: "Identical files and look-alike photos, side by side.",
                  action: "Find Duplicates", actionSymbol: "square.on.square")
        case .uninstaller:
            .init(summary: "Your apps with everything they keep, and what removed apps left behind.",
                  action: "List My Apps", actionSymbol: "xmark.app")
        case .updater:
            .init(summary: "Every app with a newer version, updated in one click.",
                  action: "Check for Updates", actionSymbol: "arrow.triangle.2.circlepath")
        case .performance:
            .init(summary: "What uses your Mac's memory and processor right now.",
                  action: "Show Performance", actionSymbol: "gauge.with.dots.needle.67percent")
        case .memory:
            .init(summary: "What holds your memory right now, and the honest ways to free it.",
                  action: "Check Memory", actionSymbol: "memorychip")
        case .smartDevClean:
            .init(summary: "Every Dev module at once, in one plan.",
                  action: "Scan Everything", actionSymbol: "wand.and.sparkles")
        case .projects:
            .init(summary: "Your code projects and the build files they can rebuild.",
                  action: "Find Projects", actionSymbol: "folder.badge.gearshape")
        case .worktrees:
            .init(summary: "Git worktrees that agents and tools left around.",
                  action: "Find Worktrees", actionSymbol: "arrow.triangle.branch")
        case .simulators:
            .init(summary: "iOS simulators, runtimes and their caches.",
                  action: "Check Simulators", actionSymbol: "iphone.gen3")
        case .devProcesses:
            .init(summary: "Dev servers, watchers and tools still running.",
                  action: "Show Processes", actionSymbol: "terminal")
        case .models:
            .init(summary: "Local AI models and the copies they share.",
                  action: "Find Models", actionSymbol: "brain")
        case .whatGrew:
            .init(summary: "What took space since last time.",
                  action: "Compare", actionSymbol: "chart.line.uptrend.xyaxis")
        }
    }
}

// MARK: - Gate

/// Shows a module's landing screen until the user starts it, then the module itself, which
/// begins its work only then. A module with results from this session, or one that `starts` by
/// itself because looking costs nothing, opens straight away.
struct ModuleGate<Content: View>: View {
    @Environment(AppModel.self) private var model
    let module: AppModule
    var hasResults: Bool
    var starts = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let open = hasResults || starts || model.started.contains(module)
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

/// One module's front page: a magnolia bud in the module's colour, its name, one line and one
/// button. Pressing the button opens the flower and hands over to the module.
struct ModuleLanding: View {
    @Environment(AppModel.self) private var model
    @Environment(Ambience.self) private var ambience
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let module: AppModule
    @State private var launching = false
    @State private var appeared = false

    var body: some View {
        let copy = module.landing
        let accent = module.accent
        VStack(spacing: Spacing.xl) {
            Spacer(minLength: 0)
            Magnolia(open: launching ? 1 : appeared ? 0.34 : 0.08, size: 260, accent: accent,
                     mood: launching ? .searching : .resting, burst: launching ? 1 : 0)
                .ambienceFocus()
            VStack(spacing: Spacing.s) {
                Text(module.title)
                    .font(Typography.heroTitle)
                Text(copy.summary)
                    .font(Typography.heroSubtitle)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            .backdropMask()
            HeroButton(launching ? "Starting" : copy.action, symbol: copy.actionSymbol, accent: accent) { start() }
                .disabled(launching)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Layout.page)
        .padding(.bottom, Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(appeared ? 1 : 0)
        .moduleAccent(accent)
        .ambience(module.rawValue, accent: accent, state: launching ? .scanning : .idle)
        .onAppear {
            if reduceMotion { appeared = true } else { withAnimation(Motion.settle) { appeared = true } }
        }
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
            try? await Task.sleep(for: .milliseconds(620))
            model.started.insert(module)
        }
    }
}
