import Foundation

/// One ring segment of the sunburst. Positions are fractions of the whole root (0...1), so
/// zooming only changes the frame the view maps them through, which lets it animate smoothly.
public struct SunburstArc: Sendable, Hashable, Identifiable {
    /// Node id, or a negative id for the "smaller items" remainder of a folder.
    public var id: Int64
    public var node: Int32
    public var parent: Int32
    public var depth: Int
    public var x0: Double
    public var x1: Double
    public var size: Int64
    public var name: String
    public var kind: NodeKind
    public var flags: NodeFlags
    /// Index of the top-level folder this arc belongs to, for its colour.
    public var category: Int
    /// The remainder: children too thin to draw, merged.
    public var isRest: Bool
    public var restCount: Int

    public var width: Double { x1 - x0 }
}

public struct SunburstLayout: Sendable {
    public var focus: Int32
    public var focusDepth: Int
    /// The focus node's span in root fractions.
    public var frame: ClosedRange<Double>
    public var arcs: [SunburstArc]
    public var focusSize: Int64
    public var rings: Int

    public static let empty = SunburstLayout(focus: 0, focusDepth: 0, frame: 0...1, arcs: [], focusSize: 0, rings: 0)

    /// Lays out `rings` rings below `focus`. An arc is kept only if its length on screen
    /// (at the middle of its ring) is at least `minArcPixels`; thinner children of a folder
    /// are merged into one remainder arc so the ring still adds up.
    public static func compute(tree: DiskTree, focus: Int32, rings: Int = 6, centerRadius: Double = 80,
                               ringWidth: Double = 40, minArcPixels: Double = 2) -> SunburstLayout {
        tree.storage.withLock { s in
            guard Int(focus) < s.count else { return .empty }
            let chain = lineage(s, focus)
            // Position of the focus within the root, walking down from the root.
            var x0 = 0.0, x1 = 1.0
            for (parent, child) in zip(chain, chain.dropFirst()) {
                let total = Double(max(1, s.size[Int(parent)]))
                var offset = 0.0
                for c in sortedChildren(s, parent) {
                    if c == child { break }
                    offset += Double(s.size[Int(c)])
                }
                let span = x1 - x0
                let start = x0 + span * offset / total
                x1 = start + span * Double(s.size[Int(child)]) / total
                x0 = start
            }
            let focusDepth = chain.count - 1
            let frameWidth = max(x1 - x0, .leastNonzeroMagnitude)
            let categories = categoryIndex(s)
            var arcs: [SunburstArc] = []
            arcs.reserveCapacity(1024)

            func category(of node: Int32) -> Int {
                var c = node
                while c >= 0, s.parent[Int(c)] > 0 { c = s.parent[Int(c)] }
                return categories[c] ?? 0
            }

            func layout(_ node: Int32, _ a: Double, _ b: Double, ring: Int) {
                guard ring <= rings else { return }
                let total = Double(s.size[Int(node)])
                guard total > 0 else { return }
                let radius = centerRadius + (Double(ring) - 0.5) * ringWidth
                var cursor = a
                var restStart: Double?
                var restSize: Int64 = 0
                var restCount = 0
                for c in sortedChildren(s, node) {
                    let size = s.size[Int(c)]
                    guard size > 0 else { continue }
                    let w = (b - a) * Double(size) / total
                    let pixels = w / frameWidth * 2 * .pi * radius
                    if pixels < minArcPixels {
                        if restStart == nil { restStart = cursor }
                        restSize += size
                        restCount += 1
                    } else {
                        arcs.append(SunburstArc(
                            id: Int64(c), node: c, parent: node, depth: focusDepth + ring, x0: cursor, x1: cursor + w,
                            size: size, name: s.names[Int(c)], kind: NodeKind(rawValue: s.kind[Int(c)]) ?? .other,
                            flags: NodeFlags(rawValue: s.flags[Int(c)]), category: category(of: c), isRest: false,
                            restCount: 0))
                        layout(c, cursor, cursor + w, ring: ring + 1)
                    }
                    cursor += w
                }
                if let start = restStart, restSize > 0 {
                    let w = (b - a) * Double(restSize) / total
                    // Children are sorted, so the thin ones are all at the end.
                    arcs.append(SunburstArc(
                        id: -Int64(node) - 1, node: node, parent: node, depth: focusDepth + ring, x0: start,
                        x1: start + w, size: restSize, name: "\(restCount) smaller items", kind: .smallFiles, flags: [],
                        category: node == 0 ? 0 : category(of: node), isRest: true, restCount: restCount))
                }
            }
            layout(focus, x0, x1, ring: 1)
            return SunburstLayout(focus: focus, focusDepth: focusDepth, frame: x0...x1, arcs: arcs,
                                  focusSize: s.size[Int(focus)], rings: rings)
        }
    }

