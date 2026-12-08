import CleanerCore
import Darwin
import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

/// The cache finders that work by shape (removed apps, Chromium and Electron apps, sandboxed
/// apps, Your call), each against a fake home with look-alikes that must stay.
@Suite("Cache finders against fixtures")
struct CacheFinderTests {
    static let catalog = try! RuleCatalog.bundled()
    func rule(_ id: String) throws -> Rule { try #require(Self.catalog.rule(id: id)) }

    func byName(_ summary: ScanSummary) -> [String: ScanItem] {
        Dictionary(summary.items.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Removed apps

    @Test func removedAppCachesNeedAGoneAppThatLeftSettings() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/com.gone.editor")
        try home.file(home.home.appendingPathComponent("Library/Preferences/com.gone.editor.plist"), bytes: 10)
        // Look-alikes that stay.
        try home.folder("Library/Caches/com.example.notes")          // installed
        try home.folder("Library/Caches/com.example.notes.helper")   // a helper of an installed app
        try home.file(home.home.appendingPathComponent("Library/Preferences/com.example.notes.helper.plist"), bytes: 10)
        try home.folder("Library/Caches/com.nohint.tool")            // no sign it was ever an app
        try home.folder("Library/Caches/com.apple.gone")             // Apple's
        try home.file(home.home.appendingPathComponent("Library/Preferences/com.apple.gone.plist"), bytes: 10)
        try home.folder("Library/Caches/com.known.elsewhere")        // Launch Services knows it
        try home.file(home.home.appendingPathComponent("Library/Preferences/com.known.elsewhere.plist"), bytes: 10)
        try home.folder("Library/Caches/com.running.tool")           // running
        try home.file(home.home.appendingPathComponent("Library/Preferences/com.running.tool.plist"), bytes: 10)
        try home.folder("Library/Caches/io.sentry")                  // not a bundle id
        try home.folder("Library/Caches/Google")

        var ctx = home.context(running: ["com.running.tool": "Tool"], apps: ["com.example.notes": "Notes"])
        ctx.isKnownApp = { $0 == "com.known.elsewhere" }
        let items = byName(try await scan([try rule("system.removed-app-caches")], ctx))
        #expect(Set(items.keys) == ["com.gone.editor"])
        let gone = try #require(items["com.gone.editor"])
        #expect(gone.isSelectable && gone.tier == .safe && gone.group == .removedAppCaches)
        #expect(gone.title == "Editor cache")
    }

    @Test func nothingCountsAsRemovedByDefault() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/com.gone.editor")
        try home.file(home.home.appendingPathComponent("Library/Preferences/com.gone.editor.plist"), bytes: 10)
        let summary = try await scan([try rule("system.removed-app-caches")], home.context())
        #expect(summary.items.isEmpty)
    }

    // MARK: Chromium and Electron apps

    @discardableResult
    func chromiumApp(_ home: FakeHome, _ name: String, markers: Bool = true) throws -> URL {
        let dir = home.home.appendingPathComponent("Library/Application Support/\(name)")
        try home.folder("Library/Application Support/\(name)/Cache/Cache_Data")
        try home.folder("Library/Application Support/\(name)/Code Cache/js")
        try home.folder("Library/Application Support/\(name)/GPUCache")
        try home.folder("Library/Application Support/\(name)/Service Worker/CacheStorage/abc")
        // The person's data, which is never a member.
        try home.folder("Library/Application Support/\(name)/Local Storage/leveldb")
        try home.folder("Library/Application Support/\(name)/IndexedDB/https_app_0.indexeddb.leveldb")
        try home.folder("Library/Application Support/\(name)/Service Worker/Database")
        try home.file(dir.appendingPathComponent("Session Storage/000003.log"), bytes: 10)
        if markers {
            try home.file(dir.appendingPathComponent("Local State"), bytes: 10)
            try home.file(dir.appendingPathComponent("Preferences"), bytes: 10)
        }
        return dir
    }

    @Test func webCachesTakeOnlyChromiumCacheFolders() async throws {
        let home = try FakeHome()
        let chat = try chromiumApp(home, "Chatter")
        try chromiumApp(home, "NotChromium", markers: false)
        try chromiumApp(home, "BraveSoftware")   // a browser profile: never looked into
        try chromiumApp(home, "Stranger")        // no app has this name: Your call
        var ctx = home.context()
        ctx.appForFolder = { ["Chatter": ("com.example.chatter", "Chatter")][$0] }
        let items = byName(try await scan([try rule("apps.web-caches")], ctx))
        #expect(Set(items.keys) == ["Chatter"])
        let item = try #require(items["Chatter"])
        #expect(item.isSelectable && item.tier == .safe)
        #expect(Set(item.members.map { $0.path.replacingOccurrences(of: chat.path + "/", with: "") })
                == ["Cache", "Code Cache", "GPUCache", "Service Worker/CacheStorage"])
        #expect(item.ownerBundleID == "com.example.chatter")
    }

