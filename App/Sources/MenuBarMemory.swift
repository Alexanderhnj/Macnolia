import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// Free Up Memory inside the menu bar panel, start to finish, without opening the window: what
/// holds memory and can stop, tick, confirm, and the measured result. The same plan and the
/// same polite stops as the sheet in Performance; apps are never ticked for the person.
struct PanelMemoryView: View {
    @Environment(FreeMemoryStore.self) private var store
    @Environment(DevStore.self) private var dev
    @State private var confirming = false
    private let accent = AppModule.performance.accent

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            header
            content
            footer
        }
        .moduleAccent(accent)
        .animation(Motion.settle, value: store.phase)
        .animation(Motion.settle, value: confirming)
    }

    private var header: some View {
        HStack(spacing: Spacing.s) {
            Button { confirming = false; store.close() } label: {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
            }
            .buttonStyle(.action(.tertiary, .small))
            .disabled(store.phase == .running)
            .help("Back to the overview")
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15, weight: .semibold, design: .rounded)).lineLimit(1)
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .planning:
            HStack(spacing: Spacing.s) {
                ProgressView().controlSize(.small)
                Text("Reading simulators, dev processes, apps and the file cache")
                    .font(.system(size: 12)).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(.card, radius: 14)
        case .ready where store.items.isEmpty:
            Label("No idle simulators, orphaned dev processes or heavy apps. Nothing here needs stopping.", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12))
                .labelStyle(TintedLabel(tint: AccentHue.success.color))
                .fixedSize(horizontal: false, vertical: true)
                .padding(Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(.card, radius: 14)
        case .ready, .running:
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(store.items) { row($0) }
                }
                .padding(.vertical, Spacing.xs)
            }
            // An explicit height: a scroll view has none of its own, and the panel sizes itself
            // to its content, so without this the list collapsed to nothing with a long list.
            .frame(height: min(CGFloat(store.items.count) * 38 + Spacing.xs * 2, 270))
            .surface(.card, radius: 14)
        case .finished:
            result
        }
    }

    private func row(_ item: MemoryReliefItem) -> some View {
        let on = store.selection.ids.contains(item.id)
        let running = store.phase == .running
        return HStack(spacing: Spacing.s) {
            if running, store.current?.id == item.id {
                ProgressView().controlSize(.small).frame(width: 20)
            } else {
                TickBox(on: on, label: "Include \(item.title)") { store.selection.toggle(item.id) }
                    .disabled(running)
                    .frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Text(on ? (item.warning ?? item.detail) : item.detail)
                    .font(.system(size: 11)).foregroundStyle(Palette.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Formats.size(item.bytes))
                .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.secondaryText))
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: 38)
        .contentShape(.rect)
        .onTapGesture { if !running { store.selection.toggle(item.id) } }
        .opacity(running && !on ? 0.5 : 1)
        .help([item.detail, item.warning].compactMap { $0 }.joined(separator: ". "))
    }

    private var result: some View {
        let outcome = store.outcome
        let parts = Formats.sizeParts(outcome?.totalReleased ?? 0)
        return VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(parts.value).font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                Text(parts.unit + " freed").font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.secondaryText)
            }
            if let b = outcome?.before, let a = outcome?.after {
                Text("\(Formats.size(b.used)) in use before, \(Formats.size(a.used)) after. Measured, not estimated.")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(outcome?.results ?? [], id: \.item.id) { r in
                HStack(spacing: Spacing.s) {
                    Image(systemName: r.result == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(r.result == .done ? AccentHue.success.color : .orange)
                    Text(r.item.title).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(label(r.result)).foregroundStyle(Palette.secondaryText).lineLimit(1)
                }
                .font(.system(size: 11.5))
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.card, radius: 14)
    }

    @ViewBuilder private var footer: some View {
        switch store.phase {
        case .planning:
            EmptyView()
        case .ready where store.items.isEmpty:
            Button { store.close() } label: { Text("Done").frame(maxWidth: .infinity) }
                .buttonStyle(.action(.primary, .large))
        case .ready where confirming:
            Text(confirmMessage)
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s) {
                Button { confirming = false } label: { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(.action(.secondary, .large))
                Button { confirming = false; store.run() } label: {
                    Text("Stop \(Formats.count(store.chosen.count, "item"))").frame(maxWidth: .infinity)
                }
                .buttonStyle(.action(.primary, .large))
            }
        case .ready:
            Text("Each one is asked to quit the normal way and can ask you to save. Nothing is forced.")
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button { confirming = true } label: {
                Label(store.chosen.isEmpty ? "Tick what to stop" : "Free Up \(Formats.size(store.selection.bytes(store.items)))",
                      systemImage: "memorychip").frame(maxWidth: .infinity)
            }
            .buttonStyle(.action(.primary, .large))
            .disabled(store.chosen.isEmpty)
        case .running:
            Text("Waiting for each one to close by itself.")
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
        case .finished:
            HStack(spacing: Spacing.s) {
                Button { store.plan(projectRoots: dev.roots.projectRoots) } label: { Text("Look Again").frame(maxWidth: .infinity) }
                    .buttonStyle(.action(.secondary, .large))
                Button { store.close() } label: { Text("Done").frame(maxWidth: .infinity) }
                    .buttonStyle(.action(.primary, .large))
            }
        }
    }

    // MARK: Words

    private var title: String {
        switch store.phase {
        case .planning: "Looking at what holds memory"
        case .ready: store.items.isEmpty ? "Nothing to stop" : "Free Up Memory"
        case .running: "Stopping what you ticked"
        case .finished: "Memory freed"
        }
    }

    private var subtitle: String {
        switch store.phase {
        case .planning: return "Two quick readings, a moment apart."
        case .running: return store.current.map { "\($0.title)…" } ?? "Starting…"
        case .finished: return "macOS refills free memory with cache over time. That is normal."
        case .ready:
            guard let m = store.now else { return "Apps are never ticked for you." }
            return "\(Formats.size(m.used)) of \(Formats.size(m.total)) in use, pressure \(m.pressure.title.lowercased()). Apps are never ticked for you."
        }
    }

    private var confirmMessage: String {
        let names = store.chosen.map { item -> String in
            switch item.action {
            case .shutDownSimulator: item.title.replacingOccurrences(of: "Shut down ", with: "") + " (simulator)"
            case .quitProcess, .quitApp: item.title.replacingOccurrences(of: "Quit ", with: "")
            case .purgeFileCache: "the inactive file cache (macOS asks for your password)"
            }
        }
        return "This stops: " + names.joined(separator: ", ") + "."
    }

    private func label(_ r: MemoryReliefOutcome.Result) -> String {
        switch r {
        case .done: "Stopped"
        case .stillRunning: "Still open"
        case .failed(let why): why
        }
    }
}

private struct TintedLabel: LabelStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}
