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
        #expect(Set(yours.keys) == ["node-gyp", "com.spotify.client", "Typefix"], "\(yours.keys.sorted())")
        #expect(yours["Typefix"]?.blocked == .appRunning("Typefix"))
        #expect(yours["com.spotify.client"]?.detail.contains("download again") == true)
        let safe = summary.items.filter { $0.ruleID == "system.app-caches" }
        #expect(Set(safe.map(\.url.lastPathComponent)) == ["com.example.notes", "com.example.notes.agent"])
        #expect(safe.first { $0.url.lastPathComponent == "com.example.notes.agent" }?.ownerBundleID == "com.example.notes")
    }

    /// The cache of a closed app goes whatever its age, by bundle id, by helper or by name; while
    /// the app (or the app a helper belongs to) is open it waits.
    @Test func closedAppsCachesDoNotWait() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/com.example.fresh", date: Date())
        try home.folder("Library/Caches/Sketchy", date: Date())
        try home.folder("Library/Caches/com.example.open.helper")
        var ctx = home.context(running: ["com.example.open": "Open"], apps: ["com.example.fresh": "Fresh", "com.example.open": "Open"])
        ctx.appForFolder = { ["Sketchy": ("com.example.sketchy", "Sketchy")][$0] }
        let items = byName(try await scan([try rule("system.app-caches")], ctx))
        #expect(items["com.example.fresh"]?.isSelectable == true)
        #expect(items["Sketchy"]?.isSelectable == true && items["Sketchy"]?.title == "Sketchy cache")
        #expect(items["com.example.open.helper"]?.blocked == .appRunning("Open"))
    }

    // MARK: Tagged, idle and temporary

    /// `/var` is a system link into `/private`; paths are compared the way the expander writes them.
    func real(_ url: URL) -> String { PathExpander.canonicalSystemAliases(url.path) }

    static let tag = Data("Signature: 8a477f597d28d172789f06886806bc55\n# made by a tool\n".utf8)

    /// A folder with a valid tag, everything in it dated `date`.
    @discardableResult
    func tagged(_ home: FakeHome, _ rel: String, date: Date = FakeHome.old, tag: Data = CacheFinderTests.tag) throws -> URL {
        let url = try home.folder(rel, date: date)
        let file = url.appendingPathComponent("CACHEDIR.TAG")
        try tag.write(to: file)
        try home.touch(file, date)
        try home.touch(url, date)
        return url
    }

    /// The bug that hid 21 GB: one DerivedData folder inside a cache folder made everything else
    /// in it disappear. Each part is now offered by the rule that knows it, and only once.
    @Test func aBuildFolderInsideACacheNoLongerHidesTheRest() async throws {
        let home = try FakeHome()
        let derived = try home.folder("Library/Caches/my-build/derived")
        try home.file(derived.appendingPathComponent("info.plist"), bytes: 10)
        try home.folder("Library/Caches/my-build/derived/Build")
        try home.folder("Library/Caches/my-build/derived/Logs")
        let swiftpm = try tagged(home, "Library/Caches/my-build/kit")
        let rest = try home.folder("Library/Caches/my-build/odds")
        let rules = [try rule("xcode.derived-data"), try rule("caches.tagged"), try rule("caches.idle"), try rule("apps.caches-your-call")]
        let summary = try await scan(rules, home.context())
        let found = Dictionary(grouping: summary.items.flatMap { item in item.members.map { (real($0), item.ruleID) } }, by: \.0).mapValues { $0.map(\.1) }
        #expect(found == [real(derived): ["xcode.derived-data"], real(swiftpm): ["caches.tagged"], real(rest): ["apps.caches-your-call"]], "\(found)")
        #expect(summary.items.allSatisfy { $0.isSelectable })
    }

    @Test func onlyARealTagCounts() async throws {
        let home = try FakeHome()
        let good = try tagged(home, "Library/Caches/tool/scratch")
        try tagged(home, "Library/Caches/tool/fresh", date: Date())                       // in use
        try tagged(home, "Library/Caches/tool/fake", tag: Data("Signature: no".utf8))     // not the signature
        try tagged(home, ".cache/huggingface/hub")                                        // models: Your call
        try tagged(home, ".cache/uv")                                                     // its own rule has it
        try tagged(home, "Library/Caches/com.apple.thing/x")                              // Apple's
        try tagged(home, "Developer/app/target")                                          // not in a cache folder
        let linked = try home.folder("Library/Caches/tool/linked")
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("CACHEDIR.TAG"), withDestinationURL: good.appendingPathComponent("CACHEDIR.TAG"))
        let other = try tagged(home, ".cache/builder")
        let items = try await scan([try rule("caches.tagged"), try rule("uv.cache"), try rule("models.huggingface")], home.context()).items
            .filter { $0.ruleID == "caches.tagged" }
        #expect(Set(items.filter(\.isSelectable).map { real($0.url) }) == [real(good), real(other)])
        if case .tooRecent = items.first(where: { $0.url.lastPathComponent == "fresh" })?.blocked {} else { Issue.record("a fresh one waits") }
    }

    /// Reading, moving or writing anything resets the clock, so the test looks from the future.
    @Test func cachesNobodyUsesAreSafeAfterTwoWeeks() async throws {
        let home = try FakeHome()
        try home.folder("Library/Caches/loose-tool")
        try home.folder("Library/Caches/with-repo/checkout/.git")
        try home.folder("Library/Caches/with-library/Trip.photoslibrary")
        try home.folder("Library/Caches/Cypress")                     // has to be installed again
        try home.folder("Library/Caches/GeoServices")                 // macOS's own
        try home.folder("Library/Caches/com.example.notes")           // installed
        try home.folder("Library/Caches/Typefix")                     // running
        let rules = [try rule("caches.idle"), try rule("apps.caches-your-call")]
        var ctx = home.context(running: ["com.example.typefix": "Typefix"], apps: ["com.example.notes": "Notes"])
        // Made today: nothing is left over yet, whatever the files' own dates say.
        let today = try await scan(rules, ctx).items
        #expect(today.allSatisfy { $0.tier == .review })
        ctx.now = Date().addingTimeInterval(15 * 86_400)
        let items = try await scan(rules, ctx).items
        #expect(items.filter { $0.ruleID == "caches.idle" }.map(\.url.lastPathComponent) == ["loose-tool"])
        #expect(Set(items.filter { $0.ruleID == "apps.caches-your-call" }.map(\.url.lastPathComponent)) == ["with-repo", "with-library", "Cypress", "Typefix"])
    }

    @Test func temporaryFilesGoInWholeUnitsOnly() async throws {
        let home = try FakeHome()
        let tmp = home.root.appendingPathComponent("tmp")
        let single = try home.folder("build-output", base: tmp)
        let file = try home.file(tmp.appendingPathComponent("installer.log"))
        let session = try home.folder("claude-501/-Users-me-app/one", base: tmp)
        try home.folder("holds-repo/.git", base: tmp)
        try home.file(tmp.appendingPathComponent("holds-key/deploy.pem"))
        try home.folder("com.apple.launchd.x", base: tmp)
        try FileManager.default.createSymbolicLink(at: tmp.appendingPathComponent("link"), withDestinationURL: single)
        let opened = try home.folder("opened", base: tmp)
        let handle = try FileHandle(forReadingFrom: opened.appendingPathComponent("payload.bin"))
        defer { try? handle.close() }

        let temp = try rule("system.temp-files")
        let without = try await scan([temp], home.context()).items
        #expect(without.isEmpty)   // no folder given: nothing is read
        var ctx = home.context()
        ctx.tempDir = tmp
        let today = try await scan([temp], ctx).items
        #expect(today.isEmpty)     // used today
        ctx.now = Date().addingTimeInterval(4 * 86_400)
        let item = try #require(try await scan([temp], ctx).items.first)
        let expected = Set([single, file, session].map { PathExpander.canonicalSystemAliases($0.path) })
        #expect(Set(item.members.map(\.path)) == expected, "\(item.members.map(\.lastPathComponent))")
        #expect(item.isSelectable && item.tier == .safe)
    }

    // MARK: Projects

    /// Output that comes back on the next build goes with the Safe items after a month; packages
    /// that someone has to install again stay Your call. Nothing is offered twice.
    @Test func idleBuildOutputIsSafeAndPackagesAreYourCall() async throws {
        let home = try FakeHome()
        let days = { (n: Double) in Date().addingTimeInterval(-n * 86_400) }
        func project(_ name: String, _ marker: String, _ folder: String, idle: Double) throws -> URL {
            try home.file(home.home.appendingPathComponent("Developer/\(name)/\(marker)"), bytes: 10, date: days(idle))
            return try home.folder("Developer/\(name)/\(folder)")
        }
        let old = try project("old-kit", "Package.swift", ".build", idle: 40)
        let rust = try project("old-rust", "Cargo.toml", "target", idle: 40)
        let recent = try project("kit", "Package.swift", ".build", idle: 10)
        let packages = try project("old-site", "package.json", "node_modules", idle: 90)
        _ = try home.folder("Developer/photos/target")   // no Cargo.toml beside it
        let items = try await scan([try rule("projects.build-folders"), try rule("projects.idle-output")], home.context()).items
        #expect(Set(items.filter { $0.ruleID == "projects.idle-output" }.map(\.url.path)) == [old.path, rust.path])
        #expect(Set(items.filter { $0.ruleID == "projects.build-folders" }.map(\.url.path)) == [recent.path, packages.path])
        #expect(items.allSatisfy { $0.isSelectable })
    }

    @Test func deviceSupportKeepsTheNewestPerDevice() {
        #expect(Providers.versionKey("iPhone17,1 26.1 (23B85)") == "iPhone17,1")
        #expect(Providers.versionKey("Watch7,5 11.2 (22S101) arm64e") == "Watch7,5")
        #expect(Providers.versionKey("chromium-1140") == "chromium")
    }

    // MARK: Age

    /// One age per kind, written in the rule file. App and browser caches need none: they go only
    /// while their app is closed. Logs wait a week.
    @Test func eachKindHasItsAge() throws {
        for id in ["system.app-caches", "apps.web-caches", "apps.sandbox-caches", "browser.chrome-cache", "browser.firefox-cache"] {
            #expect(try rule(id).conditions.minimumAgeDays == nil, "\(id)")
        }
        for id in ["system.removed-app-caches", "apps.caches-your-call"] {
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