    @Test func webCachesWaitForTheirApp() async throws {
        let home = try FakeHome()
        try chromiumApp(home, "Chatter")
        let locked = try chromiumApp(home, "Locked")
        let stale = try chromiumApp(home, "Stale")
        // Chromium's lock while it runs: host-pid. This test's own pid is alive.
        try FileManager.default.createSymbolicLink(atPath: locked.appendingPathComponent("SingletonLock").path,
                                                   withDestinationPath: "mac.local-\(getpid())")
        try FileManager.default.createSymbolicLink(atPath: stale.appendingPathComponent("SingletonLock").path,
                                                   withDestinationPath: "mac.local-999999")
        var ctx = home.context(running: ["com.example.chatter": "Chatter"])
        ctx.appForFolder = { ["Chatter": ("com.example.chatter", "Chatter"), "Locked": ("com.example.locked", "Locked"),
                              "Stale": ("com.example.stale", "Stale")][$0] }
        let items = byName(try await scan([try rule("apps.web-caches")], ctx))
        #expect(items["Chatter"]?.blocked == .appRunning("Chatter"))
        #expect(items["Locked"]?.blocked == .appRunning("Locked"))
        #expect(items["Stale"]?.isSelectable == true)
    }

    @Test func unknownAndSlowWebCachesAreYourCall() async throws {
        let home = try FakeHome()
        try chromiumApp(home, "Stranger")
        try chromiumApp(home, "Figma")
        try chromiumApp(home, "Chatter")
        var ctx = home.context()
        ctx.appForFolder = { ["Chatter": ("com.example.chatter", "Chatter"), "Figma": ("com.figma.Desktop", "Figma")][$0] }
        let safe = byName(try await scan([try rule("apps.web-caches")], ctx))
        let yours = byName(try await scan([try rule("apps.caches-your-call")], ctx))
        #expect(Set(safe.keys) == ["Chatter"])
        #expect(Set(yours.keys) == ["Stranger", "Figma"])
        #expect(yours.values.allSatisfy { $0.tier == .review && $0.method.kind == .trash })
        #expect(yours["Figma"]?.detail.contains("download again") == true)
    }

    @Test func rulesThatNameAnAppFolderKeepIt() async throws {
        let home = try FakeHome()
        try chromiumApp(home, "Claude")
        let rules = [try rule("apps.web-caches"), try rule("claude.web-caches")]
        var ctx = home.context()
        ctx.appForFolder = { ["Claude": ("com.anthropic.claudefordesktop", "Claude")][$0] }
        let summary = try await scan(rules, ctx)
        #expect(!summary.items.contains { $0.ruleID == "apps.web-caches" })
        #expect(summary.items.contains { $0.ruleID == "claude.web-caches" })
    }

    // MARK: Sandboxed apps

