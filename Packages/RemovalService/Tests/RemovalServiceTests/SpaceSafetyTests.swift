import CleanerCore
import Foundation
import RuleCatalog
import Testing
@testable import RemovalService

@Suite("Space Map marks")
struct SpaceSafetyTests {
    let home = URL(fileURLWithPath: "/Users/someone")

    func safety() throws -> SpaceSafety {
        SpaceSafety(home: home, catalog: try RuleCatalog.bundled(), userCacheDir: nil)
    }

    /// Smart Scan checks each app cache (its app closed, caches some apps cannot rebuild left
    /// out); the Space Map cannot, so it never calls them Safe on its own.
    @Test func appCachesStayYourCallAndSayWhy() throws {
        let v = try safety().verdict(for: home.appendingPathComponent("Library/Caches/com.example.app"))
        #expect(v.mark == .yourCall)
        #expect(v.reason.contains("extra conditions"))
        let inside = try safety().verdict(for: home.appendingPathComponent("Library/Caches/com.example.app/data/blob"))
        #expect(inside.mark == .yourCall)
    }

    @Test func protectedThingsHaveNoWayOut() throws {
        let s = try safety()
        for rel in ["", "Documents", "Desktop", "Library", "Library/Keychains", ".ssh/id_rsa", "Library/Mail"] {
            #expect(s.verdict(for: rel.isEmpty ? home : home.appendingPathComponent(rel)).mark == .protected, "\(rel)")
        }
        #expect(s.verdict(for: URL(fileURLWithPath: "/System/Library")).mark == .protected)
        #expect(s.verdict(for: URL(fileURLWithPath: "/Users/other/Movies/a.mov")).mark == .protected)
    }

    @Test func ownFilesAreYourCall() throws {
        let s = try safety()
        #expect(s.verdict(for: home.appendingPathComponent("Movies/Trip.mov")).mark == .yourCall)
        #expect(s.verdict(for: home.appendingPathComponent("Downloads/Xcode.xip")).mark == .yourCall)
        #expect(s.verdict(for: home.appendingPathComponent("Library/Application Support/SomeApp")).mark != .safe)
    }

    @Test func logsWithAnAgeRuleAreYourCallAndExcludedOnesNeverSafe() throws {
        let s = try safety()
        // App logs only go after a week untouched; the map cannot see that, so it is your call.
        #expect(s.verdict(for: home.appendingPathComponent("Library/Logs/SomeApp")).mark == .yourCall)
        #expect(s.verdict(for: home.appendingPathComponent("Library/Logs/DiagnosticReports")).mark != .safe)
    }
}
