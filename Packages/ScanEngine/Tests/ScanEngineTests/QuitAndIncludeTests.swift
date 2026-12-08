import CleanerCore
import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

/// A pretend running app: no real app is ever asked to quit by these tests.
@MainActor
final class FakeApp: QuittableApp {
    let bundleIdentifier: String?
    let localizedName: String?
    var isTerminated = false
    var asked = 0
    let quitsWhenAsked: Bool

    init(_ id: String, _ name: String, quits: Bool = true) {
        bundleIdentifier = id
        localizedName = name
        quitsWhenAsked = quits
    }

    func terminate() -> Bool {
        asked += 1
        if quitsWhenAsked { isTerminated = true }
        return quitsWhenAsked
    }
}

@Suite("Quit and Include")
@MainActor
struct QuitAndIncludeTests {
    func quitter(_ apps: [FakeApp]) -> AppQuitter {
        AppQuitter(running: { apps }, pause: { _ in }, ownBundleID: "app.macnolia.Macnolia")
    }

    @Test func asksTheOwnerToQuitAndWaits() async {
        let chat = FakeApp("com.example.chat", "Chat")
        let other = FakeApp("com.example.other", "Other")
        let outcome = await quitter([chat, other]).quit(bundleIDs: ["com.example.chat"], name: "Chat")
        #expect(outcome == .quit(["Chat"]))
        #expect(chat.asked == 1 && other.asked == 0)
    }

    @Test func anAppThatStaysOpenIsReported() async {
        let busy = FakeApp("com.example.busy", "Busy", quits: false)
        let outcome = await quitter([busy]).quit(bundleIDs: ["com.example.busy"], name: nil, timeout: .seconds(1))
        #expect(outcome == .stillOpen("Busy"))
        #expect(busy.asked == 1)  // asked once, never forced
    }

    @Test func findsTheAppByNameWhenItHasNoKnownID() async {
        let discord = FakeApp("com.hnc.Discord", "Discord")
        #expect(await quitter([discord]).quit(bundleIDs: [], name: "discord") == .quit(["Discord"]))
    }

    @Test func neverFinderOrItself() async {
        let finder = FakeApp("com.apple.finder", "Finder")
        let me = FakeApp("app.macnolia.Macnolia", "Macnolia")
        #expect(await quitter([finder, me]).quit(bundleIDs: ["com.apple.finder", "app.macnolia.Macnolia"], name: "Finder") == .notRunning)
        #expect(finder.asked == 0 && me.asked == 0)
    }

    /// After the app quit, only that item is found and checked again, now unlocked.
    @Test func theItemIsCheckedAgainOnItsOwn() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/com.example.chat")
        try home.folder("Library/Caches/com.example.notes")
        let rule = try #require(try RuleCatalog.bundled().rule(id: "system.app-caches"))
        let apps = ["com.example.chat": "Chat", "com.example.notes": "Notes"]
        let before = try await scan([rule], home.context(running: ["com.example.chat": "Chat"], apps: apps))
        let locked = try #require(before.items.first { $0.url.lastPathComponent == "com.example.chat" })
        #expect(locked.blocked == .appRunning("Chat"))

        let after = ScanCoordinator(catalog: try RuleCatalog(rules: [rule]), context: home.context(apps: apps))
        let fresh = try #require(await after.evaluate(itemID: locked.id, ruleID: locked.ruleID))
        #expect(fresh.id == locked.id && fresh.isSelectable)
        #expect(await after.evaluate(itemID: "system.app-caches|/nowhere", ruleID: "system.app-caches") == nil)
    }
}
