import Foundation
import Testing
@testable import ScanEngine

@Suite("Background attention rules")
struct AttentionRulesTests {
    let rules = AttentionRules()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func memoryHasToLastAndIsNotRepeated() {
        #expect(!rules.memory(criticalMinutes: 2, lastSent: nil, now: now, enabled: true))
        #expect(rules.memory(criticalMinutes: 3, lastSent: nil, now: now, enabled: true))
        #expect(!rules.memory(criticalMinutes: 30, lastSent: now.addingTimeInterval(-3600), now: now, enabled: true))
        #expect(rules.memory(criticalMinutes: 30, lastSent: now.addingTimeInterval(-7 * 3600), now: now, enabled: true))
        #expect(!rules.memory(criticalMinutes: 30, lastSent: nil, now: now, enabled: false))
    }

    @Test func junkNeedsARealAmountOrALowDisk() {
        #expect(!rules.junk(safeBytes: 3_000_000_000, diskLow: false, lastSent: nil, now: now, enabled: true))
        #expect(rules.junk(safeBytes: 6_000_000_000, diskLow: false, lastSent: nil, now: now, enabled: true))
        #expect(rules.junk(safeBytes: 3_000_000_000, diskLow: true, lastSent: nil, now: now, enabled: true))
        #expect(!rules.junk(safeBytes: 500_000_000, diskLow: true, lastSent: nil, now: now, enabled: true))
        #expect(!rules.junk(safeBytes: 60_000_000_000, diskLow: true, lastSent: now.addingTimeInterval(-86_400), now: now, enabled: true))
        #expect(!rules.junk(safeBytes: 60_000_000_000, diskLow: true, lastSent: nil, now: now, enabled: false))
    }

    @Test func quietScanWaitsForAGoodMoment() {
        let old = now.addingTimeInterval(-8 * 86_400), recent = now.addingTimeInterval(-86_400)
        #expect(rules.quietScanDue(lastScan: old, lastAttempt: nil, now: now, lowPower: false, busy: false))
        #expect(rules.quietScanDue(lastScan: nil, lastAttempt: nil, now: now, lowPower: false, busy: false))
        #expect(!rules.quietScanDue(lastScan: recent, lastAttempt: nil, now: now, lowPower: false, busy: false))
        #expect(!rules.quietScanDue(lastScan: old, lastAttempt: recent, now: now, lowPower: false, busy: false))
        #expect(!rules.quietScanDue(lastScan: old, lastAttempt: nil, now: now, lowPower: true, busy: false))
        #expect(!rules.quietScanDue(lastScan: old, lastAttempt: nil, now: now, lowPower: false, busy: true))
    }
}
