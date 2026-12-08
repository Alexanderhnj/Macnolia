import AppKit
import CleanerCore
import SwiftUI

// MARK: Formats

/// One way to write each kind of value, everywhere in the app.
public enum Formats {
    /// Sizes: decimal units like Finder, "12.3 GB". Zero is "0 bytes", never "Zero KB".
    public static func size(_ bytes: Int64) -> String {
        bytes <= 0 ? "0 bytes" : ByteCount(bytes).formatted
    }

    /// Memory: binary units like Activity Monitor and About This Mac, so 24 GB of RAM reads 24 GB.
    public static func memory(_ bytes: Int64) -> String {
        bytes <= 0 ? "0 bytes" : bytes.formatted(.byteCount(style: .memory, spellsOutZero: false))
    }

    /// `memory` split into number and unit, for rolling numbers.
    public static func memoryParts(_ bytes: Int64) -> (value: String, unit: String) {
        let s = memory(bytes)
        guard let space = s.lastIndex(of: " ") else { return (s, "") }
        return (String(s[..<space]), String(s[s.index(after: space)...]))
    }

    /// A size split into number and unit, for big rolling numbers.
    public static func sizeParts(_ bytes: Int64) -> (value: String, unit: String) {
        bytes <= 0 ? ("0", "bytes") : ByteCount(bytes).parts
    }

    /// Below this, a figure that says how much there is to clean reads "Clean" instead.
    public static let cleanBelow: Int64 = 1_000_000

    /// A size to clean, or "Clean" when there is less than 1 MB: nothing worth a click.
    public static func sizeOrClean(_ bytes: Int64) -> String {
        bytes < cleanBelow ? "Clean" : size(bytes)
    }

    /// Like `sizeParts`, but under 1 MB the value is "Clean" with no unit.
    public static func sizePartsOrClean(_ bytes: Int64) -> (value: String, unit: String) {
        bytes < cleanBelow ? ("Clean", "") : sizeParts(bytes)
    }

    /// Counts with a noun: "1 file", "12 files". The noun is given singular and plural.
    public static func count(_ n: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(n.formatted()) \(n == 1 ? singular : (plural ?? singular + "s"))"
    }

    /// Dates relative to now: "3 days ago", "yesterday".
    public static func relative(_ date: Date, now: Date = .now) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }

    /// Dates in full, for the hover help on a relative date.
    public static func absolute(_ date: Date) -> String {
        date.formatted(date: .long, time: .shortened)
    }

    /// Paths with the home folder written as "~".
    public static func path(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Durations of work: "0.4 s", "12 s", "2 min".
    public static func duration(_ d: Duration) -> String {
        let s = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        if s < 10 { return s.formatted(.number.precision(.fractionLength(1))) + " s" }
        if s < 90 { return "\(Int(s.rounded())) s" }
        return "\(Int((s / 60).rounded())) min"
    }
}

/// A date shown relative to now, with the full date on hover.
public struct DateLabel: View {
    var date: Date
    public init(_ date: Date) { self.date = date }

    public var body: some View {
        Text(Formats.relative(date))
            .help(Formats.absolute(date))
    }
}

/// A path cut in the middle so both the start and the file name stay visible, with a reveal
/// button on hover. The full path is in the hover help.
public struct PathLabel: View {
    var path: String
    var reveal: Bool
    @State private var hovering = false
    @Environment(\.technical) private var technical

    public init(_ path: String, reveal: Bool = true) {
        self.path = path
        self.reveal = reveal
    }

    public var body: some View {
        HStack(spacing: 4) {
            Text(Formats.path(path))
                .fontDesign(technical ? .monospaced : nil)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
            if reveal {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } label: {
                    Image(systemName: "arrow.forward.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.secondaryText)
                .help("Reveal in Finder")
                .opacity(hovering ? 1 : 0)
                .accessibilityLabel("Reveal in Finder")
            }
        }
        .onHover { hovering = $0 }
    }
}

// MARK: Rows

/// The one row anatomy: a leading icon, a title with an optional second line, and trailing
/// content (usually a size and a control). Fixed paddings; hover and selection come from the
/// row surface.
public struct ListRow<Icon: View, Subtitle: View, Trailing: View>: View {
    var title: String
    var selected: Bool
    var icon: Icon
    var subtitle: Subtitle
    var trailing: Trailing

