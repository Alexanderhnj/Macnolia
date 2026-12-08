import Foundation
import Synchronization
import Testing
@testable import ScanEngine

@Suite("Versions")
struct VersionTests {
    @Test(arguments: [
        ("1.0", "1.0.1", ComparisonResult.orderedAscending),
        ("1.0.1", "1.0", .orderedDescending),
        ("1.0", "1.0.0", .orderedSame),
        ("1.0b1", "1.0", .orderedAscending),
        ("1.0", "1.0b2", .orderedDescending),
        ("1.0b2", "1.0b10", .orderedAscending),
        ("1.0a5", "1.0b1", .orderedAscending),
        ("1.0b1", "1.0.1", .orderedAscending),
        ("2.10", "2.9", .orderedDescending),
        ("10", "9", .orderedDescending),
        ("1.2.3 (456)", "1.2.3 (457)", .orderedAscending),
        ("2024.11", "2024.2", .orderedDescending),
        (" 1.0 ", "1.0", .orderedSame),
        ("", "1", .orderedAscending),
        ("99999999999999999999999", "1", .orderedDescending),
    ])
    func compares(_ a: String, _ b: String, _ expected: ComparisonResult) {
        #expect(AppVersion.compare(a, b) == expected, "\(a) vs \(b)")
    }
}

@Suite("Appcast")
struct AppcastTests {
    static let feed = """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Example</title>
        <item>
          <title>Version 2.1</title>
          <sparkle:version>210</sparkle:version>
          <sparkle:shortVersionString>2.1</sparkle:shortVersionString>
          <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
          <description><![CDATA[<h2>New</h2><ul><li>Faster &amp; smaller</li><li>Fixes</li></ul><script>alert(1)</script>]]></description>
          <enclosure url="https://example.com/2.1.zip" length="12345678" type="application/octet-stream"/>
        </item>
        <item>
          <title>Version 2.2 beta</title>
          <sparkle:channel>beta</sparkle:channel>
          <enclosure url="https://example.com/2.2.zip" sparkle:version="220" sparkle:shortVersionString="2.2b1" length="1"/>
        </item>
        <item>
          <title>Version 3.0</title>
          <sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion>
          <enclosure url="https://example.com/3.zip" sparkle:version="300" sparkle:shortVersionString="3.0" length="1"/>
        </item>
        <item>
          <title>Windows</title>
          <enclosure url="https://example.com/w.exe" sparkle:os="windows" sparkle:version="999" length="1"/>
        </item>
        <item>
          <title>Version 2.0</title>
          <enclosure url="https://example.com/2.0.zip" sparkle:version="200" sparkle:shortVersionString="2.0" length="1"/>
        </item>
      </channel>
    </rss>
    """

    @Test func picksNewestStableItemForThisMac() throws {
        let items = try AppcastParser.parse(Data(Self.feed.utf8))
        #expect(items.count == 5)
        let best = try #require(AppcastParser.best(items, systemVersion: "26.0"))
        #expect(best.version == "210")
        #expect(best.displayVersion == "2.1")
        #expect(best.length == 12_345_678)
        let notes = try #require(best.releaseNotes)
        #expect(notes.contains("Faster & smaller"))
        #expect(!notes.contains("<"))
        #expect(!notes.contains("alert"))
    }

    @Test func refusesEntityDeclarations() {
        let bomb = """
        <?xml version="1.0"?>
        <!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">]>
        <rss><channel><item><title>&lol2;</title></item></channel></rss>
        """
        #expect(throws: AppcastError.unsafeMarkup) { try AppcastParser.parse(Data(bomb.utf8)) }
        let external = """
        <?xml version="1.0"?><!DOCTYPE x SYSTEM "file:///etc/passwd"><rss></rss>
        """
        #expect(throws: AppcastError.unsafeMarkup) { try AppcastParser.parse(Data(external.utf8)) }
    }

    @Test func rejectsMalformedHugeAndForeignInput() {
        #expect(throws: AppcastError.malformed) { try AppcastParser.parse(Data("<rss><channel><item>".utf8)) }
        #expect(throws: AppcastError.notAnAppcast) { try AppcastParser.parse(Data("<html><body>hi</body></html>".utf8)) }
        #expect(throws: AppcastError.tooLarge) { try AppcastParser.parse(Data(count: AppcastParser.maxBytes + 1)) }
        #expect(throws: (any Error).self) { try AppcastParser.parse(Data([0xFF, 0xFE, 0x00, 0x01])) }
        // Deep nesting is cut off rather than recursed into.
        let deep = "<rss>" + String(repeating: "<a>", count: 500) + String(repeating: "</a>", count: 500) + "</rss>"
        #expect(throws: (any Error).self) { try AppcastParser.parse(Data(deep.utf8)) }
        // A feed with no usable versions gives no update.
        let empty = try? AppcastParser.parse(Data("<rss><channel><item><title>x</title></item></channel></rss>".utf8))
        #expect(AppcastParser.best(empty ?? []) == nil)
    }

