import Charts
import DesignSystem
import SwiftUI

/// Settings › Stats: what Macnolia has done on this Mac, kept only on this Mac.
struct StatsSettings: View {
    @State private var stats = Stats.shared
    private let accent = AccentHue.brand

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                hero
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: 3), spacing: Spacing.s) {
                    tile("Cleans", stats.times(.clean).formatted(), "sparkles", AccentHue.systemJunk)
                    tile("Moved to the Trash", stats.count(.clean).formatted(), "trash", AccentHue.uninstaller)
                    tile("Put back", stats.count(.putBack).formatted(), "arrow.uturn.backward", AccentHue.duplicates)
                    tile("Memory freed", Formats.size(stats.total(.memoryFreed)), "memorychip", AccentHue.performance)
                    tile("Apps updated", stats.count(.appUpdated).formatted(), "arrow.down.circle", AccentHue.updater)
                    tile("Apps uninstalled", stats.count(.appUninstalled).formatted(), "xmark.app", AccentHue.uninstaller)
                    tile("Scans", stats.count(.scan).formatted(), "sparkle.magnifyingglass", AccentHue.brand)
                    tile("Biggest clean", Formats.size(stats.biggestClean), "trophy", AccentHue.largeFiles)
                    tile("Week streak", stats.streak() == 1 ? "1 week" : "\(stats.streak()) weeks", "flame", AccentHue.whatGrew)
                }
                chart
                facts
                Label("These numbers are kept only on this Mac, in Macnolia's own folder. Nothing is sent anywhere.",
                      systemImage: "lock")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
            }
            .padding(Spacing.l)
        }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: Spacing.l) {
            ZStack {
                Circle().fill(accent.color.gradient).frame(width: 64, height: 64)
                Image(systemName: "leaf.fill").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Space freed with Macnolia").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondaryText)
                let parts = Formats.sizeParts(stats.spaceFreed)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(parts.value)
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(stats.spaceFreed)))
                    Text(parts.unit).font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(Palette.secondaryText)
                }
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Palette.secondaryText)
            }
            Spacer(minLength: 0)
        }
    }

    private var subtitle: String {
        if stats.spaceFreed == 0 {
            return CleanStore.movingEnabled ? "Nothing cleaned yet. Your first clean will show here."
                : "Cleaning is not switched on in this version yet, so this starts at zero. Updates, memory and scans already count."
        }
        if let first = stats.firstUse { return "Since \(first.formatted(date: .abbreviated, time: .omitted))" }
        return ""
    }

    private func tile(_ title: String, _ value: String, _ symbol: String, _ hue: AccentHue) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(hue.color)
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.system(size: 11)).foregroundStyle(Palette.secondaryText).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.m)
        .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 12))
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Freed per week").font(.system(size: 12, weight: .semibold))
            let weeks = stats.weekly()
            Chart(weeks, id: \.start) { w in
                BarMark(x: .value("Week", w.start, unit: .weekOfYear), y: .value("Freed", Double(w.bytes) / 1_000_000_000))
                    .foregroundStyle(accent.color.gradient)
                    .cornerRadius(4)
            }
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel { if let d = v.as(Double.self) { Text("\(d.formatted(.number.precision(.fractionLength(0)))) GB") } }
                }
            }
            .chartXAxis { AxisMarks(values: .stride(by: .weekOfYear, count: 3)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
            .frame(height: 120)
            .overlay {
                if weeks.allSatisfy({ $0.bytes == 0 }) {
                    Text("No cleans in the last 12 weeks").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                }
            }
        }
        .padding(Spacing.m)
        .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 12))
    }

    /// A few playful comparisons, only when there is something to compare.
    @ViewBuilder private var facts: some View {
        let freed = Double(stats.spaceFreed)
        if freed > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text("That is about").font(.system(size: 12, weight: .semibold))
                fact("film", Self.amount(freed / 15e9, "4K movie", "4K movies"))
                fact("photo", Self.amount(freed / 3e6, "iPhone photo", "iPhone photos"))
                fact("music.note", Self.amount(freed / 8e6, "song", "songs"))
                if stats.total(.memoryFreed) > 0 {
                    fact("memorychip", "\(Formats.size(stats.total(.memoryFreed))) of memory handed back to your apps")
                }
            }
        }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.85))
    }

    static func amount(_ x: Double, _ one: String, _ many: String) -> String {
        if x < 0.75 { return "less than one \(one)" }
        let n = max(1, Int(x.rounded()))
        return n == 1 ? "one \(one)" : "\(n.formatted()) \(many)"
    }
}
