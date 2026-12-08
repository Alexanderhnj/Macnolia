import Foundation

/// A number of bytes on disk. Always allocated size, never logical size,
/// so totals match what the user would actually get back.
public struct ByteCount: Hashable, Comparable, Sendable, Codable, AdditiveArithmetic {
    public var bytes: Int64

    public init(_ bytes: Int64) { self.bytes = max(0, bytes) }
    public init(kilobytes: Int64) { self.init(kilobytes * 1024) }

    public static let zero = ByteCount(0)

    public static func + (lhs: ByteCount, rhs: ByteCount) -> ByteCount { ByteCount(lhs.bytes &+ rhs.bytes) }
    public static func - (lhs: ByteCount, rhs: ByteCount) -> ByteCount { ByteCount(lhs.bytes &- rhs.bytes) }
    public static func < (lhs: ByteCount, rhs: ByteCount) -> Bool { lhs.bytes < rhs.bytes }

    /// "12.3 GB" style, decimal units like Finder.
    public var formatted: String {
        bytes.formatted(.byteCount(style: .file, allowedUnits: .all, spellsOutZero: false, includesActualByteCount: false))
    }

    /// Number and unit apart, for big hero numbers where the unit is styled separately.
    public var parts: (value: String, unit: String) {
        let s = formatted
        guard let space = s.lastIndex(where: { $0 == " " || $0 == "\u{00A0}" }) else { return (s, "") }
        return (String(s[..<space]), String(s[s.index(after: space)...]))
    }
}

extension Sequence where Element == ByteCount {
    public func sum() -> ByteCount { reduce(.zero, +) }
}