    /// The arc under a point given in polar form, using the frame the view is drawn with.
    public func hit(angle: Double, radius: Double, frame: ClosedRange<Double>, focusDepth: Double,
                    centerRadius: Double, ringWidth: Double) -> SunburstArc? {
        guard radius > centerRadius else { return nil }
        let ring = Int(((radius - centerRadius) / ringWidth).rounded(.down)) + 1
        let depth = Int(focusDepth.rounded()) + ring
        let x = frame.lowerBound + (angle / (2 * .pi)) * (frame.upperBound - frame.lowerBound)
        return arcs.first { $0.depth == depth && $0.x0 <= x && x < $0.x1 }
    }

    // MARK: Helpers

    static func lineage(_ s: borrowing DiskTree.Storage, _ node: Int32) -> [Int32] {
        var chain: [Int32] = []
        var c = node
        while c >= 0 { chain.append(c); c = s.parent[Int(c)] }
        return chain.reversed()
    }

    /// Children largest first; ties by name so the order is stable while sizes stream in.
    static func sortedChildren(_ s: borrowing DiskTree.Storage, _ node: Int32) -> [Int32] {
        var out: [Int32] = []
        var c = s.firstChild[Int(node)]
        while c >= 0 { out.append(c); c = s.nextSibling[Int(c)] }
        return out.sorted {
            let a = s.size[Int($0)], b = s.size[Int($1)]
            return a != b ? a > b : s.names[Int($0)] < s.names[Int($1)]
        }
    }

    /// Top-level folders numbered by size, so colours follow the biggest areas.
    static func categoryIndex(_ s: borrowing DiskTree.Storage) -> [Int32: Int] {
        var map: [Int32: Int] = [:]
        for (i, c) in sortedChildren(s, 0).enumerated() { map[c] = i }
        return map
    }
}

// MARK: - Treemap

public struct TreemapTile: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var node: Int32
    public var parent: Int32
    /// 1 for the focus's children, 2 for theirs.
    public var level: Int
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var size: Int64
    public var name: String
    public var kind: NodeKind
    public var flags: NodeFlags
    public var category: Int
    public var isRest: Bool

    public func contains(_ px: Double, _ py: Double) -> Bool {
        px >= x && px < x + width && py >= y && py < y + height
    }
}

public struct TreemapLayout: Sendable {
    public var focus: Int32
    public var tiles: [TreemapTile]
    public var width: Double
    public var height: Double

    public static let empty = TreemapLayout(focus: 0, tiles: [], width: 0, height: 0)

