import CleanerCore
import Foundation
import Testing
@testable import RuleCatalog

@Suite("RuleCatalog")
struct RuleCatalogTests {
    @Test func bundledCatalogLoadsAndIsWellFormed() throws {
        let catalog = try RuleCatalog.bundled()
        #expect(catalog.rules.count >= 30)
        for rule in catalog.rules {
            #expect(rule.tier != .personal, "\(rule.id)")
            #expect(!rule.why.isEmpty && !rule.recreates.isEmpty, "\(rule.id)")
            // Review items never disappear for good without a second look.
            if rule.tier == .review { #expect(rule.method.kind != .direct, "\(rule.id) is review but removes directly") }
        }
        let ids = Set(catalog.rules.map(\.id))
        for expected in ["xcode.derived-data", "simulators.runtimes", "projects.build-folders", "system.trash",
                         "leftovers.claude-json-temp", "claude.vm-bundle", "worktrees.agents"] {
            #expect(ids.contains(expected), "\(expected) missing")
        }
        // Runtimes are disk images: only simctl may touch them.
        #expect(catalog.rule(id: "simulators.runtimes")?.method.command?.hasPrefix("xcrun simctl runtime delete") == true)
    }

    @Test func personalTierIsRejected() throws {
        let folder = try #require(Bundle.module.url(forResource: "Fixtures/bad", withExtension: nil))
        #expect(throws: RuleCatalogError.self) { try RuleCatalog.load(from: folder) }
    }

    @Test func badRulesAreRejected() {
        func rule(_ path: String, provider: String? = nil) -> Rule {
            Rule(id: "t", title: "t", owner: "o", group: .logs, tier: .safe, paths: path.isEmpty ? [] : [path],
                 provider: provider, why: "w", recreates: "r")
        }
        for path in ["relative/x", "~/a/../Documents", "~/a/**/b", "~/", "/", "~/./a"] {
            #expect(throws: RuleCatalogError.self, "\(path)") { try RuleCatalog(rules: [rule(path)]) }
        }
        #expect(throws: RuleCatalogError.self) { try RuleCatalog(rules: [rule("", provider: nil)]) }
        #expect(throws: RuleCatalogError.self) { try RuleCatalog(rules: [rule("", provider: "rmEverything")]) }
        #expect(throws: RuleCatalogError.duplicateID("t")) { try RuleCatalog(rules: [rule("~/a/b"), rule("~/b/c")]) }
    }
}

@Suite("PathExpander")
struct PathExpanderTests {
    let fm = FileManager.default

    func makeHome() throws -> URL {
        let home = fm.temporaryDirectory.appendingPathComponent("macnolia-expand-\(UUID().uuidString)")
        for d in ["Library/Caches/com.a.ShipIt", "Library/Caches/com.b/org.sparkle-project.Sparkle", "Library/Caches/com.c",
                  "Library/Logs/DiagnosticReports", "Library/Logs/App1", ".hidden/x"] {
            try fm.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        fm.createFile(atPath: home.appendingPathComponent(".claude.json.tmp.123.abc").path, contents: Data())
        fm.createFile(atPath: home.appendingPathComponent(".claude.json.tmp.weird").path, contents: Data())
        try fm.createSymbolicLink(at: home.appendingPathComponent("Library/Caches/link.ShipIt"),
                                  withDestinationURL: home.appendingPathComponent(".hidden"))
        return home
    }

    @Test func globsWithinComponents() throws {
        let home = try makeHome()
        defer { try? fm.removeItem(at: home) }
        let e = PathExpander(home: home, userCacheDir: nil)
        #expect(e.expand("~/Library/Caches/*.ShipIt").matches.map(\.lastPathComponent) == ["com.a.ShipIt"])
        #expect(e.expand("~/Library/Caches/*/org.sparkle-project.Sparkle").matches.count == 1)
        #expect(e.expand("~/Library/Logs/*", exclude: ["DiagnosticReports"]).matches.map(\.lastPathComponent) == ["App1"])
    }

    @Test func nameRegexAndHiddenFiles() throws {
        let home = try makeHome()
        defer { try? fm.removeItem(at: home) }
        let e = PathExpander(home: home, userCacheDir: nil)
        let r = e.expand("~/.claude.json.tmp.*", nameRegex: #"^\.claude\.json\.tmp\.[0-9]+\.[0-9a-f]+$"#)
        #expect(r.matches.map(\.lastPathComponent) == [".claude.json.tmp.123.abc"])
        // `*` alone never matches dot files.
        #expect(!e.expand("~/*").matches.contains { $0.lastPathComponent.hasPrefix(".") })
    }

    @Test func symlinksAreNeverMatched() throws {
        let home = try makeHome()
        defer { try? fm.removeItem(at: home) }
        let e = PathExpander(home: home, userCacheDir: nil)
        #expect(!e.expand("~/Library/Caches/*.ShipIt").matches.contains { $0.lastPathComponent == "link.ShipIt" })
        #expect(e.expand("~/Library/Caches/link.ShipIt").matches.isEmpty)
    }

    @Test func userCacheToken() throws {
        let home = try makeHome()
        defer { try? fm.removeItem(at: home) }
        let e = PathExpander(home: home, userCacheDir: home.appendingPathComponent("Library"))
        #expect(e.expand("{userCache}/Caches/com.c").matches.count == 1)
        #expect(PathExpander(home: home, userCacheDir: nil).expand("{userCache}/Caches").matches.isEmpty)
        #expect(PathExpander.systemUserCacheDir() != nil)
    }
}