    @Test func checkerOnlyFetchesHTTPSAndReportsWhatItCannotCheck() async {
        let fetched = Mutex<[URL]>([])
        let checker = UpdateChecker(fetch: { url in
            fetched.withLock { $0.append(url) }
            return Data(AppcastTests.feed.utf8)
        }, country: "dk")
        let old = InstalledApp(path: "/Applications/Ex.app", name: "Ex", bundleID: "com.example.ex", version: "2.0", build: "200",
                               source: .sparkle(feed: "https://example.com/appcast.xml"))
        let status = await checker.check(old, outdatedCasks: nil)
        guard case .available(let info) = status else { Issue.record("expected an update, got \(status)"); return }
        #expect(info.available == "2.1")

        let current = InstalledApp(path: "/Applications/Ex.app", name: "Ex", bundleID: "com.example.ex", version: "2.1", build: "210",
                                   source: .sparkle(feed: "https://example.com/appcast.xml"))
        #expect(await checker.check(current, outdatedCasks: nil) == .upToDate)

        let insecure = InstalledApp(path: "/a", name: "A", bundleID: "a.b.c", source: .sparkle(feed: "http://example.com/a.xml"))
        guard case .cannotCheck = await checker.check(insecure, outdatedCasks: nil) else { Issue.record("http feed was checked"); return }
        #expect(fetched.withLock { $0.allSatisfy { $0.scheme == "https" } })

        let other = InstalledApp(path: "/b", name: "B", bundleID: "b.b.b", source: .other)
        guard case .cannotCheck = await checker.check(other, outdatedCasks: nil) else { Issue.record("guessed an update"); return }

        let cask = InstalledApp(path: "/c", name: "C", bundleID: "c.c.c", version: "1.0", source: .homebrew(token: "c"))
        #expect(await checker.check(cask, outdatedCasks: ["c": "1.2"]) == .available(UpdateInfo(available: "1.2")))
        #expect(await checker.check(cask, outdatedCasks: [:]) == .upToDate)
    }

    @Test func appStoreLookupSendsOnlyBundleIDAndCountry() async throws {
        let seen = Mutex<URL?>(nil)
        let checker = UpdateChecker(fetch: { url in
            seen.withLock { $0 = url }
            return Data(#"{"resultCount":1,"results":[{"version":"5.1","fileSizeBytes":"2048","releaseNotes":"<b>Fix</b>","trackViewUrl":"https://apps.apple.com/app/id1"}]}"#.utf8)
        }, country: "dk")
        let app = InstalledApp(path: "/Applications/S.app", name: "S", bundleID: "com.example.store", version: "5.0", source: .appStore)
        let status = await checker.check(app, outdatedCasks: nil)
        #expect(status == .available(UpdateInfo(available: "5.1", releaseNotes: "Fix", size: 2048, storeURL: "https://apps.apple.com/app/id1")))
        let url = try #require(seen.withLock { $0 })
        let names = Set(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) ?? [])
        #expect(names == ["bundleId", "country", "entity"])
        #expect(url.host == "itunes.apple.com" && url.scheme == "https")
    }

    @Test func parsesBrewJSON() {
        let outdated = """
        ==> Downloading Homebrew API data
        {"formulae":[],"casks":[{"name":"linearmouse","installed_versions":["0.10.2"],"current_version":"0.13.0"}]}
        """
        #expect(UpdateChecker.parseOutdated(outdated) == ["linearmouse": "0.13.0"])
        #expect(UpdateChecker.parseOutdated("not json") == nil)
        let info = #"{"formulae":[],"casks":[{"token":"raycast","artifacts":[{"uninstall":[]},{"app":["Raycast.app"]}]},{"token":"x","artifacts":[{"app":[{"target":"Nice X.app"}]}]}]}"#
        #expect(AppInventory.parseCasks(info) == ["Raycast.app": "raycast", "Nice X.app": "x"])
    }

