import Foundation
import Testing
@testable import SafetyGuard

/// The name-by-name check must refuse whatever the full path check refuses, for every entry a
/// top-down walk reaches.
@Suite("SafetyGuard: inside checker")
struct InsideCheckerTests {
    static let home = URL(fileURLWithPath: "/Users/tester")

    static let names = [
        "a", "Cache", "objects", ".git", "Cookies", "Local Storage", "IndexedDB", "databases", ".env", ".env.local",
        "cacert.pem", "server.KEY", "id_rsa", "credentials", "Data.sqlite", "x.db", "Photos.photoslibrary",
        "Report.pages", "node_modules", "Documents", "Library", "Caches", "Préférences", "ÉCOLE.DB", "lib",
        "config", ".ssh", "Login Data", "notes.txt", "Keychains",
    ]

    static let tops = [
        "Library/Caches/com.example.app", "Library/Caches/org.swift.swiftpm", ".npm/_npx", ".cache/uv",
        "Library/Developer/Xcode/DerivedData/App-abc", ".cargo/registry/src", "Library/Application Support/Code/Cache",
        "Developer/shop/node_modules", ".local", "Library/Application Support", "Library",
    ]

    /// Walks every path up to three levels below each top, as a walk would, and compares:
    /// a refusal by the full check is never missed by the inside checker, given the folders
    /// above were let through.
    @Test func neverMoreLenientThanTheFullCheck() {
        var compared = 0
        for topRel in Self.tops {
            let top = Self.home.appendingPathComponent(topRel)
            let checker = SafetyGuard.InsideChecker(top: top, home: Self.home)
            var rng = SystemRandomNumberGenerator()
            for _ in 0..<400 {
                let depth = Int.random(in: 1...4, using: &rng)
                let parts = (0..<depth).map { _ in Self.names.randomElement(using: &rng)! }
                var parent = ""
                var refusedAbove = false
                for name in parts {
                    let full = SafetyGuard.protection(for: top.appendingPathComponent(parent.isEmpty ? name : parent + "/" + name), home: Self.home)
                    let fast = checker.reason(parent: parent, name: name)
                    compared += 1
                    if full != nil, !refusedAbove {
                        #expect(fast != nil, "\(topRel)/\(parent)/\(name): full \(full!) but inside checker none")
                    }
                    // Same answer exactly wherever nothing above was refused.
                    if !refusedAbove { #expect(fast?.kind == full?.kind, "\(topRel)/\(parent)/\(name)") }
                    if fast != nil || full != nil { refusedAbove = true }
                    parent = parent.isEmpty ? name : parent + "/" + name
                }
            }
        }
        #expect(compared > 3000)
    }

    @Test func databasesUnderCacheRootsAreFine() {
        let checker = SafetyGuard.InsideChecker(top: Self.home.appendingPathComponent("Library/Caches/com.x"), home: Self.home)
        #expect(checker.reason(parent: "a", name: "Cache.db") == nil)
        let other = SafetyGuard.InsideChecker(top: Self.home.appendingPathComponent(".cache/uv"), home: Self.home)
        #expect(other.reason(parent: "a", name: "Cache.db")?.kind == .database)
    }

    @Test func protectedPlacesInsideTheTopAreFound() {
        let checker = SafetyGuard.InsideChecker(top: Self.home.appendingPathComponent("Library/Application Support"), home: Self.home)
        #expect(checker.reason(parent: "", name: "Macnolia")?.kind == .personalLocation)
        #expect(checker.reason(parent: "Google/Chrome", name: "Default")?.kind == .personalLocation)
        #expect(checker.reason(parent: "", name: "SomeApp") == nil)
    }

    @Test func caseAndAccentsFoldLikeTheFullCheck() {
        let checker = SafetyGuard.InsideChecker(top: Self.home.appendingPathComponent(".npm/_npx"), home: Self.home)
        #expect(checker.reason(parent: "x", name: ".GIT")?.kind == .protectedName)
        #expect(checker.reason(parent: "x", name: "Cookies")?.kind == .protectedName)
        #expect(checker.reason(parent: "x", name: "E\u{301}cole.KEY")?.kind == .credential)
    }

    @Test func aProtectedTopIsCheckedInFull() {
        let checker = SafetyGuard.InsideChecker(top: Self.home.appendingPathComponent("Documents"), home: Self.home)
        #expect(checker.reason(parent: "", name: "a.txt")?.kind == .personalLocation)
    }
}