    public init(_ title: String, selected: Bool = false, @ViewBuilder icon: () -> Icon,
                @ViewBuilder subtitle: () -> Subtitle, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.selected = selected
        self.icon = icon()
        self.subtitle = subtitle()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            icon.frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                subtitle
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: Spacing.s)
            trailing
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 7)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .rowSurface(selected: selected)
    }
}

extension ListRow where Subtitle == EmptyView {
    public init(_ title: String, selected: Bool = false, @ViewBuilder icon: () -> Icon,
                @ViewBuilder trailing: () -> Trailing) {
        self.init(title, selected: selected, icon: icon, subtitle: { EmptyView() }, trailing: trailing)
    }
}

/// A size at the end of a row: always the same font and width so columns line up.
public struct SizeText: View {
    var bytes: Int64
    var dimmed: Bool
    @Environment(\.technical) private var technical
    public init(_ bytes: Int64, dimmed: Bool = false) {
        self.bytes = bytes
        self.dimmed = dimmed
    }

    public var body: some View {
        Text(Formats.size(bytes))
            .font(Typography.number(14, technical: technical))
            .foregroundStyle(dimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .contentTransition(.numericText(value: Double(bytes)))
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: 64, alignment: .trailing)
    }
}

// MARK: States

/// What a screen shows when it has no list to show.
public enum StateKind: Sendable, Hashable {
    /// There is nothing here (and that is fine).
    case empty
    /// Work is under way.
    case loading
    /// macOS has not given the app the access it needs.
    case permission
}

/// The one component for empty, loading and permission states: the module emblem, one line,
/// an optional detail (which may roll), and optional actions.
public struct StateView<Actions: View>: View {
    var kind: StateKind
    var symbol: String
    var accent: AccentHue
    var orbit: [String]
    var title: String
    var detail: String?
    var detailValue: Double
    var actions: Actions

    public init(_ kind: StateKind, symbol: String, accent: AccentHue, orbit: [String] = [], title: String,
                detail: String? = nil, detailValue: Double = 0, @ViewBuilder actions: () -> Actions) {
        self.kind = kind
        self.symbol = symbol
        self.accent = accent
        self.orbit = orbit
        self.title = title
        self.detail = detail
        self.detailValue = detailValue
        self.actions = actions()
    }

    public var body: some View {
        VStack(spacing: Spacing.m) {
            ZStack(alignment: .bottomTrailing) {
                ModuleEmblem(symbol: kind == .permission ? "lock.fill" : symbol, accent: accent, size: 72,
                             orbit: kind == .loading ? orbit : [], active: kind == .loading)
                if kind == .empty {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, AccentHue.success.color)
                        .offset(x: -30, y: -12)
                }
            }
            Text(title)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                    .contentTransition(.numericText(value: detailValue))
                    .animation(Motion.count, value: detailValue)
            }
            // Stacked: progress bars and notes sit under each other; wrap buttons in an HStack.
            VStack(spacing: Spacing.s) { actions }
                .padding(.top, Spacing.xs)
        }
        .frame(maxWidth: .infinity)
        .padding(Spacing.xl)
    }
}

extension StateView where Actions == EmptyView {
    public init(_ kind: StateKind, symbol: String, accent: AccentHue, orbit: [String] = [], title: String,
                detail: String? = nil, detailValue: Double = 0) {
        self.init(kind, symbol: symbol, accent: accent, orbit: orbit, title: title, detail: detail,
                  detailValue: detailValue) { EmptyView() }
    }
}
