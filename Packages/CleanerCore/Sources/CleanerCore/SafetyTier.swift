import Foundation

/// How safe it is to remove something. Every suggestion carries exactly one tier.
public enum SafetyTier: String, Codable, Sendable, CaseIterable, Comparable {
    /// Rebuilds itself with no cost beyond a little time (caches, build products, logs).
    case safe
    /// Regenerable but costly: large downloads, simulators, toolchains, models.
    /// Goes to the Trash and is never preselected.
    case review
    /// The user's own data. Never suggested for removal; shown only for awareness.
    case personal

    public var title: String {
        switch self {
        case .safe: "Safe"
        case .review: "Your call"
        case .personal: "Protected"
        }
    }

    public var explanation: String {
        switch self {
        case .safe: "Rebuilds itself automatically. Removing it costs only a little time."
        case .review: "Can be downloaded or rebuilt again, but that takes time or bandwidth. Check before removing."
        case .personal: "Your own data, or something macOS or an app needs. Never suggested for removal."
        }
    }

    private var order: Int {
        switch self { case .safe: 0; case .review: 1; case .personal: 2 }
    }

    public static func < (lhs: SafetyTier, rhs: SafetyTier) -> Bool { lhs.order < rhs.order }
}