    @Test func brewIsLimitedToTwoReadOnlyQueries() {
        #expect(CommandRunner.isAllowed(executable: "/opt/homebrew/bin/brew", arguments: ["outdated", "--cask", "--greedy-auto-updates", "--json"]))
        #expect(CommandRunner.isAllowed(executable: "/opt/homebrew/bin/brew", arguments: ["info", "--cask", "--json=v2", "--installed"]))
        for bad in [["upgrade", "--cask", "x"], ["install", "x"], ["update"], ["cleanup"], ["uninstall", "--cask", "x"],
                    ["outdated", "--cask", "--greedy-auto-updates", "--json", "--fetch-HEAD"]] {
            #expect(!CommandRunner.isAllowed(executable: "/opt/homebrew/bin/brew", arguments: bad))
        }
    }
}

@Suite("App inventory")
struct InventoryTests {
    @Test func readsMachOHeaders() {
        var fat = Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2])
        fat += Data([0x01, 0, 0, 0x07]) + Data(count: 16)
        fat += Data([0x01, 0, 0, 0x0C]) + Data(count: 16)
        #expect(MachO.architectures(header: fat) == ["Apple silicon", "Intel"])
        #expect(MachO.architectures(header: Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0, 0, 0x01])) == ["Apple silicon"])
        #expect(MachO.architectures(header: Data("#!/bin/sh\n".utf8)) == [])
    }

    @Test func readsAFixtureBundleAndKeepsSystemAppsOut() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func bundle(_ rel: String, _ info: [String: Any]) throws {
            let c = root.appendingPathComponent(rel).appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: c.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: c.appendingPathComponent("Info.plist"))
        }
        try bundle("Tools/Fixture.app", ["CFBundleIdentifier": "dev.example.fixture", "CFBundleShortVersionString": "1.2",
                                         "CFBundleVersion": "12", "SUFeedURL": "https://example.com/a.xml"])
        try bundle("Fixture.app/Contents/Library/LoginItems/Helper.app", ["CFBundleIdentifier": "dev.example.fixture.helper"])
        try bundle("Fake Apple.app", ["CFBundleIdentifier": "com.apple.fake"])

        let apps = AppInventory.scan(roots: [root])
        let fixture = try #require(apps.first { $0.bundleID == "dev.example.fixture" })
        #expect(fixture.displayVersion == "1.2 (12)")
        #expect(fixture.source == .sparkle(feed: "https://example.com/a.xml"))
        #expect(!fixture.isSystem)
        // An unsigned com.apple bundle is treated as part of macOS and never offered.
        #expect(apps.first { $0.bundleID == "com.apple.fake" }?.isSystem == true)
    }

    @Test func systemAppsOnThisMacAreMarked() throws {
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        guard FileManager.default.fileExists(atPath: safari.path) else { return }
        #expect(AppInventory.read(safari)?.isSystem == true)
    }
}

