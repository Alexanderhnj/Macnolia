import CryptoKit
import Foundation
import Testing
@testable import ScanEngine

/// Builds signed test apps and archives in a temporary folder. Nothing outside it is touched.
struct UpdateFixture {
    let root: URL
    let staging: URL
    let key = Curve25519.Signing.PrivateKey()
    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("macnolia-update-\(UUID().uuidString)")
        staging = root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    }

    @discardableResult
    func app(_ folder: String, id: String = "dev.test.fixture", version: String, build: String, sign: Bool = true) throws -> URL {
        let app = root.appendingPathComponent(folder).appendingPathComponent("Fixture.app")
        let macos = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macos.appendingPathComponent("Fixture"))
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": build,
                                    "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL", "SUPublicEDKey": publicKey]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        if sign { try shell("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) }
        return app
    }

    func zip(_ app: URL, name: String = "Fixture.zip") throws -> URL {
        let out = root.appendingPathComponent(name)
        try shell("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, out.path])
        return out
    }

    func sign(_ file: URL, with k: Curve25519.Signing.PrivateKey? = nil) throws -> String {
        try (k ?? key).signature(for: Data(contentsOf: file)).base64EncodedString()
    }

    func installed(_ app: URL) -> InstalledApp {
        let info = UpdateChecks.bundleInfo(app)!
        return InstalledApp(path: app.path, name: "Fixture", bundleID: info.id, version: info.version, build: info.build,
                            source: .sparkle(feed: "https://example.invalid/appcast.xml"))
    }

    /// A stager whose "download" copies a local file, with Gatekeeper off (ad-hoc test apps).
    func stager(serving file: URL) -> SparkleStager {
        SparkleStager(download: { _, to, progress in
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.copyItem(at: file, to: to)
            progress(1)
        }, requireGatekeeper: false, stagingRoot: staging)
    }

    func shell(_ exe: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw UpdateFailure("\(exe) failed") }
    }
}

@Suite("Updater install pipeline")
struct UpdaterPipelineTests {
    @Test func stagesASignedNewerCopy() async throws {
        let f = try UpdateFixture()
        let old = try f.app("installed", version: "1.0", build: "100")
        let archive = try f.zip(try f.app("new", version: "1.1", build: "110"))
        let dl = UpdateDownload(url: "https://example.invalid/Fixture.zip", edSignature: try f.sign(archive))
        let staged = try await f.stager(serving: archive).stage(f.installed(old), dl, edKey: f.publicKey)
        #expect(staged.version == "1.1")
        #expect(staged.build == "110")
        #expect(staged.app.resolvingSymlinksInPath().path.hasPrefix(f.staging.resolvingSymlinksInPath().path))
        #expect(UpdateChecks.bundleInfo(old)?.version == "1.0")  // staging never touches the installed copy
    }

    @Test func refusesAWrongSignature() async throws {
        let f = try UpdateFixture()
        let old = try f.app("installed", version: "1.0", build: "100")
        let archive = try f.zip(try f.app("new", version: "1.1", build: "110"))
        let dl = UpdateDownload(url: "https://example.invalid/Fixture.zip", edSignature: try f.sign(archive, with: .init()))
        await #expect(throws: UpdateFailure.self) { try await f.stager(serving: archive).stage(f.installed(old), dl, edKey: f.publicKey) }
    }