    /// Squarified treemap of the focus's children, with their own children nested inside
    /// (`levels` deep). Tiles smaller than `minSide` points on a side are merged into a remainder.
    public static func compute(tree: DiskTree, focus: Int32, width: Double, height: Double, levels: Int = 2,
                               padding: Double = 3, header: Double = 18, minSide: Double = 3) -> TreemapLayout {
        tree.storage.withLock { s in
            guard Int(focus) < s.count, width > 0, height > 0 else { return .empty }
            let categories = SunburstLayout.categoryIndex(s)
            var tiles: [TreemapTile] = []

            func category(of node: Int32) -> Int {
                var c = node
                while c >= 0, s.parent[Int(c)] > 0 { c = s.parent[Int(c)] }
                return categories[c] ?? 0
            }

            func fill(_ node: Int32, _ rect: (x: Double, y: Double, w: Double, h: Double), level: Int) {
                guard level <= levels, rect.w >= minSide, rect.h >= minSide else { return }
                let children = SunburstLayout.sortedChildren(s, node).filter { s.size[Int($0)] > 0 }
                let total = Double(children.reduce(Int64(0)) { $0 + s.size[Int($1)] })
                guard total > 0 else { return }
                // Merge the tail that would be too small to see into one remainder tile.
                let area = rect.w * rect.h
                var kept: [(id: Int32, size: Double, rest: Bool)] = []
                var rest = 0.0
                for c in children {
                    let v = Double(s.size[Int(c)])
                    if v / total * area < minSide * minSide * 4 { rest += v } else { kept.append((c, v, false)) }
                }
                if rest > 0 { kept.append((node, rest, true)) }
                let rects = squarify(kept.map(\.size), in: rect)
                for (item, r) in zip(kept, rects) {
                    let c = item.id
                    tiles.append(TreemapTile(
                        id: item.rest ? -Int64(node) - 1 : Int64(c), node: c, parent: node, level: level,
                        x: r.x, y: r.y, width: r.w, height: r.h, size: Int64(item.size),
                        name: item.rest ? "Smaller items" : s.names[Int(c)],
                        kind: item.rest ? .smallFiles : (NodeKind(rawValue: s.kind[Int(c)]) ?? .other),
                        flags: item.rest ? [] : NodeFlags(rawValue: s.flags[Int(c)]),
                        category: c == 0 ? 0 : category(of: c), isRest: item.rest))
                    if !item.rest, s.firstChild[Int(c)] >= 0, r.w > 40, r.h > header + 20 {
                        fill(c, (r.x + padding, r.y + header, r.w - 2 * padding, r.h - header - padding), level: level + 1)
                    }
                }
            }
            fill(focus, (0, 0, width, height), level: 1)
            return TreemapLayout(focus: focus, tiles: tiles, width: width, height: height)
        }
    }

    /// The deepest tile under a point.
    public func hit(x: Double, y: Double) -> TreemapTile? {
        tiles.last { $0.contains(x, y) }
    }

    /// Squarified layout (Bruls, Huizing, van Wijk) of values, largest first, into a rectangle.
    static func squarify(_ values: [Double], in rect: (x: Double, y: Double, w: Double, h: Double))
        -> [(x: Double, y: Double, w: Double, h: Double)] {
        let total = values.reduce(0, +)
        guard total > 0 else { return values.map { _ in (rect.x, rect.y, 0, 0) } }
        let scale = rect.w * rect.h / total
        var areas = values.map { $0 * scale }[...]
        var out: [(x: Double, y: Double, w: Double, h: Double)] = []
        var r = rect

        func worst(_ row: ArraySlice<Double>, _ side: Double) -> Double {
            let sum = row.reduce(0, +)
            guard let mx = row.max(), let mn = row.min(), sum > 0, mn > 0 else { return .infinity }
            let s2 = side * side, sum2 = sum * sum
            return max(s2 * mx / sum2, sum2 / (s2 * mn))
        }

        while !areas.isEmpty {
            let side = min(r.w, r.h)
            var end = areas.startIndex + 1
            while end < areas.endIndex,
                  worst(areas[areas.startIndex..<(end + 1)], side) <= worst(areas[areas.startIndex..<end], side) {
                end += 1
            }
            let row = areas[areas.startIndex..<end]
            let sum = row.reduce(0, +)
            if r.w >= r.h {
                // Column on the left.
                let w = side > 0 ? sum / r.h : 0
                var y = r.y
                for a in row {
                    let h = w > 0 ? a / w : 0
                    out.append((r.x, y, w, h))
                    y += h
                }
                r = (r.x + w, r.y, r.w - w, r.h)
            } else {
                let h = side > 0 ? sum / r.w : 0
                var x = r.x
                for a in row {
                    let w = h > 0 ? a / h : 0
                    out.append((x, r.y, w, h))
                    x += w
                }
                r = (r.x, r.y + h, r.w, r.h - h)
            }
            areas = areas[end...]
        }
        return out
    }
}
