import DesignSystem
import SwiftUI

/// Which flow has the window: a Smart Scan clean, a module's action, or Free Up Memory.
enum StagedFlow: Equatable {
    case clean, action, memory, care
}

/// Puts a running or finished flow on the window in the module's place. The confirmation is
/// still a sheet, but the moment something starts the sheet goes and the work happens here, on
/// the live backdrop: the backdrop streams toward the badge while items go, each finished item
/// sparks, and the result blooms out of it. The result stays as the module's summary screen
/// (what went, how much space came back, what was left alone and why) until Done.
struct FlowStageHost: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(Ambience.self) private var ambience
    @Environment(CleanStore.self) private var clean
    @Environment(ActionStore.self) private var actions
    @Environment(FreeMemoryStore.self) private var freeMemory
    @Environment(CareStore.self) private var care
    @State private var height: CGFloat = 700

    private var staged: StagedFlow? {
        if care.onStage { return .care }
        if clean.isPresented, clean.phase != .confirming { return .clean }
        if actions.onStage { return .action }
        if freeMemory.onStage { return .memory }
        return nil
    }

    /// Counts finished items, so each one can spark.
    private var finished: Int {
        switch staged {
        case .clean: clean.doneCount
        case .action: actions.outcomes.count
        case .care: care.rowState.values.filter { $0 == .done }.count
        case .memory, nil: 0
        }
    }

    func body(content: Content) -> some View {
        let staged = staged
        content
            .opacity(staged == nil ? 1 : 0)
            .allowsHitTesting(staged == nil)
            .accessibilityHidden(staged != nil)
            .overlay {
                if let staged {
                    page(staged)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                        .environment(\.flowOnStage, true)
                        .environment(\.flowStageHeight, height)
                        .environment(\.flowBadgeReporter, FlowBadgeReporter { [ambience] frame in
                            ambience.focus = CGPoint(x: frame.midX, y: frame.midY)
                        })
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .animation(Motion.morph, value: staged)
            .onChange(of: finished) { old, new in if new > old { ambience.spark() } }
            .onChange(of: staged) { _, new in if new == nil { ambience.actionClosed() } }
            // Going to another module leaves a finished result behind; running work stays in view.
            .onChange(of: model.selection) { closeFinished() }
    }

    @ViewBuilder private func page(_ flow: StagedFlow) -> some View {
        switch flow {
        case .clean: CleanSheet(accent: (model.selection ?? .smartScan).accent)
        case .action: if let plan = actions.plan { ActionSheet(plan: plan) }
        case .memory: FreeMemorySheet()
        case .care: CareSheet()
        }
    }

    private func closeFinished() {
        if clean.isPresented, clean.phase == .finished { clean.close() }
        if actions.onStage, actions.stage == .done { actions.close() }
        if freeMemory.onStage, freeMemory.phase == .finished { freeMemory.close() }
        if care.phase == .finished { care.close(); clean.close() }
    }
}

extension View {
    /// Shows a running or finished flow on the window in this view's place.
    func flowStageHost() -> some View { modifier(FlowStageHost()) }
}
