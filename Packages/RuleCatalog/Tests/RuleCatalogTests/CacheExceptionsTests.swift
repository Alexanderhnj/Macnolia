import Foundation
import Testing
@testable import RuleCatalog

@Suite("Cache exception list")
struct CacheExceptionsTests {
    @Test func theShippedListLoadsAndEveryEntrySaysWhy() throws {
        let list = CacheExceptions.bundled
        #expect(list.apps.count >= 5)
        #expect(list.systemNames.count >= 5)
        #expect(list.apps.allSatisfy { !$0.reason.isEmpty } && list.systemNames.allSatisfy { !$0.reason.isEmpty })
    }

    @Test func matchesTheAppAndItsHelpersOnly() {
        let list = CacheExceptions(apps: [.init(match: "com.spotify.client", reason: "r")])
        #expect(list.reason(for: "com.spotify.client") == "r")
        #expect(list.reason(for: "COM.Spotify.Client.helper") == "r")
        #expect(list.reason(for: "com.spotify.clientx") == nil)
        #expect(list.reason(for: "com.spotify") == nil)
    }

    @Test func anEntryWithoutAReasonIsRefused() {
        let data = Data(#"{"apps":[{"match":"com.x.y","reason":""}],"systemNames":[]}"#.utf8)
        #expect(throws: RuleCatalogError.self) { try CacheExceptions.decode(data) }
    }
}
