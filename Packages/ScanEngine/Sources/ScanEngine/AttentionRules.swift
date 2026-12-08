import Foundation

/// When the background monitor speaks up. The aim is few notifications that are each worth
/// reading: a problem has to last, there has to be something to do about it, and the same
/// kind is not repeated for a long while.
public struct AttentionRules: Sendable, Equatable {
    /// Minutes in a row of critical memory pressure before it counts. A spike is not news.
    public var memoryMinutes = 3
    public var memoryCooldown: TimeInterval = 6 * 3600
    /// Safe-to-free space worth a notification.
    public var junkBytes: Int64 = 5_000_000_000
    /// With the disk getting low, less is already worth it.
    public var junkBytesWhenLow: Int64 = 1_000_000_000
    public var junkCooldown: TimeInterval = 7 * 86_400
    /// How old the last Smart Scan may be before a quiet one runs.
    public var scanAge: TimeInterval = 7 * 86_400

    public init() {}

    public func memory(criticalMinutes: Int, lastSent: Date?, now: Date, enabled: Bool) -> Bool {
        guard enabled, criticalMinutes >= memoryMinutes else { return false }
        return Self.cooledDown(lastSent, memoryCooldown, now)
    }

    public func junk(safeBytes: Int64, diskLow: Bool, lastSent: Date?, now: Date, enabled: Bool) -> Bool {
        guard enabled, safeBytes >= (diskLow ? junkBytesWhenLow : junkBytes) else { return false }
        return Self.cooledDown(lastSent, junkCooldown, now)
    }

    /// A quiet scan only reads. It waits while the Mac is saving power or the person is busy
    /// in the app, and never runs more than once per `scanAge`.
    public func quietScanDue(lastScan: Date?, lastAttempt: Date?, now: Date, lowPower: Bool, busy: Bool) -> Bool {
        guard !lowPower, !busy else { return false }
        guard Self.cooledDown(lastAttempt, scanAge, now) else { return false }
        return Self.cooledDown(lastScan, scanAge, now)
    }

    /// True when it never happened, the wait has passed, or the clock was set back.
    static func cooledDown(_ last: Date?, _ wait: TimeInterval, _ now: Date) -> Bool {
        guard let last else { return true }
        return now < last || now.timeIntervalSince(last) >= wait
    }
}
