import CleanerCore
import DesignSystem
import ScanEngine
import RemovalService
import SwiftUI

/// Colours for the map: one brand hue per top-level folder, lighter toward the rim, calmer
/// for macOS and app-data areas.
enum SpaceColors {
    /// Safety colouring: green may go, amber is your call, grey stays.
    static func mark(_ m: SpaceMark, ring: Double, dark: Bool) -> Color {
        let fade = max(0, min(1, (ring - 1) / 6))
        switch m {
        case .safe: return Color(hue: 0.38, saturation: 0.55 - fade * 0.2, brightness: dark ? 0.72 - fade * 0.15 : 0.74 + fade * 0.12)
        case .yourCall: return Color(hue: 0.10, saturation: 0.62 - fade * 0.25, brightness: dark ? 0.80 - fade * 0.15 : 0.90 + fade * 0.05)
        case .protected: return Color(hue: 0.62, saturation: 0.06, brightness: dark ? 0.46 - fade * 0.1 : 0.80 + fade * 0.08)
        }
    }

    static let hues: [AccentHue] = [.brand, .spaceMap, .systemJunk, .developer, .updater, .uninstaller,
                                    .performance, .largeFiles, .duplicates, .frost]

    static func hue(_ category: Int) -> AccentHue { hues[((category % hues.count) + hues.count) % hues.count] }

    static func fill(category: Int, ring: Double, calm: Bool, dark: Bool) -> Color {
        let h = hue(category)
        let fade = max(0, min(1, (ring - 1) / 6))
        var sat = h.saturation * (calm ? 0.22 : (0.95 - 0.45 * fade))
        var bri = dark ? 0.78 - 0.18 * fade : 0.86 + 0.10 * fade
        if calm {
            // A pale wash of the Space Map amber: present, but quieter than the user's own
            // areas, and never a flat grey.
            bri = dark ? 0.52 - 0.08 * fade : 0.90 + 0.06 * fade
            sat = dark ? 0.20 : 0.16
            return Color(hue: AccentHue.spaceMap.hue, saturation: sat, brightness: bri)
        }
        return Color(hue: h.hue, saturation: sat, brightness: bri)
    }

    static func swatch(category: Int, calm: Bool, dark: Bool) -> Color { fill(category: category, ring: 1, calm: calm, dark: dark) }
}

