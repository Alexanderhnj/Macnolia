import Testing
@testable import CleanerCore

@Suite("Cache shapes")
struct CacheShapesTests {
    @Test func bundleIDShape() {
        for yes in ["com.example.app", "com.spotify.client", "ABCDE12345.com.foo", "io.github.some-tool.app"] {
            #expect(CacheShapes.looksLikeBundleID(yes), "\(yes)")
        }
        for no in ["Google", "io.sentry", "node-gyp", "com..app", "com.example.", "1com.example.app", "com.ex ample.app"] {
            #expect(!CacheShapes.looksLikeBundleID(no), "\(no)")
        }
    }

    @Test func containerCacheMembers() {
        let h = "/Users/x"
        #expect(CacheShapes.containerID(ofCacheMember: h + "/Library/Containers/com.a.b/Data/Library/Caches/c", home: h) == "com.a.b")
        #expect(CacheShapes.containerID(ofCacheMember: h + "/Library/Containers/com.a.b/Data/Library/Caches", home: h) == nil)
        #expect(CacheShapes.containerID(ofCacheMember: h + "/Library/Containers/com.a.b/Data/Documents/c", home: h) == nil)
        #expect(CacheShapes.containerID(ofCacheMember: h + "/Library/Containers/com.a.b/Data/Library/Caches/c/d", home: h) == nil)
    }

    @Test func chromiumMembers() {
        let h = "/Users/x", s = h + "/Library/Application Support/"
        #expect(CacheShapes.chromiumDataFolder(ofMember: s + "Slack/Cache", home: h) == s + "Slack")
        #expect(CacheShapes.chromiumDataFolder(ofMember: s + "Slack/Service Worker/CacheStorage", home: h) == s + "Slack")
        #expect(CacheShapes.chromiumDataFolder(ofMember: s + "Slack/Local Storage", home: h) == nil)
        #expect(CacheShapes.chromiumDataFolder(ofMember: s + "Slack/Service Worker", home: h) == nil)
        #expect(CacheShapes.chromiumDataFolder(ofMember: s + "Slack/Partitions/x/Cache", home: h) == nil)
    }
}