    @Test func refusesATamperedArchive() async throws {
        let f = try UpdateFixture()
        let old = try f.app("installed", version: "1.0", build: "100")
        let archive = try f.zip(try f.app("new", version: "1.1", build: "110"))
        let sig = try f.sign(archive)
        let handle = try FileHandle(forWritingTo: archive)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0x00]))
        try handle.close()
        let dl = UpdateDownload(url: "https://example.invalid/Fixture.zip", edSignature: sig)
        await #expect(throws: UpdateFailure.self) { try await f.stager(serving: archive).stage(f.installed(old), dl, edKey: f.publicKey) }
    }

    @Test func refusesAnotherAppOrAnOlderBuild() async throws {
        let f = try UpdateFixture()
        let old = try f.app("installed", version: "1.0", build: "100")
        for (folder, id, build) in [("other", "dev.test.someone-else", "110"), ("older", "dev.test.fixture", "90")] {
            let archive = try f.zip(try f.app(folder, id: id, version: "1.1", build: build), name: "\(folder).zip")
            let dl = UpdateDownload(url: "https://example.invalid/\(folder).zip", edSignature: try f.sign(archive))
            await #expect(throws: UpdateFailure.self) { try await f.stager(serving: archive).stage(f.installed(old), dl, edKey: f.publicKey) }
        }
    }

    @Test func refusesABrokenCodeSignature() async throws {
        let f = try UpdateFixture()
        let old = try f.app("installed", version: "1.0", build: "100")
        let new = try f.app("new", version: "1.1", build: "110")
        // Changing the executable after signing breaks the seal.
        let exe = new.appendingPathComponent("Contents/MacOS/Fixture")
        let h = try FileHandle(forWritingTo: exe)
        try h.seekToEnd()
        try h.write(contentsOf: Data([0x42]))
        try h.close()
        let archive = try f.zip(new)
        let dl = UpdateDownload(url: "https://example.invalid/Fixture.zip", edSignature: try f.sign(archive))
        await #expect(throws: UpdateFailure.self) { try await f.stager(serving: archive).stage(f.installed(old), dl, edKey: f.publicKey) }
    }

    @Test func teamRule() {
        #expect(UpdateChecks.teamsMatch(installed: "ABCDE12345", new: "ABCDE12345"))
        #expect(!UpdateChecks.teamsMatch(installed: "ABCDE12345", new: "ZZZZZ99999"))
        #expect(!UpdateChecks.teamsMatch(installed: "ABCDE12345", new: nil))
        #expect(!UpdateChecks.teamsMatch(installed: nil, new: "ABCDE12345"))
    }

    @Test func routes() {
        let dl = UpdateDownload(url: "https://x.invalid/a.zip", edSignature: "sig")
        let info = UpdateInfo(available: "2", storeID: 42, download: dl)
        func app(_ s: AppSource) -> InstalledApp { InstalledApp(path: "/Applications/A.app", name: "A", bundleID: "a", source: s) }
        #expect(UpdateRouting.route(for: app(.sparkle(feed: "https://f")), info: info, edKey: "k") == .install(dl))
        #expect(UpdateRouting.route(for: app(.sparkle(feed: "https://f")), info: info, edKey: nil) == .openApp)
        #expect(UpdateRouting.route(for: app(.homebrew(token: "a")), info: info, edKey: "k") == .homebrew(token: "a"))
        #expect(UpdateRouting.route(for: app(.appStore), info: info, edKey: nil) == .appStore(id: 42, url: nil))
    }

    @Test func updateCommandsStayInsideTheirLimits() {
        let s = "/tmp/stage"
        #expect(CommandRunner.isAllowedUpdate(executable: "/usr/bin/ditto", arguments: ["-x", "-k", "/tmp/stage/a.zip", "/tmp/stage/out"], staging: s))
        #expect(!CommandRunner.isAllowedUpdate(executable: "/usr/bin/ditto", arguments: ["-x", "-k", "/tmp/stage/a.zip", "/Applications"], staging: s))
        #expect(!CommandRunner.isAllowedUpdate(executable: "/usr/bin/ditto", arguments: ["/tmp/stage/../x.app", "/tmp/stage/y"], staging: s))
        #expect(!CommandRunner.isAllowedUpdate(executable: "/usr/bin/tar", arguments: ["-xf", "/tmp/stage/a.tar", "-C", "/"], staging: s))
        #expect(CommandRunner.isAllowedUpdate(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", "--cask", "visual-studio-code"], staging: s))
        #expect(!CommandRunner.isAllowedUpdate(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", "--cask", "x; rm -rf ~"], staging: s))
        #expect(!CommandRunner.isAllowedUpdate(executable: "/opt/homebrew/bin/brew", arguments: ["uninstall", "--cask", "x"], staging: s))
        #expect(CommandRunner.isAllowedUpdate(executable: "/opt/homebrew/bin/mas", arguments: ["upgrade", "497799835"], staging: s))
        #expect(CommandRunner.isAllowedUpdate(executable: "/usr/bin/ditto", arguments: ["/private/tmp/stage/m/A.app", "/tmp/stage/o/A.app"], staging: s))
        #expect(!CommandRunner.isAllowedUpdate(executable: "/bin/sh", arguments: ["-c", "true"], staging: s))
        // The read-only runner still refuses upgrades.
        #expect(!CommandRunner.isAllowed(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", "--cask", "x"]))
    }
}

