import CleanerCore
import Foundation
import RuleCatalog
import Testing
@testable import RemovalService

/// The checks right before a clean for what nobody vouches for: caches no app names, tagged
/// caches, temporary files and build output of idle projects.
@Suite("Re-check: left-over files")
struct IdleRecheckTests {
    /// Files made by a test were written just now, so the check looks from the future.
    func verdict(_ f: Fixture, _ rule: String, _ url: URL, afterDays: Double = 40) -> Revalidator.Verdict {
        var checker = f.checker()
        checker.tempDir = f.root.appendingPathComponent("tmp")
        checker.policy = .stageB(catalog: f.catalog)
        checker.now = Date().addingTimeInterval(afterDays * 86_400)
        let item = PlannedItem(id: "x", title: "x", ruleID: rule, tier: f.catalog.rule(id: rule)!.tier, size: ByteCount(50_000), members: [])
        return checker.check(PlannedMember(url: url, identity: FileIdentity.of(url)), of: item)
    }
    func passes(_ v: Revalidator.Verdict) -> Bool { if case .ok = v { true } else { false } }

    @Test func idleCachesPassOnlyWhenTrulyIdleAndNobodys() throws {
        let f = try Fixture()
        let loose = try f.folder("Library/Caches/loose")
        #expect(passes(verdict(f, "caches.idle", loose)))
        #expect(!passes(verdict(f, "caches.idle", loose, afterDays: 13)))
        #expect(passes(verdict(f, "caches.idle", try f.file("Library/Caches/loose2/part/x.bin").deletingLastPathComponent())))
        for name in ["com.apple.thing", "Cypress", "GeoServices", "com.example.ShipIt"] {
            #expect(!passes(verdict(f, "caches.idle", try f.folder("Library/Caches/\(name)"))), "\(name)")
        }
        try f.file("Library/Caches/work/repo/.git/HEAD", bytes: 10)
        #expect(!passes(verdict(f, "caches.idle", f.url("Library/Caches/work"))))
        #expect(!passes(verdict(f, "caches.idle", try f.folder("Library/Application Support/thing"))))
        #expect(!passes(verdict(f, "caches.idle", try f.folder("Library/Caches/a/b/c"))))
    }

    @Test func taggedCachesNeedTheirTag() throws {
        let f = try Fixture()
        let folder = try f.folder("Library/Caches/build/kit")
        #expect(!passes(verdict(f, "caches.tagged", folder)))
        let tag = folder.appendingPathComponent("CACHEDIR.TAG")
        try Data("Signature: 8a477f597d28d172789f06886806bc55".utf8).write(to: tag)
        #expect(passes(verdict(f, "caches.tagged", folder)))
        #expect(!passes(verdict(f, "caches.tagged", folder, afterDays: 1)))   // written today
        // The same tag outside a cache folder proves nothing.
        let project = try f.folder("Developer/app/out")
        try f.fm.copyItem(at: tag, to: project.appendingPathComponent("CACHEDIR.TAG"))
        #expect(!passes(verdict(f, "caches.tagged", project)))
    }

    @Test func temporaryFilesPassInWholeUnitsOnly() throws {
        let f = try Fixture()
        let tmp = f.root.appendingPathComponent("tmp")
        func make(_ rel: String) throws -> URL {
            let url = tmp.appendingPathComponent(rel)
            try f.fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 1_000).write(to: url)
            return url
        }
        let file = try make("job/output.bin")
        let unit = file.deletingLastPathComponent()
        #expect(passes(verdict(f, "system.temp-files", unit)))
        #expect(!passes(verdict(f, "system.temp-files", unit, afterDays: 2)))
        #expect(!passes(verdict(f, "system.temp-files", file)))            // a part of a unit
        #expect(!passes(verdict(f, "system.temp-files", tmp)))
        let session = try make("claude-501/project/session/log.txt").deletingLastPathComponent()
        #expect(passes(verdict(f, "system.temp-files", session)))
        #expect(!passes(verdict(f, "system.temp-files", session.deletingLastPathComponent())))
        for held in ["key/deploy.pem", "repo/.git/HEAD", "login/credentials.json"] {
            _ = try make(held)
            #expect(!passes(verdict(f, "system.temp-files", tmp.appendingPathComponent(String(held.split(separator: "/")[0])))), "\(held)")
        }
        // A build's own database is as throwaway as the rest of it.
        #expect(passes(verdict(f, "system.temp-files", try make("derived/build.db").deletingLastPathComponent())))
        let open = try make("open/file.bin")
        let handle = try FileHandle(forReadingFrom: open)
        defer { try? handle.close() }
        #expect(OpenFiles.paths(under: PathExpander.canonicalSystemAliases(tmp.path)).contains(PathExpander.canonicalSystemAliases(open.path)))
    }

    @Test func projectOutputNeedsItsMarkerAndAnIdleProject() throws {
        let f = try Fixture()
        try f.file("Developer/kit/Package.swift", bytes: 10)
        let build = try f.folder("Developer/kit/.build")
        try f.file("Developer/kit/.build/checkouts/dep/.git/HEAD", bytes: 10)
        #expect(passes(verdict(f, "projects.idle-output", build)))
        #expect(!passes(verdict(f, "projects.idle-output", build, afterDays: -45)))  // worked on two weeks before
        let packages = try f.folder("Developer/site/node_modules")
        #expect(!passes(verdict(f, "projects.build-folders", packages)))              // no package.json
        try f.file("Developer/site/package.json", bytes: 10)
        #expect(passes(verdict(f, "projects.build-folders", packages)))
        #expect(!passes(verdict(f, "projects.idle-output", packages)))                // has to be installed again
        #expect(!passes(verdict(f, "projects.build-folders", f.url("Developer/site"))))
    }
}
