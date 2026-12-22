import SwiftUI

// MARK: Flow sheet

/// The three steps of any action that changes something: what will happen, it happening, what
/// happened. One sheet morphs through all three, so the list the user agreed to stays in view.
public enum FlowStage: Sendable, Hashable, CaseIterable {
    case confirm, working, done
}

extension EnvironmentValues {
    /// Told whenever a flow sheet changes stage, so the app's backdrop can react to actions
    /// (running, finished) the same way in every module.
    @Entry public var flowStageObserver: FlowStageObserver? = nil
}

extension EnvironmentValues {
    /// Set when a flow runs on the window itself, not in a sheet: while it works and when it is
    /// done, the flow takes the module's place on the live backdrop, so the window is never
    /// dimmed or covered while something is happening. Only the confirmation stays a sheet.
    @Entry public var flowOnStage: Bool = false
    /// The height the flow has on the window, so its list can use what the header leaves.
    @Entry public var flowStageHeight: CGFloat = 700
    /// Told where the stage badge sits (window coordinates), so the backdrop can gather on it.
    @Entry public var flowBadgeReporter: FlowBadgeReporter? = nil
}

/// Receives the frame of a staged flow's badge (see `flowBadgeReporter`).
@MainActor public final class FlowBadgeReporter {
    let report: (CGRect) -> Void
    public init(_ report: @escaping (CGRect) -> Void) { self.report = report }
}

/// Receives a flow sheet's stage changes (see `flowStageObserver`).
@MainActor public final class FlowStageObserver {
    let report: (FlowStage) -> Void
    public init(_ report: @escaping (FlowStage) -> Void) { self.report = report }
}

/// The state of one line in a flow sheet.
public enum FlowRowState: Sendable, Hashable {
    /// Listed, nothing has happened yet.
    case listed
    /// Waiting its turn while others run.
    case waiting
    case working
    case done
    /// Done in part, or left alone on purpose.
    case partly
    case failed
}

/// Text colours for sheets. The system's secondary label sits near 4:1 on a light window; these
/// keep detail text above 4.5:1 on the sheet backdrop in light and dark.
public enum FlowText {
    public static let detail = Palette.secondaryText
    public static let faint = Palette.tertiaryText
}

/// A sheet on the app's backdrop: an accent glow under a legibility scrim, a stage badge, a title,
/// one rolling total, a grouped summary in a card, a note on where things go, and the buttons.
public struct FlowSheet<Rows: View, Note: View, Leading: View, Trailing: View>: View {
    var stage: FlowStage
    @Environment(\.flowStageObserver) private var observer
    @Environment(\.flowOnStage) private var onStage
    @Environment(\.flowStageHeight) private var stageHeight
    @Environment(\.flowBadgeReporter) private var badgeReporter
    var accent: AccentHue
    var symbol: String
    var title: String
    var subtitle: String
    var total: Int64
    var totalCaption: String
    var progress: Double?
    /// A short line in the app's voice over the done total ("Lighter already."). When set, it
    /// takes the title's place on the done stage, since the caption already says what happened.
    var cheer: String?
    @ViewBuilder var rows: () -> Rows
    @ViewBuilder var note: () -> Note
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    /// The height of the list and its notes, so the sheet is as tall as what it shows (up to `listCap`).
    @State private var listHeight: CGFloat = Self.listCap
    /// The tallest the list gets before it scrolls: the sheet then stays at most about 600 pt.
    static var listCap: CGFloat { 400 }