    @Test func sandboxCachesNeedFullDiskAccess() async throws {
        let home = try FakeHome()
        let caches = "Library/Containers/com.example.sandboxed/Data/Library/Caches"
        try home.folder(caches + "/com.example.sandboxed")
        try home.folder(caches + "/WebKit")
        try home.folder("Library/Containers/com.example.sandboxed/Data/Documents/mine")  // the app's data
        try home.folder("Library/Containers/com.apple.Notes/Data/Library/Caches/notes")   // never-touch
        try home.folder("Library/Containers/com.apple.weather/Data/Library/Caches/w")     // Apple's
        try home.folder("Library/Containers/net.whatsapp.WhatsApp/Data/Library/Caches/media")
        // A container whose Caches is a link to somewhere else.
        try home.folder("Elsewhere/stuff")
        try FileManager.default.createDirectory(at: home.home.appendingPathComponent("Library/Containers/com.example.linked/Data/Library"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.home.appendingPathComponent("Library/Containers/com.example.linked/Data/Library/Caches"),
                                                   withDestinationURL: home.home.appendingPathComponent("Elsewhere"))

        var ctx = home.context(apps: ["com.example.sandboxed": "Sandboxed"])
        #expect(try await scan([try rule("apps.sandbox-caches")], ctx).items.isEmpty)

        ctx.fullDiskAccess = true
        let summary = try await scan([try rule("apps.sandbox-caches")], ctx)
        #expect(summary.items.count == 1)
        let item = try #require(summary.items.first)
        #expect(item.title == "Sandboxed cache" && item.isSelectable)
        #expect(Set(item.members.map(\.lastPathComponent)) == ["com.example.sandboxed", "WebKit"])
        #expect(item.members.allSatisfy { $0.path.contains("/Data/Library/Caches/") })

        let yours = try await scan([try rule("apps.caches-your-call")], ctx)
        #expect(yours.items.map(\.ownerBundleID) == ["net.whatsapp.WhatsApp"])
    }

    // MARK: Your call

    @Test func unknownFoldersAndSlowCachesAreYourCall() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/node-gyp")                // no app names it
        try home.folder("Library/Caches/CloudKit")                // macOS's own
        try home.folder("Library/Caches/Homebrew")                // a rule names it
        try home.folder("Library/Caches/com.spotify.client")      // installed, slow to come back
        try home.folder("Library/Caches/com.example.notes")       // installed, Safe
        try home.folder("Library/Caches/com.example.notes.agent") // part of an installed app
        try home.folder("Library/Caches/com.apple.Safari")        // Apple's
        try home.folder("Library/Caches/Typefix")                 // the running app of that name
        let ctx = home.context(running: ["com.example.typefix": "Typefix"],
                               apps: ["com.spotify.client": "Spotify", "com.example.notes": "Notes"])
        let rules = [try rule("apps.caches-your-call"), try rule("homebrew.cache"), try rule("system.app-caches")]
        let summary = try await scan(rules, ctx)
        let yours = byName(ScanSummary(items: summary.items.filter { $0.ruleID == "apps.caches-your-call" },
                                       diagnostics: summary.diagnostics, duration: 0, finishedAt: .now, wasCancelled: false))
        #expect(Set(yours.keys) == ["node-gyp", "com.spotify.client", "com.example.notes.agent", "Typefix"], "\(yours.keys.sorted())")
        #expect(yours["Typefix"]?.blocked == .appRunning("Typefix"))
        #expect(yours["com.spotify.client"]?.detail.contains("download again") == true)
        let safe = summary.items.filter { $0.ruleID == "system.app-caches" }.map(\.url.lastPathComponent)
        #expect(safe == ["com.example.notes"])
    }

    // MARK: Age

    @Test func appCachesInUseTodayWait() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/com.example.notes")
        try home.folder("Library/Caches/com.example.fresh", date: Date())
        let ctx = home.context(apps: ["com.example.notes": "Notes", "com.example.fresh": "Fresh"])
        let items = byName(try await scan([try rule("system.app-caches")], ctx))
        #expect(items["com.example.notes"]?.isSelectable == true)
        if case .tooRecent = items["com.example.fresh"]?.blocked {} else { Issue.record("a cache written today should wait") }
    }

    /// One age per kind, written in the rule file: app caches a day, logs a week.
    @Test func eachKindHasItsAge() throws {
        for id in ["system.app-caches", "system.removed-app-caches", "apps.web-caches", "apps.sandbox-caches",
                   "apps.caches-your-call", "browser.chrome-cache", "browser.firefox-cache"] {
            #expect(try rule(id).conditions.minimumAgeDays == 1, "\(id)")
        }
        for id in ["system.user-logs", "claude.logs", "vscode.logs", "cursor.logs"] {
            #expect(try rule(id).conditions.minimumAgeDays == 7, "\(id)")
        }
    }

    @Test func browserProfilesStayOutOfBrowserCacheRules() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/Google/Chrome/Default/Cache")
        try home.folder("Library/Application Support/Google/Chrome/Default/Cache")
        let summary = try await scan([try rule("browser.chrome-cache")], home.context())
        #expect(summary.items.flatMap(\.members).map(\.path).allSatisfy { $0.contains("/Library/Caches/Google/Chrome/") })
        #expect(summary.items.count == 1)
    }
}
