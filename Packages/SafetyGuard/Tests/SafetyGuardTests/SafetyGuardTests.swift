import Foundation
import Testing
@testable import SafetyGuard

private let home = URL(fileURLWithPath: "/Users/tester")
private func p(_ s: String) -> URL { URL(fileURLWithPath: s) }
private func h(_ rel: String) -> URL { home.appendingPathComponent(rel) }

@Suite("SafetyGuard: pure path rules")
struct SafetyGuardRuleTests {
    @Test("System locations are protected", arguments: [
        "/", "/System", "/System/Library/Caches", "/usr/bin/swift", "/bin", "/sbin/launchd",
        "/private/etc/hosts", "/etc/hosts", "/var/db/something", "/Library/Keychains/System.keychain",
        "/Library/Preferences/com.apple.foo.plist", "/Library", "/Applications", "/Users",
        "/Library/Caches", "/Library/LaunchDaemons/com.x.plist", "/opt/homebrew",
    ])
    func systemProtected(_ path: String) {
        #expect(SafetyGuard.isProtected(p(path), home: home))
    }

    @Test("Containers are protected themselves but not their children")
    func containers() {
        #expect(SafetyGuard.isProtected(h("Library/Caches"), home: home))
        #expect(!SafetyGuard.isProtected(h("Library/Caches/com.example.app"), home: home))
        #expect(SafetyGuard.isProtected(h("Library/Developer/Xcode/DerivedData"), home: home))
        #expect(!SafetyGuard.isProtected(h("Library/Developer/Xcode/DerivedData/App-abcdef"), home: home))
        #expect(SafetyGuard.isProtected(home, home: home))
        #expect(SafetyGuard.isProtected(h("Library"), home: home))
        #expect(SafetyGuard.isProtected(h(".Trash"), home: home))
        #expect(!SafetyGuard.isProtected(p("/Library/Caches/com.example"), home: home))
    }

    @Test("Personal folders are protected with everything inside", arguments: [
        "Documents", "Documents/taxes/2025.pdf", "Desktop/project/node_modules", "Pictures/x.jpg",
        "Movies", "Music/Logic", "Downloads/installer.dmg", "Library/Mobile Documents/com~apple~CloudDocs/a",
        "Library/Mail/V10", "Library/Messages/chat.db", "Library/Safari/History.db", "Library/Keychains/login.keychain-db",
        ".ssh/id_ed25519", ".ssh", ".aws/credentials", ".config/gh/hosts.yml", ".gnupg",
        "Library/Application Support/Google/Chrome/Default/History",
        "Library/Application Support/Firefox/Profiles/abc.default", "Library/Application Support/Arc/User Data",
        "Library/Application Support/MobileSync/Backup/0000", ".claude/projects/-Users-x/abc.jsonl",
        ".codex/sessions/2026/01/x.jsonl", ".codex/auth.json", ".zsh_history", "Library/Preferences/com.x.plist",
    ])
    func personalProtected(_ rel: String) {
        #expect(SafetyGuard.isProtected(h(rel), home: home), "\(rel) must be protected")
    }

    /// Archives are no longer a protected bundle type: in Xcode's Archives folder they are a
    /// Review item that goes to the Trash. Anywhere personal, the location still protects them.
    @Test("Xcode archives are reviewable only in Xcode's folder")
    func xcarchives() {
        let inXcode = home.appendingPathComponent("Library/Developer/Xcode/Archives/2026-11-01/App 1.xcarchive")
        let inDocuments = home.appendingPathComponent("Documents/Releases/App 1.xcarchive")
        #expect(!SafetyGuard.isProtected(inXcode, home: home))
        #expect(SafetyGuard.isProtected(inDocuments, home: home))
    }

    @Test("Ordinary caches are not protected, so the guard is not vacuous", arguments: [
        "Library/Caches/com.spotify.client/Data", "Library/Caches/Homebrew/downloads/x.tar.gz",
        "Library/Caches/org.swift.swiftpm/repositories", "Library/Developer/Xcode/DerivedData/App-x/Build",
        ".npm/_cacache/content-v2", "Library/Logs/DiagnosticReports/x.ips", ".cache/uv/wheels",
        "Library/Caches/com.example/Cache.db", "Library/Developer/Xcode/DerivedData/App-x/Index.noindex/DataStore/v5/x.db",
        "Library/Developer/CoreSimulator/Caches/dyld", "Library/Application Support/Code/CachedData/abc",
    ])
    func cachesAllowed(_ rel: String) {
        #expect(!SafetyGuard.isProtected(h(rel), home: home), "\(rel) should be allowed: \(String(describing: SafetyGuard.protection(for: h(rel), home: home)))")
    }