@Suite("Release notes")
struct ReleaseNotesTests {
    @Test func appcastKeepsTheFullDownloadAndItsSignature() throws {
        let xml = """
        <?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
        <title>2.0</title><sparkle:version>200</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
        <description><![CDATA[<h2>New</h2><p>Faster.</p><img src="https://example.com/shot.png">]]></description>
        <enclosure url="https://example.com/App-2.0.zip" length="1234" sparkle:edSignature="SIG" type="application/octet-stream"/>
        <sparkle:deltas><enclosure url="https://example.com/delta" length="9" sparkle:deltaFrom="100" sparkle:edSignature="DELTA"/></sparkle:deltas>
        </item></channel></rss>
        """
        let item = try #require(AppcastParser.parse(Data(xml.utf8)).first)
        #expect(item.enclosureURL == "https://example.com/App-2.0.zip")
        #expect(item.edSignature == "SIG")
        #expect(item.length == 1234)
        #expect(item.notesHTML?.contains("<img") == true)
        #expect(item.releaseNotes?.contains("Faster.") == true)
    }

    @Test func sanitizerKeepsTextAndPicturesOnly() {
        let dirty = """
        <html><head><script>alert(1)</script></head><body><nav>menu</nav><h2 onclick="x()">Hi</h2>
        <p style="background:url(https://t.invalid)">Text <a href="javascript:alert(1)">bad</a> <a href="https://ok.example">ok</a></p>
        <img src="https://example.com/a.png" onerror="steal()"><img src="http://plain.example/b.png">
        <iframe src="https://evil.example"></iframe><form action="https://x"><input name="p"></form>
        <svg><script>1</script></svg><object data="x"></object></body></html>
        """
        let clean = NotesHTML.sanitize(dirty)
        for bad in ["<script", "alert", "onclick", "onerror", "style=", "javascript:", "<iframe", "<form", "<input", "<svg",
                    "<object", "menu", "http://plain"] {
            #expect(!clean.contains(bad), "\(bad) survived")
        }
        for good in ["<h2", "Hi", "Text", "https://ok.example", "https://example.com/a.png"] {
            #expect(clean.contains(good), "\(good) was lost")
        }
        #expect(NotesHTML.hasImages(clean))
    }

    @Test func plainTextBecomesParagraphsAndLists() {
        let html = NotesHTML.fromPlainText("What's new\n• One <b>\n• Two\nThanks")
        #expect(html == "<p>What's new</p><ul><li>One &lt;b&gt;</li><li>Two</li></ul><p>Thanks</p>")
    }
}

@Suite("Storage breakdown")
struct StorageBreakdownTests {
    @Test func systemDataIsWhatTheRestLeaves() {
        var b = StorageBreakdown.empty(total: 1000, available: 300, purgeable: 50, fullDiskAccess: false)
        for (c, v) in [(StorageCategory.applications, Int64(200)), (.developer, 100), (.macOS, 150)] {
            b.rows[b.rows.firstIndex { $0.category == c }!].bytes = v
        }
        b.settle()
        let sys = b.rows.first { $0.category == .systemData }!
        #expect(sys.bytes == 250)
        #expect(sys.estimated)
        #expect(b.rows.first { $0.category == .documents }!.locked)
        #expect(!b.rows.first { $0.category == .applications }!.locked)
    }

    @Test func consentFoldersNeedFullDiskAccess() {
        for c in StorageCategory.allCases where c.paths.contains(where: { ["~/Desktop", "~/Documents", "~/Downloads", "~/Pictures", "~/Library/Mail"].contains($0) }) {
            #expect(c.needsFullDiskAccess, "\(c) reads a consent folder")
        }
    }

    @Test func readsTheSystemVolumeUse() {
        let plist = #"<?xml version="1.0"?><plist version="1.0"><dict><key>CapacityInUse</key><integer>14087139328</integer></dict></plist>"#
        #expect(StorageBreakdown.parseCapacityInUse(plist) == 14_087_139_328)
        #expect(CommandRunner.isAllowed(executable: "/usr/sbin/diskutil", arguments: ["info", "-plist", "/"]))
        #expect(!CommandRunner.isAllowed(executable: "/usr/sbin/diskutil", arguments: ["eraseDisk", "APFS", "x", "disk2"]))
    }
}
