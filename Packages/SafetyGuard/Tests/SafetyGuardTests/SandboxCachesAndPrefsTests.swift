import Foundation
import Testing
@testable import SafetyGuard

/// Two narrow openings approved on 27 November 2026: databases inside a sandboxed app's
/// own Caches folder count as cache, and an uninstalled app's own preference files may go.
@Suite("SafetyGuard: sandbox caches and app preferences")
struct SandboxCachesAndPrefsTests {
    let home = URL(fileURLWithPath: "/Users/tester")
    func p(_ rel: String) -> URL { home.appendingPathComponent(rel) }

    @Test func aDatabaseInAContainersCachesIsCache() {
        let db = p("Library/Containers/com.example.app/Data/Library/Caches/com.example.app/Cache.db")
        #expect(SafetyGuard.protection(for: db, home: home) == nil)
        #expect(SafetyGuard.protection(for: p("Library/Containers/com.example.app/Data/Library/Caches/x.sqlite-wal"), home: home) == nil)
    }

    @Test func aDatabaseElsewhereInAContainerIsStillRefused() {
        for rel in ["Library/Containers/com.example.app/Data/Library/Application Support/store.sqlite",
                    "Library/Containers/com.example.app/Data/Documents/notes.db",
                    "Library/Containers/com.example.app/Data/Library/CachesX/a.db",
                    "Library/Containers/com.example.app/Library/Caches/a.db",
                    "Library/Group Containers/group.com.example/Library/Caches/a.db",
                    "Documents/Library/Containers/x/Data/Library/Caches/a.db"] {
            #expect(SafetyGuard.protection(for: p(rel), home: home) != nil, "\(rel)")
        }
    }

    @Test func credentialsInAContainersCachesAreStillRefused() {
        #expect(SafetyGuard.protection(for: p("Library/Containers/com.example.app/Data/Library/Caches/id_rsa"), home: home) != nil)
    }

    @Test func theInsideCheckerAgreesForContainerCaches() {
        let top = p("Library/Containers/com.example.app/Data/Library/Caches")
        let checker = SafetyGuard.InsideChecker(top: top, home: home)
        #expect(checker.reason(parent: "com.example.app", name: "Cache.db") == nil)
        let outer = SafetyGuard.InsideChecker(top: p("Library/Containers/com.example.app"), home: home)
        #expect(outer.reason(parent: "Data/Library/Caches", name: "Cache.db") == nil)
        #expect(outer.reason(parent: "Data/Library/Application Support", name: "store.sqlite") != nil)
    }

    @Test func anAppsOwnPreferenceFilesAreItsOwn() {
        let id = "com.example.app"
        #expect(SafetyGuard.isOwnPreferenceFile(p("Library/Preferences/com.example.app.plist"), bundleID: id, home: home))
        #expect(SafetyGuard.isOwnPreferenceFile(p("Library/Preferences/com.example.app.helper.plist"), bundleID: id, home: home))
        #expect(SafetyGuard.isOwnPreferenceFile(p("Library/Preferences/ByHost/com.example.app.ABC-123.plist"), bundleID: id, home: home))
    }

    @Test func otherPreferenceFilesAreRefused() {
        let id = "com.example.app"
        let refused = ["Library/Preferences/com.example.application.plist",   // another app, loose prefix
                       "Library/Preferences/com.other.app.plist",             // another app
                       "Library/Preferences/com.apple.finder.plist",          // Apple's
                       "Library/Preferences",                                 // the folder itself
                       "Library/Preferences/com.example.app.plist/x",         // not a plain name
                       "Library/Preferences/sub/com.example.app.plist",       // not in Preferences
                       "Documents/com.example.app.plist",
                       "Library/Preferences/com.example.app.plist.bak"]
        for rel in refused { #expect(!SafetyGuard.isOwnPreferenceFile(p(rel), bundleID: id, home: home), "\(rel)") }
        #expect(!SafetyGuard.isOwnPreferenceFile(p("Library/Preferences/com.apple.finder.plist"), bundleID: "com.apple.finder", home: home))
        #expect(!SafetyGuard.isOwnPreferenceFile(p("Library/Preferences/example.plist"), bundleID: "example", home: home))
        #expect(!SafetyGuard.isOwnPreferenceFile(p("Library/Preferences/a..b.plist"), bundleID: "a..b", home: home))
    }

    @Test func preferencesStayProtectedInTheGeneralCheck() {
        // The opening is only through isOwnPreferenceFile; the general answer does not change.
        #expect(SafetyGuard.protection(for: p("Library/Preferences/com.example.app.plist"), home: home) != nil)
    }
}
