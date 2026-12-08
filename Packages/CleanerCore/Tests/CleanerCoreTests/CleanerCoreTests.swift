import Foundation
import Testing
@testable import CleanerCore

@Suite struct ByteCountTests {
    @Test func neverNegative() {
        #expect(ByteCount(-5).bytes == 0)
        #expect((ByteCount(3) - ByteCount(10)).bytes == 0)
    }

    @Test func sumAndOrder() {
        let total = [ByteCount(1), ByteCount(2), ByteCount(kilobytes: 1)].sum()
        #expect(total.bytes == 1027)
        #expect(ByteCount(1) < ByteCount(2))
    }

    @Test func formattingSplitsUnit() {
        let parts = ByteCount(12_300_000_000).parts
        #expect(!parts.value.isEmpty)
        #expect(parts.unit == "GB")
    }

    @Test func tierOrder() {
        #expect(SafetyTier.allCases.sorted() == [.safe, .review, .personal])
    }

    @Test func ruleRoundTripsAndDefaults() throws {
        let rule = Rule(id: "x", title: "X", owner: "Tool", group: .packageCaches, tier: .safe,
                        paths: ["~/a/*"], why: "w", recreates: "r", method: .command("tool clean"))
        let data = try JSONEncoder().encode(rule)
        #expect(try JSONDecoder().decode(Rule.self, from: data) == rule)

        let minimal = #"{"id":"m","title":"M","owner":"O","group":"logs","tier":"safe","why":"w","recreates":"r"}"#
        let decoded = try JSONDecoder().decode(Rule.self, from: Data(minimal.utf8))
        #expect(decoded.method == .direct)
        #expect(decoded.conditions.git == .none)
        #expect(decoded.module == .systemJunk)
    }

    @Test func blockedItemsAreNotSelectable() {
        var item = ScanItem(url: URL(fileURLWithPath: "/tmp/x"), title: "x", size: ByteCount(1), tier: .safe,
                            ruleID: "r", group: .appCaches, owner: "App")
        #expect(item.isSelectable)
        item.blocked = .appRunning("App")
        #expect(!item.isSelectable)
        #expect(item.blocked?.label == "Quit App to include")
    }

    @Test func everyGroupHasAModuleAndWords() {
        for g in RuleGroup.allCases {
            #expect(!g.title.isEmpty && !g.stepTitle.isEmpty && !g.symbol.isEmpty)
        }
        #expect(RuleGroup.simulators.module == .developerAI)
        #expect(RuleGroup.trash.module == .systemJunk)
    }
}