    public init(stage: FlowStage, accent: AccentHue, symbol: String, title: String, subtitle: String,
                total: Int64, totalCaption: String, progress: Double? = nil, cheer: String? = nil,
                @ViewBuilder rows: @escaping () -> Rows, @ViewBuilder note: @escaping () -> Note,
                @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.stage = stage
        self.accent = accent
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.total = total
        self.totalCaption = totalCaption
        self.progress = progress
        self.cheer = cheer
        self.rows = rows
        self.note = note
        self.leading = leading
        self.trailing = trailing
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            if onStage {
                stageHero
            } else if stage == .done {
                doneHeader.transition(.blurReplace)
            } else {
                header.transition(.blurReplace)
            }
            // The notes scroll with the list, so a long list, several notes or a short window
            // never ask the sheet for more height than it has (AppKit stops the app when a
            // sheet's content cannot fit).
            ScrollView {
                VStack(spacing: Spacing.m) {
                    VStack(spacing: 0) { rows() }
                        .padding(Spacing.xs)
                        .surface(.card)
                    note()
                }
                .padding(.bottom, Spacing.xs)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollEdge(.soft, for: .bottom)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(listHeight, 60), listLimit))
            HStack(spacing: Spacing.m) {
                leading()
                Spacer(minLength: Spacing.s)
                trailing()
            }
        }
        .padding(Spacing.xl)
        .frame(width: onStage ? nil : 640)
        .frame(maxWidth: onStage ? 720 : nil)
        .fixedSize(horizontal: false, vertical: true)
        .background { if !onStage { FlowBackdrop(accent: accent, stage: stage) } }
        .moduleAccent(accent)
        .tint(accent.color)
        .animation(Motion.morph, value: stage)
        .onChange(of: stage, initial: true) { _, new in observer?.report(new) }
    }

    /// In a sheet the list stops at `listCap`; on the window it takes what the header and the
    /// buttons leave.
    private var listLimit: CGFloat {
        onStage ? max(140, stageHeight - 362 - flowerSize) : Self.listCap
    }

    /// The flower gives way before the list does on a small window.
    private var flowerSize: CGFloat { min(200, max(110, stageHeight * 0.24)) }

    /// On the window, working and done share one centred header, so the flower, the rolling
    /// total and the line under it stay in place while the work turns into its result.
    private var stageHero: some View {
        VStack(spacing: Spacing.xs) {
            // The magnolia lets go of petals while things go, and opens fully on the result.
            Magnolia(open: stage == .done ? 1 : 0.62, size: flowerSize, accent: accent,
                     mood: stage == .working ? .shedding : .resting, burst: stage == .done ? 1 : 0)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { badgeReporter?.report($0) }
                .padding(.bottom, Spacing.s)
            Text(stage == .done ? (cheer ?? title) : title)
                .font(stage == .done && cheer != nil ? .system(size: 16) : .system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(stage == .done && cheer != nil ? AnyShapeStyle(FlowText.detail) : AnyShapeStyle(.primary))
                .contentTransition(.interpolate)
            FlowCounter(bytes: total, countsUp: stage == .done, size: 66)
            Text(totalCaption)
                .font(.system(size: 15, weight: .semibold))
                .contentTransition(.interpolate)
            if let progress, stage == .working {
                FlowProgressBar(value: progress, accent: accent)
                    .frame(width: 280)
                    .padding(.vertical, Spacing.xs)
                    .transition(.opacity)
            }
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(FlowText.detail)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.interpolate)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// The done stage leads with the result: the tick, a short line, the big total and what it
    /// means, centred over the summary.
    private var doneHeader: some View {
        VStack(spacing: Spacing.xs) {
            FlowBadge(stage: stage, accent: accent, symbol: symbol, size: 60)
                .padding(.bottom, Spacing.xs)
            Text(cheer ?? title)
                .font(cheer == nil ? .system(size: 17, weight: .bold, design: .rounded) : .system(size: 15))
                .foregroundStyle(cheer == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(FlowText.detail))
            FlowCounter(bytes: total, countsUp: true, size: 60)
            Text(totalCaption)
                .font(.system(size: 15, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(FlowText.detail)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Spacing.l) {
            FlowBadge(stage: stage, accent: accent, symbol: symbol)
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .contentTransition(.interpolate)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(FlowText.detail)
                    .contentTransition(.interpolate)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.m)
            VStack(alignment: .trailing, spacing: Spacing.xxs) {
                FlowCounter(bytes: total, countsUp: stage == .done)
                Text(totalCaption)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowText.detail)
                    .contentTransition(.interpolate)
                if let progress, stage == .working {
                    FlowProgressBar(value: progress, accent: accent)
                        .frame(width: 150)
                        .transition(.opacity)
                }
            }
            .fixedSize()
        }
    }
}

/// The badge at the top left: the action's symbol, a turning ring while it runs, a tick when done.
public struct FlowBadge: View {
    var stage: FlowStage
    var accent: AccentHue
    var symbol: String
    var size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(stage: FlowStage, accent: AccentHue, symbol: String, size: CGFloat = 56) {
        self.stage = stage
        self.accent = accent
        self.symbol = symbol
        self.size = size
    }

    public var body: some View {
        let hue = stage == .done ? AccentHue.success : accent
        ZStack {
            Circle()
                .fill(hue.color.opacity(colorScheme == .dark ? 0.22 : 0.18))
            Circle()
                .strokeBorder(hue.color.opacity(0.45), lineWidth: 1)
            if stage == .working {
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(hue.color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .padding(1.5)
                    .rotationEffect(.degrees(reduceMotion ? 0 : 360))
                    .animation(reduceMotion ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false), value: stage)
                    .transition(.opacity)
            }
            Image(systemName: stage == .done ? "checkmark" : symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? hue.color : hue.deep)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: stage == .done)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A size that rolls to each new value, and counts up from zero when `countsUp` turns on.
public struct FlowCounter: View {
    var bytes: Int64
    var countsUp: Bool
    var size: CGFloat
    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(bytes: Int64, countsUp: Bool, size: CGFloat = 38) {
        self.bytes = bytes
        self.countsUp = countsUp
        self.size = size
    }

    public var body: some View {
        let parts = Formats.sizeParts(Int64(shown))
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            Text(parts.value)
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText(value: shown))
            Text(parts.unit)
                .font(.system(size: (size * 0.42).rounded(), weight: .medium, design: .rounded))
                .foregroundStyle(FlowText.detail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Formats.size(bytes))
        .onAppear { shown = Double(bytes) }
        .onChange(of: bytes) { _, new in
            withAnimation(Motion.count) { shown = Double(new) }
        }
        .task(id: countsUp) {
            guard countsUp, !reduceMotion, bytes > 0 else { shown = Double(bytes); return }
            let target = Double(bytes)
            shown = 0
            for step in 1...32 {
                try? await Task.sleep(for: .milliseconds(34))
                let t = Double(step) / 32
                withAnimation(.linear(duration: 0.034)) { shown = target * (1 - pow(1 - t, 3)) }
            }
        }
    }
}

/// One line of a flow sheet's summary: an icon, a title, a detail, the state and the size in a
/// fixed right-hand column, so sizes line up from row to row.
public struct FlowRow<Icon: View>: View {
    var title: String
    var detail: String
    var bytes: Int64?
    var state: FlowRowState
    var expanded: Bool?
    var onToggle: (() -> Void)?
    @ViewBuilder var icon: () -> Icon

    public init(_ title: String, detail: String, bytes: Int64?, state: FlowRowState = .listed,
                expanded: Bool? = nil, onToggle: (() -> Void)? = nil, @ViewBuilder icon: @escaping () -> Icon) {
        self.title = title
        self.detail = detail
        self.bytes = bytes
        self.state = state
        self.expanded = expanded
        self.onToggle = onToggle
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            icon().frame(minWidth: 30, minHeight: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowText.detail)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Spacing.s)
            FlowStateMark(state: state)
            Text(bytes.map(Formats.size) ?? "")
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(state == .waiting ? FlowText.faint : .primary)
                .contentTransition(.numericText(value: Double(bytes ?? 0)))
                .frame(width: 84, alignment: .trailing)
            if let expanded {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(FlowText.faint)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 14)
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 1)
        .contentShape(.rect)
        .onTapGesture { onToggle?() }
        .opacity(state == .waiting ? 0.75 : 1)
        .animation(Motion.settle, value: state)
        .accessibilityElement(children: .combine)
    }
}