    @Test("Credentials are protected anywhere, even inside caches", arguments: [
        "Library/Caches/x/.env", "Library/Caches/x/.env.production", "Library/Caches/x/server.pem",
        "tmp/project/.env.local", "Library/Caches/x/id_rsa", "Library/Caches/x/cert.p12",
        "Library/Caches/x/auth.json", "Library/Caches/x/.npmrc", "work/vault.kdbx",
    ])
    func credentials(_ rel: String) {
        #expect(SafetyGuard.isProtected(h(rel), home: home))
    }

    @Test("App databases are protected outside cache roots")
    func databases() {
        #expect(SafetyGuard.isProtected(h("Library/Application Support/SomeApp/store.sqlite"), home: home))
        #expect(SafetyGuard.isProtected(h("Library/Application Support/Cursor/User/workspaceStorage/a/state.vscdb"), home: home))
        #expect(SafetyGuard.isProtected(h("Library/Containers/com.x/Data/app.realm"), home: home))
        #expect(!SafetyGuard.isProtected(h("Library/Caches/com.x/fsCachedData.db"), home: home))
    }

    @Test("Electron and Chromium stores are protected wherever they are")
    func electronStores() {
        for rel in ["Library/Application Support/Claude/Local Storage/leveldb",
                    "Library/Application Support/Claude/IndexedDB",
                    "Library/Application Support/Cursor/User/globalStorage/state",
                    "Library/Application Support/Slack/Cookies",
                    "Library/Application Support/Code/Local State"] {
            #expect(SafetyGuard.isProtected(h(rel), home: home), "\(rel)")
        }
        #expect(!SafetyGuard.isProtected(h("Library/Application Support/Claude/Cache/Cache_Data"), home: home))
    }

    @Test("Git repositories and user libraries are protected")
    func gitAndLibraries() {
        #expect(SafetyGuard.isProtected(h("Library/Caches/x/repo/.git/objects"), home: home))
        #expect(SafetyGuard.isProtected(p("/Volumes/Ext/Photos Library.photoslibrary/originals"), home: home))
        #expect(SafetyGuard.isProtected(h("Library/Caches/Final.fcpbundle"), home: home))
    }

    @Test("Normalisation cannot be used to escape")
    func normalisation() {
        #expect(SafetyGuard.isProtected(h("Library/Caches/../../Documents/a"), home: home))
        #expect(SafetyGuard.isProtected(p("/Users/tester/./Library/Caches/x/../../../.ssh"), home: home))
        #expect(SafetyGuard.isProtected(p("/USERS/TESTER/DOCUMENTS/file"), home: home))
        #expect(SafetyGuard.isProtected(p("/Users/tester//Documents"), home: home))
        #expect(SafetyGuard.isProtected(p("/tmp/../etc/passwd"), home: home))
        // NFD "é" vs NFC "é" in a protected tree name built from the home path.
        let nfdHome = URL(fileURLWithPath: "/Users/re\u{301}ne")
        #expect(SafetyGuard.isProtected(p("/Users/r\u{e9}ne/Documents/a"), home: nfdHome))
    }

    @Test("Look-alike names are not swept up by prefix bugs")
    func lookAlikes() {
        #expect(!SafetyGuard.isProtected(h("Library/Caches/Documents"), home: home))
        #expect(!SafetyGuard.isProtected(h("Library/CachesExtra/x"), home: home))
        // "DocumentsBackup" is not inside "Documents"; it is still inside the home
        // folder, which is fine because only rules ever suggest paths.
        #expect(!SafetyGuard.isProtected(h("DocumentsBackup/x"), home: home))
    }

    @Test("Fails closed on anything strange")
    func failsClosed() {
        #expect(SafetyGuard.isProtected(URL(string: "https://example.com/a")!, home: home))
        #expect(SafetyGuard.normalize("relative/path") == nil)
        #expect(SafetyGuard.isProtected(h("Library/Caches/x"), home: p("/")))
        #expect(SafetyGuard.isProtected(p("/Users/someoneelse/Library/Caches/x"), home: home))
        #expect(!SafetyGuard.isProtected(p("/Users/Shared/cache"), home: home))
    }

    @Test func reasonsAreReadable() {
        let r = SafetyGuard.protection(for: h(".ssh/id_rsa"), home: home)
        #expect(r?.kind == .personalLocation)
        #expect(r?.description.isEmpty == false)
    }
}

