import CleanerCore
import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

/// Cleaning acts only on paths whose identity the scan recorded, so every item must carry one
/// per member, read without following links.
@Suite("Scan identities")
struct IdentityTests {
    @Test func everyScannedMemberCarriesItsIdentity() async throws {
        let catalog = try RuleCatalog.bundled()
        let rules = ["system.user-logs", "swiftpm.cache"].compactMap(catalog.rule(id:))
        let home = try FakeHome()
        try home.folder("Library/Logs/ExampleApp")
        try home.folder("Library/Logs/OtherApp")
        try home.folder("Library/Caches/org.swift.swiftpm")
        let summary = try await scan(rules, home.context())
        #expect(summary.items.count == 2)
        for item in summary.items {
            let ids = try #require(item.memberIdentities)
            #expect(ids.count == item.members.count)
            for (member, id) in zip(item.members, ids) {
                #expect(id == FileIdentity.of(member))
                #expect(id?.isDirectory == true)
            }
        }
    }
}