@Suite("App footprint")
struct FootprintTests {
    private func tree() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("fp-\(UUID().uuidString)")
        let fm = FileManager.default
        func dir(_ rel: String) throws { try fm.createDirectory(at: home.appendingPathComponent(rel), withIntermediateDirectories: true) }
        func file(_ rel: String) throws { try dir((rel as NSString).deletingLastPathComponent); try Data("x".utf8).write(to: home.appendingPathComponent(rel)) }
        try dir("Library/Containers/com.acme.notes")
        try dir("Library/Group Containers/ABCDE12345.com.acme.shared")
        try dir("Library/Group Containers/group.com.acme.notes")
        try dir("Library/Application Support/com.acme.notes")
        try dir("Library/Application Support/Notes")             // possible match by name
        try dir("Library/Application Support/Notes Calendar")    // look-alike: must not match
        try dir("Library/Application Support/NotesPro")          // look-alike: must not match
        try dir("Library/Caches/com.acme.notes")
        try dir("Library/Caches/com.acme.notesplus")              // look-alike id: must not match
        try dir("Library/Caches/com.acme.notes.ShipIt")           // helper/updater cache
        try file("Library/Preferences/com.acme.notes.plist")
        try file("Library/Preferences/com.acme.notes.pro.plist")  // another installed app's
        try dir("Library/Saved Application State/com.acme.notes.savedState")
        try file("Library/LaunchAgents/com.acme.notes.helper.plist")
        // Leftovers of an app that is gone.
        try dir("Library/Containers/com.gone.player")
        try dir("Library/Caches/com.gone.player")
        try file("Library/Preferences/com.gone.player.plist")
        // A tool cache with no app evidence: not a leftover.
        try dir("Library/Caches/org.example.clitool")
        try dir("Library/Caches/com.apple.Safari")
        return home
    }

    private let notes = InstalledApp(path: "/Applications/Notes.app", name: "Notes", bundleID: "com.acme.notes",
                                     teamID: "ABCDE12345", bundleIDs: ["com.acme.notes", "com.acme.notes.helper"])
    private let notesPro = InstalledApp(path: "/Applications/Notes Pro.app", name: "Notes Pro", bundleID: "com.acme.notes.pro",
                                        teamID: "ABCDE12345")

    @Test func matchesByBundleIDTeamThenCautiousName() throws {
        let home = try tree()
        defer { try? FileManager.default.removeItem(at: home) }
        let options = FootprintOptions(home: home, systemLibrary: nil, measureContainers: true)
        let files = AppFootprint.related(to: notes, others: [notes, notesPro], options: options)
        let byName = Dictionary(files.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(files.filter { $0.name == "com.acme.notes" }.count == 3)

        for high in ["com.acme.notes", "com.acme.notes.plist", "com.acme.notes.savedState", "com.acme.notes.helper.plist",
                     "group.com.acme.notes", "com.acme.notes.ShipIt"] {
            #expect(byName[high]?.confidence == .bundleID, "\(high) should match by bundle id")
        }
        #expect(byName["ABCDE12345.com.acme.shared"]?.confidence == .teamID)
        // The app's own preference files may go with it (27 November 2026); a team-shared or
        // loosely named file keeps SafetyGuard's answer.
        #expect(byName["com.acme.notes.plist"]?.isProtected == false)
        #expect(byName["com.acme.notes.helper.plist"]?.isProtected == false)
        #expect(files.first { $0.category == "Caches" && $0.name == "com.acme.notes" }?.isProtected == false)
        #expect(byName["ABCDE12345.com.acme.shared"]?.sharedWith == ["Notes Pro"])
        #expect(byName["Notes"]?.confidence == .possible)
        for never in ["Notes Calendar", "NotesPro", "com.acme.notesplus", "com.acme.notes.pro.plist"] {
            #expect(byName[never] == nil, "\(never) must not match")
        }
    }

    @Test func leftoversNeedAppEvidenceAndSkipInstalledAndApple() throws {
        let home = try tree()
        defer { try? FileManager.default.removeItem(at: home) }
        let options = FootprintOptions(home: home, systemLibrary: nil, measureContainers: true)
        let sets = AppFootprint.leftovers(installed: [notes, notesPro], options: options, isKnownApp: { _ in false })
        #expect(sets.map(\.bundleID) == ["com.gone.player"])
        #expect(sets.first?.files.count == 3)
        #expect(sets.first?.evidence.contains("No installed app uses com.gone.player") == true)
        // Launch Services knowing the app means it is installed somewhere.
        #expect(AppFootprint.leftovers(installed: [notes], options: options, isKnownApp: { $0 == "com.gone.player" })
            .allSatisfy { $0.bundleID != "com.gone.player" })
    }

    @Test func containersAreNotMeasuredWithoutPermission() async throws {
        let home = try tree()
        defer { try? FileManager.default.removeItem(at: home) }
        let options = FootprintOptions(home: home, systemLibrary: nil, measureContainers: false)
        let files = await AppFootprint.measure(AppFootprint.related(to: notes, others: [notes], options: options), options: options)
        #expect(files.first { $0.category == "Container" }?.size == nil)
        #expect(files.first { $0.category == "Caches" }?.size != nil)
    }

    @Test func aDeveloperGroupContainerIsLeftToTheirInstalledApps() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("fp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        try fm.createDirectory(at: home.appendingPathComponent("Library/Group Containers/ABCDE12345.com.acme.gone"),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: home.appendingPathComponent("Library/Preferences/ABCDE12345.com.acme.gone.plist"))
        let options = FootprintOptions(home: home, systemLibrary: nil, measureContainers: true)
        // Ids are compared lowercased; the uppercase team id of an installed app still matches.
        #expect(AppFootprint.leftovers(installed: [notes], options: options, isKnownApp: { _ in false }).isEmpty)
        let stranger = InstalledApp(path: "/Applications/X.app", name: "X", bundleID: "com.other.x", teamID: "ZZZZZ99999")
        #expect(AppFootprint.leftovers(installed: [stranger], options: options, isKnownApp: { _ in false })
            .map(\.bundleID) == ["abcde12345.com.acme.gone"])
    }

    @Test func onlySafeFilesAreTickedByDefault() {
        func f(_ path: String, _ category: String, _ confidence: RelatedFile.Confidence = .bundleID, shared: [String] = [],
               protection: String? = nil, system: Bool = false) -> RelatedFile {
            RelatedFile(path: path, category: category, confidence: confidence, evidence: "Named after com.acme.notes",
                        sharedWith: shared, protection: protection, system: system)
        }
        let home = "/Users/me/Library/"
        let caches = f(home + "Caches/com.acme.notes", "Caches")
        #expect(caches.safety == .safe && caches.ticksByDefault)
        #expect(f(home + "Saved Application State/com.acme.notes.savedState", "Saved state").ticksByDefault)
        // Documents and databases of sandboxed and document apps: the person's call.
        for personal in [f(home + "Containers/com.acme.notes", "Container"),
                         f(home + "Group Containers/group.com.acme.notes", "Group container"),
                         f(home + "Application Support/com.acme.notes", "Application Support")] {
            #expect(personal.safety == .yourCall && !personal.ticksByDefault, "\(personal.category)")
        }
        // System places, even when not protected (a helper whose daemon plist is kept).
        let helper = f("/Library/PrivilegedHelperTools/com.acme.notes.helper", "Helper tool", system: true)
        #expect(helper.safety == .yourCall && !helper.ticksByDefault)
        #expect(!f("/Library/Caches/com.acme.notes", "Caches").ticksByDefault)
        // Developer, name-only and shared matches.
        #expect(f(home + "Caches/ABCDE12345.x", "Caches", .teamID).safety == .yourCall)
        #expect(f(home + "Caches/Notes", "Caches", .possible).safety == .yourCall)
        #expect(f(home + "Caches/com.acme.notes", "Caches", shared: ["Notes Pro"]).safety == .yourCall)
        // Protected wins over everything and carries SafetyGuard's reason.
        let kept = f(home + "Preferences/com.acme.notes.plist", "Preferences", protection: "Holds your settings")
        #expect(kept.safety == .protected && !kept.ticksByDefault)
        #expect(kept.safetyReason == "Holds your settings")
        #expect(caches.safetyReason == "Named after com.acme.notes")
    }

    @Test func relatedFilesFromSystemPlacesAreMarked() throws {
        let home = try tree()
        let system = FileManager.default.temporaryDirectory.appendingPathComponent("sys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: system) }
        try FileManager.default.createDirectory(at: system.appendingPathComponent("PrivilegedHelperTools"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: system.appendingPathComponent("PrivilegedHelperTools/com.acme.notes.helper"))
        let options = FootprintOptions(home: home, systemLibrary: system, measureContainers: true)
        let files = AppFootprint.related(to: notes, others: [notes], options: options)
        let helper = files.first { $0.category == "Helper tool" }
        #expect(helper?.system == true)
        #expect(helper?.ticksByDefault == false)
        #expect(files.first { $0.category == "Caches" && $0.name == "com.acme.notes" }?.ticksByDefault == true)
    }
}

/// Real numbers from this Mac. Run with LIVE_APPS_REPORT=1; skipped otherwise.
@Suite("Live apps report")
struct LiveAppsReport {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_APPS_REPORT"] != nil))
    func timings() async {
        let clock = ContinuousClock()
        var t = clock.now
        let casks = await Homebrew.installedCasks()
        print("live: brew info \(clock.now - t), \(casks.count) casks")
        t = clock.now
        let apps = AppInventory.scan(casks: casks)
        print("live: inventory \(clock.now - t), \(apps.count) apps, \(apps.filter(\.isSystem).count) system")
        for s in ["App Store", "Homebrew", "Sparkle", "Setapp", "Other"] {
            print("live:   \(s): \(apps.filter { $0.source.title == s }.count)")
        }
    }
}

@Suite struct ReleaseNotesTextTests {
    @Test func scriptsStylesAndCommentsAreDropped() throws {
        let html = #"<html><head><title>x</title></head><body><script>alert('x')</script><style>p{}</style><!-- hidden --><h2>What&rsquo;s new</h2><ul><li>Faster &amp; smaller</li><li>Fix &#8220;crash&#x201D;</li></ul><iframe src="https://e"></iframe></body></html>"#
        let text = try #require(PlainText.from(html: html))
        #expect(!text.contains("alert"))
        #expect(!text.contains("p{}"))
        #expect(!text.contains("hidden"))
        #expect(!text.contains("<"))
        #expect(text == "What\u{2019}s new\n• Faster & smaller\n• Fix \u{201C}crash\u{201D}")
    }

    @Test func unknownEntitiesStayAndLimitApplies() throws {
        #expect(PlainText.from(html: "a &bogus; b") == "a &bogus; b")
        let long = String(repeating: "x", count: 50)
        #expect(PlainText.from(html: long, limit: 10) == String(repeating: "x", count: 10) + "…")
        #expect(PlainText.from(html: "<p> </p>") == nil)
    }
}