/// Canary: build a realistic fake home on disk and prove every sensitive thing in it is protected.
@Suite("SafetyGuard canary")
struct SafetyGuardCanaryTests {
    @Test func everySensitiveThingInAFakeHomeIsProtected() throws {
        let fm = FileManager.default
        let fake = fm.temporaryDirectory.appendingPathComponent("macnolia-canary-\(UUID().uuidString)/Users/canary")
        defer { try? fm.removeItem(at: fake.deletingLastPathComponent().deletingLastPathComponent()) }

        let sensitive = [
            "Documents/Thesis.docx", "Documents/Taxes/2025.pdf", "Pictures/Photos Library.photoslibrary/database/Photos.sqlite",
            "Pictures/holiday.heic", "Desktop/notes.txt", "Downloads/contract.pdf", "Movies/clip.mov", "Music/song.m4a",
            ".ssh/id_ed25519", ".ssh/id_ed25519.pub", ".ssh/config", ".ssh/known_hosts", ".gnupg/pubring.kbx",
            ".aws/credentials", ".config/gh/hosts.yml", ".netrc", ".npmrc", ".git-credentials",
            "Developer/app/.env", "Developer/app/.env.local", "Developer/app/.git/HEAD", "Developer/app/certs/server.key",
            "Library/Keychains/login.keychain-db", "Library/Keychains/ABCD-1234/keychain-2.db",
            "Library/Application Support/Google/Chrome/Default/Login Data",
            "Library/Application Support/Google/Chrome/Default/Cookies",
            "Library/Application Support/Firefox/Profiles/x.default-release/places.sqlite",
            "Library/Application Support/BraveSoftware/Brave-Browser/Default/History",
            "Library/Application Support/Arc/User Data/Default/Bookmarks",
            "Library/Safari/History.db", "Library/Safari/Bookmarks.plist",
            "Library/Messages/chat.db", "Library/Mail/V10/MailData/Envelope Index",
            "Library/Application Support/AddressBook/AddressBook-v22.abcddb",
            "Library/Application Support/SomeApp/Data.sqlite", "Library/Application Support/SomeApp/store.realm",
            "Library/Application Support/Claude/IndexedDB/https_claude.ai_0.indexeddb.leveldb/000003.log",
            "Library/Application Support/Claude/Local Storage/leveldb/CURRENT",
            "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
            "Library/Application Support/MobileSync/Backup/00008110/Manifest.db",
            "Library/Mobile Documents/com~apple~CloudDocs/Plans.pages",
            ".claude/projects/-Users-canary/session.jsonl", ".claude/settings.json",
            ".codex/sessions/2026/11/rollout.jsonl", ".codex/auth.json",
            ".zsh_history", ".zshrc", "Library/Preferences/com.apple.finder.plist",
        ]
        for rel in sensitive {
            let url = fake.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data("canary".utf8))
        }

        // Walk everything we created: every sensitive file and every folder leading to it.
        var checked = 0
        for rel in sensitive {
            let url = fake.appendingPathComponent(rel)
            #expect(SafetyGuard.isProtected(url, home: fake), "canary not protected: \(rel)")
            #expect(SafetyGuard.isProtectedResolvingLinks(url, home: fake), "canary not protected (resolved): \(rel)")
            checked += 1
        }
        #expect(checked == sensitive.count)

        // Top-level personal folders themselves.
        for top in ["Documents", "Pictures", "Desktop", "Downloads", ".ssh", "Library/Keychains", "Library/Safari"] {
            #expect(SafetyGuard.isProtected(fake.appendingPathComponent(top), home: fake), "\(top)")
        }
    }

    @Test func symlinkIntoDocumentsIsCaughtWhenResolving() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macnolia-link-\(UUID().uuidString)")
        let fake = root.appendingPathComponent("home")
        defer { try? fm.removeItem(at: root) }
        let docs = fake.appendingPathComponent("Documents/Important")
        let caches = fake.appendingPathComponent("Library/Caches")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        let link = caches.appendingPathComponent("innocent-looking")
        try fm.createSymbolicLink(at: link, withDestinationURL: docs)

        let through = link.appendingPathComponent("file.txt")
        #expect(!SafetyGuard.isProtected(through, home: fake), "lexically it looks like a cache")
        #expect(SafetyGuard.isProtectedResolvingLinks(through, home: fake), "resolved, it is in Documents")
    }

    @Test func sensitiveContentIgnoresTheFolderItIsIn() {
        let home = URL(fileURLWithPath: "/Users/me")
        func check(_ rel: String) -> ProtectionReason.Kind? {
            SafetyGuard.sensitiveContent(for: home.appendingPathComponent(rel))?.kind
        }
        #expect(check("Documents/keys/server.pem") == .credential)
        #expect(check("Documents/notes.sqlite") == .database)
        #expect(check("Downloads/.env") == .credential)
        #expect(check("Documents/site/.git/objects/pack.pack") == .protectedName)
        #expect(check("Downloads/Installer.dmg") == nil)
        #expect(check("Movies/Trip.mov") == nil)
    }
}