/// The small mark left of a row's size: nothing while listed, a spinner, a tick, a hand, a cross.
public struct FlowStateMark: View {
    var state: FlowRowState
    public init(state: FlowRowState) { self.state = state }

    public var body: some View {
        Group {
            switch state {
            case .listed, .waiting: Color.clear
            case .working: FlowSpinner()
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(AccentHue.success.color)
            case .partly: Image(systemName: "hand.raised.circle.fill").foregroundStyle(Palette.tier(.review))
            case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .frame(width: 18, height: 18)
        .transition(.scale.combined(with: .opacity))
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .listed: ""
        case .waiting: "Waiting"
        case .working: "Working"
        case .done: "Done"
        case .partly: "Partly done"
        case .failed: "Not done"
        }
    }
}

/// A short line on where things go and whether they can come back, in an inset well.
public struct FlowNote: View {
    var symbol: String
    var text: String
    var tint: Color?

    public init(_ text: String, symbol: String, tint: Color? = nil) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint ?? FlowText.detail)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(FlowText.detail)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 2)
        .surface(.inset)
    }
}

/// The sheet's backdrop: the window colour, a soft glow of the module hue at the top, and a scrim
/// that keeps text legible over it. The glow warms to green when the work is done.
public struct FlowBackdrop: View {
    var accent: AccentHue
    var stage: FlowStage
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(accent: AccentHue, stage: FlowStage) {
        self.accent = accent
        self.stage = stage
    }