/// The sunburst. Drawing happens in one Canvas; the zoom frame, the ring offset and the bloom
/// of new arcs are animatable, so a zoom is one spring animation of three numbers.
struct SunburstCanvas: View, Animatable {
    var layout: SunburstLayout
    var previous: SunburstLayout?
    var frameStart: Double
    var frameEnd: Double
    var focusDepth: Double
    var bloom: Double
    var fresh: Set<Int64>
    var hovered: Int32?
    var selected: Int32?
    var centerRadius: Double
    var ringWidth: Double
    var rings: Int
    var calmCategories: Set<Int>
    var dark: Bool
    var marks: [Int32: SpaceMark]? = nil

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(frameStart, frameEnd), AnimatablePair(focusDepth, bloom)) }
        set {
            frameStart = newValue.first.first
            frameEnd = newValue.first.second
            focusDepth = newValue.second.first
            bloom = newValue.second.second
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let span = max(frameEnd - frameStart, 1e-12)
            let highlight = hovered.flatMap { h in layout.arcs.first { $0.node == h && !$0.isRest } }
            var drawn = Set<Int64>()
            drawn.reserveCapacity(layout.arcs.count)

            func draw(_ arc: SunburstArc, leaving: Bool) {
                let ring = Double(arc.depth) - focusDepth
                guard ring > 0.05, ring < Double(rings) + 0.95 else { return }
                var a0 = (arc.x0 - frameStart) / span
                var a1 = (arc.x1 - frameStart) / span
                guard a1 > 0, a0 < 1 else { return }
                a0 = max(0, a0)
                a1 = min(1, a1)
                let sweep = (a1 - a0) * 2 * .pi
                let isFresh = fresh.contains(arc.id)
                let grow = isFresh ? bloom : 1
                let inner = centerRadius + (ring - 1) * ringWidth + 1.5
                let outer = inner + (ringWidth - 3) * grow
                guard sweep * outer > 0.6, outer > inner else { return }
                // Gap between neighbours: about one point at the outer edge.
                let pad = min(0.9 / outer, sweep * 0.18)
                let start = Angle(radians: a0 * 2 * .pi - .pi / 2 + pad)
                let end = Angle(radians: a1 * 2 * .pi - .pi / 2 - pad)
                var p = Path()
                p.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
                p.addArc(center: center, radius: max(0, inner), startAngle: end, endAngle: start, clockwise: true)
                p.closeSubpath()

                var opacity = isFresh ? 0.25 + 0.75 * bloom : 1
                if ring < 1 { opacity *= max(0, ring) }
                if ring > Double(rings) { opacity *= max(0, Double(rings) + 1 - ring) }
                if leaving { opacity *= 0.85 }
                if let h = highlight {
                    let inside = arc.node == h.node || (arc.depth > h.depth && arc.x0 >= h.x0 - 1e-12 && arc.x1 <= h.x1 + 1e-12)
                    if !inside { opacity *= 0.38 }
                }
                let calm = calmCategories.contains(arc.category)
                if arc.isRest {
                    ctx.fill(p, with: .color(Color.primary.opacity(0.10 * opacity)))
                } else if arc.flags.contains(.mountPoint) {
                    ctx.fill(p, with: .color(Color.primary.opacity(0.05 * opacity)))
                    ctx.stroke(p, with: .color(Color.secondary.opacity(0.6 * opacity)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                } else if arc.flags.contains(.cloudOnly) {
                    ctx.stroke(p, with: .color(SpaceColors.hue(arc.category).color.opacity(0.7 * opacity)),
                               style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                } else {
                    let color = marks?[arc.node].map { SpaceColors.mark($0, ring: ring, dark: dark) }
                        ?? SpaceColors.fill(category: arc.category, ring: ring, calm: calm, dark: dark)
                    ctx.fill(p, with: .color(color.opacity(opacity)))
                    if arc.flags.contains(.unreadable) {
                        ctx.stroke(p, with: .color(Color.secondary.opacity(0.5 * opacity)), style: StrokeStyle(lineWidth: 1, dash: [1, 2]))
                    }
                }
                if arc.node == selected, !arc.isRest {
                    ctx.stroke(p, with: .color(Color.primary.opacity(0.85)), lineWidth: 2)
                }
            }

            for arc in layout.arcs {
                drawn.insert(arc.id)
                draw(arc, leaving: false)
            }
            if let previous {
                for arc in previous.arcs where !drawn.contains(arc.id) { draw(arc, leaving: true) }
            }
        }
    }
}

/// The treemap alternative: the focus's children as tiles, with their children nested.
struct TreemapCanvas: View {
    var layout: TreemapLayout
    var hovered: Int32?
    var selected: Int32?
    var calmCategories: Set<Int>
    var dark: Bool
    var marks: [Int32: SpaceMark]? = nil

    var body: some View {
        Canvas { ctx, size in
            for tile in layout.tiles {
                let rect = CGRect(x: tile.x, y: tile.y, width: tile.width, height: tile.height).insetBy(dx: 1, dy: 1)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                let shape = Path(roundedRect: rect, cornerRadius: tile.level == 1 ? 8 : 4, style: .continuous)
                let calm = calmCategories.contains(tile.category)
                var color = tile.isRest ? Color.primary.opacity(0.08)
                    : marks?[tile.node].map { SpaceColors.mark($0, ring: Double(tile.level) * 1.6, dark: dark) }
                        ?? SpaceColors.fill(category: tile.category, ring: Double(tile.level) * 1.6, calm: calm, dark: dark)
                if let hovered, tile.node != hovered, tile.parent != hovered { color = color.opacity(0.55) }
                if tile.flags.contains(.mountPoint) || tile.flags.contains(.cloudOnly) {
                    ctx.stroke(shape, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                } else {
                    ctx.fill(shape, with: .color(color))
                }
                if tile.level == 2 {
                    ctx.stroke(shape, with: .color(Color.black.opacity(dark ? 0.25 : 0.06)), lineWidth: 0.5)
                }
                if tile.node == selected, !tile.isRest {
                    ctx.stroke(shape, with: .color(Color.primary.opacity(0.85)), lineWidth: 2)
                }
                // Labels where they fit.
                if tile.level == 1, rect.width > 70, rect.height > 22 {
                    let label = Text(tile.name).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(dark ? Color.white.opacity(0.92) : Color.black.opacity(0.78))
                    let sizeText = Text(ByteCount(tile.size).formatted).font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(dark ? Color.white.opacity(0.65) : Color.black.opacity(0.5))
                    ctx.draw(label, in: CGRect(x: rect.minX + 7, y: rect.minY + 3, width: rect.width - 70, height: 15))
                    if rect.width > 120 {
                        ctx.draw(sizeText, at: CGPoint(x: rect.maxX - 7, y: rect.minY + 10), anchor: .trailing)
                    }
                } else if tile.level == 2, rect.width > 64, rect.height > 30 {
                    let label = Text(tile.name).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(dark ? Color.white.opacity(0.8) : Color.black.opacity(0.62))
                    ctx.draw(label, in: CGRect(x: rect.minX + 5, y: rect.minY + 3, width: rect.width - 10, height: 14))
                }
            }
        }
    }
}