    public var body: some View {
        let dark = colorScheme == .dark
        let hue = stage == .done ? AccentHue.success : accent
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if !reduceTransparency {
                RadialGradient(colors: [hue.color.opacity(dark ? 0.46 : 0.34), .clear],
                               center: .init(x: 0.1, y: -0.05), startRadius: 10, endRadius: 460)
                RadialGradient(colors: [accent.color.opacity(dark ? 0.24 : 0.16), .clear],
                               center: .init(x: 0.95, y: 1.05), startRadius: 10, endRadius: 400)
                // Legibility scrim: keeps the glow below the text a tint, never a colour field.
                (dark ? Color.black.opacity(0.10) : Color.white.opacity(0.28))
            }
        }
        .animation(.easeInOut(duration: 0.6), value: stage)
        .ignoresSafeArea()
    }
}

// MARK: Tick box

/// The app's checkbox: a rounded square with a clear edge on any surface, filled with the module
/// hue when ticked, a dash when only part of a group is ticked (`on == nil`).
public struct TickBox: View {
    var on: Bool?
    var label: String
    var toggle: () -> Void
    @Environment(\.moduleAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme

    public init(on: Bool?, label: String, toggle: @escaping () -> Void) {
        self.on = on
        self.label = label
        self.toggle = toggle
    }

    public var body: some View {
        let filled = on != false
        let fill = colorScheme == .dark ? accent.color : accent.deep
        Button(action: toggle) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(filled ? AnyShapeStyle(fill) : AnyShapeStyle(Color.primary.opacity(0.06)))
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(filled ? Color.clear : Color.primary.opacity(0.42), lineWidth: 1.25)
                Image(systemName: on == nil ? "minus" : "checkmark")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(colorScheme == .dark ? Color.black.opacity(0.85) : .white)
                    .opacity(filled ? 1 : 0)
                    .scaleEffect(filled ? 1 : 0.5)
            }
            .frame(width: 17, height: 17)
            .contentShape(.rect)
            .animation(Motion.pop, value: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(on == true ? "Ticked" : on == nil ? "Partly ticked" : "Not ticked")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A thin bar in the module hue, so progress reads the same in an inactive window.
public struct FlowProgressBar: View {
    var value: Double
    var accent: AccentHue
    @Environment(\.colorScheme) private var colorScheme

    public init(value: Double, accent: AccentHue) {
        self.value = value
        self.accent = accent
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(colorScheme == .dark ? accent.color : accent.deep)
                    .frame(width: max(6, geo.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 5)
        .animation(Motion.settle, value: value)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((min(1, max(0, value)) * 100).rounded())) percent")
    }
}

/// A small turning arc in the module hue (system spinners turn grey in an inactive window).
public struct FlowSpinner: View {
    @Environment(\.moduleAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    public init() {}

    public var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.14), lineWidth: 2)
            Circle()
                .trim(from: 0, to: 0.3)
                .stroke(accent.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(turning ? 360 : 0))
        }
        .padding(1.5)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turning = true }
        }
    }
}
