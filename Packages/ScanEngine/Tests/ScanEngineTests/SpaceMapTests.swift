import CleanerCore
import Foundation
import RuleCatalog
import Testing
@testable import ScanEngine

/// A small synthetic tree: three top-level folders with nested children of varied sizes,
/// plus many tiny files that must be merged into remainder arcs.
func syntheticTree() -> DiskTree {
    let tree = DiskTree(rootPath: "/Users/test")
    let movies = tree.addSynthetic(name: "Movies", parent: 0, kind: .folder)
    for i in 0..<5 { tree.addSynthetic(name: "clip\(i).mov", parent: movies, kind: .video, size: Int64(4_000_000_000 - i * 500_000_000), files: 1) }
    let dev = tree.addSynthetic(name: "Developer", parent: 0, kind: .folder)
    for p in 0..<20 {
        let proj = tree.addSynthetic(name: "project\(p)", parent: dev, kind: .folder)
        for f in 0..<30 { tree.addSynthetic(name: "f\(f)", parent: proj, kind: .other, size: Int64(1_000_000 + p * 10_000 + f), files: 1) }
        let deep = tree.addSynthetic(name: "deep", parent: proj, kind: .folder)
        var cur = deep
        for d in 0..<8 { cur = tree.addSynthetic(name: "level\(d)", parent: cur, kind: .folder) }
        tree.addSynthetic(name: "bottom.bin", parent: cur, kind: .other, size: 50_000_000, files: 1)
    }
    let docs = tree.addSynthetic(name: "Documents", parent: 0, kind: .folder)
    for i in 0..<2000 { tree.addSynthetic(name: "tiny\(i).txt", parent: docs, kind: .document, size: 4096, files: 1) }
    tree.addSynthetic(name: "Taxes.pdf", parent: docs, kind: .document, size: 900_000_000, files: 1)
    return tree
}

@Suite("Space Map layout")
struct SunburstLayoutTests {
    @Test func childAnglesAddUpToTheirParent() {
        let tree = syntheticTree()
        let layout = SunburstLayout.compute(tree: tree, focus: 0, rings: 6, centerRadius: 80, ringWidth: 40, minArcPixels: 2)
        #expect(!layout.arcs.isEmpty)
        #expect(abs(layout.frame.lowerBound) < 1e-12 && abs(layout.frame.upperBound - 1) < 1e-12)
        // Top ring covers the whole circle.
        let top = layout.arcs.filter { $0.depth == 1 }
        #expect(abs(top.reduce(0) { $0 + $1.width } - 1) < 1e-9)
        // Every drawn folder's children (including its remainder arc) span exactly the folder,
        // as long as the folder is not on the last ring.
        let byParent = Dictionary(grouping: layout.arcs.filter { !$0.isRest || true }, by: \.parent)
        for arc in layout.arcs where !arc.isRest && arc.depth < layout.rings {
            guard let kids = byParent[arc.node], !kids.isEmpty else { continue }
            let sum = kids.reduce(0) { $0 + $1.width }
            #expect(abs(sum - arc.width) < 1e-9, "\(arc.name)")
            // Children sit inside their parent, without gaps or overlaps.
            let sorted = kids.sorted { $0.x0 < $1.x0 }
            #expect(abs(sorted.first!.x0 - arc.x0) < 1e-9)
            for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(abs(a.x1 - b.x0) < 1e-9) }
        }
    }

    @Test func thinArcsAreMergedBelowThePixelThreshold() {
        let tree = syntheticTree()
        let minPx = 2.0, center = 80.0, ring = 40.0
        let layout = SunburstLayout.compute(tree: tree, focus: 0, rings: 6, centerRadius: center, ringWidth: ring, minArcPixels: minPx)
        for arc in layout.arcs where !arc.isRest {
            let r = center + (Double(arc.depth) - 0.5) * ring
            #expect(arc.width * 2 * .pi * r >= minPx - 1e-9, "\(arc.name) is too thin to draw")
        }
        // The 2000 tiny documents become one remainder arc, not 2000 arcs.
        let rest = layout.arcs.filter(\.isRest)
        #expect(rest.contains { $0.restCount == 2000 })
        #expect(layout.arcs.filter { $0.name.hasPrefix("tiny") }.isEmpty)
        // Rings stop at the limit.
        #expect(layout.arcs.allSatisfy { $0.depth <= 6 })
    }

    @Test func zoomingKeepsTheFocusFrameOfTheParentLayout() throws {
        let tree = syntheticTree()
        let root = SunburstLayout.compute(tree: tree, focus: 0)
        let dev = try #require(root.arcs.first { $0.name == "Developer" })
        let zoomed = SunburstLayout.compute(tree: tree, focus: dev.node)
        #expect(abs(zoomed.frame.lowerBound - dev.x0) < 1e-12)
        #expect(abs(zoomed.frame.upperBound - dev.x1) < 1e-12)
        #expect(zoomed.focusDepth == 1)
        // Its first ring covers the whole circle in the zoomed frame.
        let ring = zoomed.arcs.filter { $0.depth == 2 }
        #expect(abs(ring.reduce(0) { $0 + $1.width } - dev.width) < 1e-9)
        // Zoomed in, the deep chain reaches further than from the root.
        #expect(zoomed.arcs.map(\.depth).max()! > root.arcs.map(\.depth).max()!)
    }

    @Test func hitTestingFindsTheArcUnderThePointer() throws {
        let tree = syntheticTree()
        let layout = SunburstLayout.compute(tree: tree, focus: 0, centerRadius: 80, ringWidth: 40)
        let movies = try #require(layout.arcs.first { $0.name == "Movies" })
        let angle = (movies.x0 + movies.x1) / 2 * 2 * .pi
        let hit = layout.hit(angle: angle, radius: 100, frame: layout.frame, focusDepth: 0, centerRadius: 80, ringWidth: 40)
        #expect(hit?.node == movies.node)
        #expect(layout.hit(angle: angle, radius: 50, frame: layout.frame, focusDepth: 0, centerRadius: 80, ringWidth: 40) == nil)
    }

    @Test func layoutOfHundredsOfThousandsOfNodesIsQuickAndBounded() {
        let tree = DiskTree(rootPath: "/big")
        for a in 0..<100 {
            let top = tree.addSynthetic(name: "top\(a)", parent: 0, kind: .folder)
            for b in 0..<40 {
                let mid = tree.addSynthetic(name: "mid\(b)", parent: top, kind: .folder)
                for c in 0..<75 { tree.addSynthetic(name: "f\(c)", parent: mid, kind: .other, size: Int64(1_000_000 + a * 1000 + c), files: 1) }
            }
        }
        #expect(tree.count > 300_000)
        let start = ContinuousClock.now
        let layout = SunburstLayout.compute(tree: tree, focus: 0, rings: 6, centerRadius: 90, ringWidth: 44, minArcPixels: 1.5)
        let took = ContinuousClock.now - start
        #expect(layout.arcs.count < 20_000, "\(layout.arcs.count) arcs")
        #expect(took < .seconds(2), "\(took)")
    }
}

@Suite("Treemap layout")
struct TreemapLayoutTests {
    @Test func tilesFillTheAreaWithoutOverlap() {
        let tree = syntheticTree()
        let map = TreemapLayout.compute(tree: tree, focus: 0, width: 800, height: 500)
        let top = map.tiles.filter { $0.level == 1 }
        #expect(abs(top.reduce(0) { $0 + $1.width * $1.height } - 800 * 500) < 1e-3)
        for (i, a) in top.enumerated() {
            #expect(a.x >= -1e-9 && a.y >= -1e-9 && a.x + a.width <= 800 + 1e-6 && a.y + a.height <= 500 + 1e-6)
            for b in top[(i + 1)...] {
                let overlapW = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
                let overlapH = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
                #expect(overlapW <= 1e-6 || overlapH <= 1e-6, "\(a.name) overlaps \(b.name)")
            }
        }
        // Nested tiles stay inside their parent.
        for tile in map.tiles where tile.level == 2 {
            let parent = top.first { $0.node == tile.parent }!
            #expect(tile.x >= parent.x - 1e-6 && tile.x + tile.width <= parent.x + parent.width + 1e-6)
        }
        #expect(map.hit(x: 1, y: 1) != nil)
    }

    @Test func squarifiedTilesAreNotSlivers() {
        let rects = TreemapLayout.squarify([6, 6, 4, 3, 2, 2, 1], in: (0, 0, 6, 4))
        #expect(rects.count == 7)
        let worst = rects.map { max($0.w / $0.h, $0.h / $0.w) }.max()!
        #expect(worst < 3)
    }
}

// MARK: - Old & Large Files

@Suite("Old & Large Files")
struct PersonalFilesTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func days(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

    static func file(_ name: String, _ size: Int64, kind: PersonalKind, location: String = "Documents",
                     opened: Date?, modified: Date? = nil) -> PersonalFile {
        PersonalFile(path: "/Users/me/\(location)/\(name)", name: name, size: size, kind: kind, modified: modified ?? opened,
                     lastOpened: opened, lastOpenedFromSpotlight: true, location: location)
    }

    static let sample: [PersonalFile] = [
        file("Trip.mov", 8_000_000_000, kind: .video, location: "Movies", opened: days(800)),
        file("Backup.zip", 3_000_000_000, kind: .archive, opened: days(400)),
        file("Xcode.xip", 9_000_000_000, kind: .installer, location: "Downloads", opened: days(45)),
        file("Tool.dmg", 150_000_000, kind: .diskImage, location: "Downloads", opened: days(10)),
        file("Old Tool.pkg", 120_000_000, kind: .installer, location: "Downloads", opened: days(200)),
        file("Thesis.pdf", 400_000_000, kind: .document, opened: days(20)),
        file("Small.mov", 60_000_000, kind: .video, location: "Movies", opened: days(1000)),
    ]

    @Test func thresholdAndSizeBands() {
        var f = PersonalFilter()
        #expect(f.apply(Self.sample, now: Self.now).count == 6)  // default 100 MB drops Small.mov
        f.minimumSize = 50_000_000
        #expect(f.apply(Self.sample, now: Self.now).count == 7)
        f.band = .over5GB
        #expect(Set(f.apply(Self.sample, now: Self.now).map(\.name)) == ["Trip.mov", "Xcode.xip"])
        f.band = .oneTo5GB
        #expect(f.apply(Self.sample, now: Self.now).map(\.name) == ["Backup.zip"])
        f.band = .upTo1GB
        #expect(f.apply(Self.sample, now: Self.now).count == 4)
    }

    @Test func ageByLastOpened() {
        var f = PersonalFilter()
        f.age = .sixMonths
        #expect(Set(f.apply(Self.sample, now: Self.now).map(\.name)) == ["Trip.mov", "Backup.zip", "Old Tool.pkg"])
        f.age = .oneYear
        #expect(Set(f.apply(Self.sample, now: Self.now).map(\.name)) == ["Trip.mov", "Backup.zip"])
        f.age = .twoYears
        #expect(f.apply(Self.sample, now: Self.now).map(\.name) == ["Trip.mov"])
    }

    @Test func recentlyChangedFilesAreNotOld() {
        var f = PersonalFilter()
        f.age = .sixMonths
        let edited = Self.file("Edited.mov", 2_000_000_000, kind: .video, location: "Movies", opened: Self.days(900), modified: Self.days(3))
        #expect(f.apply([edited], now: Self.now).isEmpty)
        let fresh = Self.file("New.mov", 2_000_000_000, kind: .video, location: "Movies", opened: Self.days(2))
        #expect(f.apply([fresh], now: Self.now).isEmpty)
    }

    @Test func kindLocationAndSort() {
        var f = PersonalFilter()
        f.kinds = [.installer, .diskImage]
        #expect(f.apply(Self.sample, now: Self.now).map(\.name) == ["Xcode.xip", "Tool.dmg", "Old Tool.pkg"])
        f.kinds = []
        f.location = "Movies"
        #expect(f.apply(Self.sample, now: Self.now).map(\.name) == ["Trip.mov"])
        f.location = nil
        f.sort = .lastOpened
        #expect(f.apply(Self.sample, now: Self.now).first?.name == "Trip.mov")  // oldest first
        let groups = PersonalFilter.groupedByKind(f.apply(Self.sample, now: Self.now))
        #expect(groups.first?.kind == .installer)
    }

    @Test func installerLeftoversSavedFilter() {
        let f = PersonalFilter.installerLeftovers
        let names = f.apply(Self.sample, now: Self.now).map(\.name)
        // .dmg/.pkg/.xip in Downloads older than 30 days; the 10-day-old .dmg is not one.
        #expect(Set(names) == ["Xcode.xip", "Old Tool.pkg"])
    }

    @Test func collectionLeavesOutAppDataPackagesAndCredentials() throws {
        let home = URL(fileURLWithPath: "/Users/me")
        let tree = DiskTree(rootPath: home.path)
        let big: Int64 = 300_000_000
        func folder(_ name: String, _ parent: Int32) -> Int32 { tree.addSynthetic(name: name, parent: parent, kind: .folder) }
        let library = folder("Library", 0)
        tree.addSynthetic(name: "huge-cache.bin", parent: folder("Caches", library), kind: .other, size: big, files: 1)
        tree.addSynthetic(name: "model.bin", parent: folder(".ollama", 0), kind: .other, size: big, files: 1)
        let downloads = folder("Downloads", 0)
        tree.addSynthetic(name: "Installer.dmg", parent: downloads, kind: .diskImage, size: big, files: 1)
        let pictures = folder("Pictures", 0)
        let photos = tree.addSynthetic(name: "Photos Library.photoslibrary", parent: pictures, kind: .package,
                                       flags: [.package])
        tree.addSynthetic(name: "IMG_0001.heic", parent: folder("originals", photos), kind: .image, size: big, files: 1)
        let apps = folder("Applications", 0)
        let app = tree.addSynthetic(name: "Big.app", parent: apps, kind: .app, flags: [.package, .directory])
        tree.addSynthetic(name: "Payload", parent: folder("Contents", app), kind: .other, size: big, files: 1)
        let docs = folder("Documents", 0)
        tree.addSynthetic(name: "server.pem", parent: docs, kind: .other, size: big, files: 1)
        tree.addSynthetic(name: "notes.sqlite", parent: docs, kind: .other, size: big, files: 1)
        tree.addSynthetic(name: "Holiday.mov", parent: docs, kind: .video, size: big, files: 1)
        tree.addSynthetic(name: "Small.mov", parent: docs, kind: .video, size: 5_000_000, files: 1)

        let result = PersonalFiles.collect(from: tree, home: home, minimumSize: 100_000_000) { _ in nil }
        #expect(Set(result.files.map(\.name)) == ["Installer.dmg", "Holiday.mov", "Big.app"])
        #expect(result.files.first { $0.name == "Big.app" }?.kind == .app)
        #expect(result.files.first { $0.name == "Installer.dmg" }?.location == "Downloads")
        #expect(result.libraries.map(\.name) == ["Photos Library.photoslibrary"])
        #expect(result.libraries.first?.title == "Photos library")
        #expect(result.protectedSkipped == 2)  // the key and the database
    }
}

/// Old & Large Files lists personal files for the user to decide about. They must never show
/// up on Home: not as items, not in its totals, not in its selection.
@Suite("Personal files stay out of Home")
struct PersonalFilesSeparationCanary {
    @Test func smartScanNeverOffersPersonalFiles() async throws {
        let home = try FakeHome()
        let h = home.home
        let personal = [
            try home.file(h.appendingPathComponent("Downloads/Old Installer.dmg"), bytes: 12_000_000),
            try home.file(h.appendingPathComponent("Downloads/Setup.pkg"), bytes: 12_000_000),
            try home.file(h.appendingPathComponent("Movies/Trip.mov"), bytes: 12_000_000),
            try home.file(h.appendingPathComponent("Documents/Archive.zip"), bytes: 12_000_000),
        ]
        // Something Home should find, so the scan is not trivially empty.
        try home.folder("Library/Caches/com.example.app")

        let (tree, _) = await DiskIndexer.index(root: h)
        let found = PersonalFiles.collect(from: tree, home: h, minimumSize: 10_000_000) { _ in nil }
        let canonical = { (p: String) in PathExpander.canonicalSystemAliases(p) }
        #expect(Set(found.files.map { canonical($0.path) }) == Set(personal.map { canonical($0.path) }))

        let summary = await ScanCoordinator(catalog: try RuleCatalog.bundled(), context: home.context()).scan()
        #expect(!summary.items.isEmpty)
        for item in summary.items {
            for member in item.members {
                let m = canonical(member.path)
                for p in personal.map({ canonical($0.path) }) {
                    #expect(!(p == m || p.hasPrefix(m + "/")), "\(item.ruleID) reached personal file \(p)")
                }
            }
        }
    }

    /// The two features share no types: the personal-files code never makes a ScanItem and the
    /// Home code never reads personal files.
    @Test func codePathsDoNotMeet() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func read(_ rel: String) throws -> String { try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) }
        let personalSide = ["Packages/ScanEngine/Sources/ScanEngine/PersonalFiles.swift", "App/Sources/OldLargeView.swift",
                            "App/Sources/OldLargeStore.swift", "Packages/ScanEngine/Sources/ScanEngine/Duplicates.swift",
                            "App/Sources/DuplicatesView.swift", "App/Sources/DuplicatesStore.swift"]
        for file in personalSide {
            let text = try read(file)
            for token in ["ScanItem", "ScanStore", "ScanCoordinator", "selection.insert(item", "SafetyTier.safe"] {
                #expect(!text.contains(token), "\(file) mentions \(token)")
            }
        }
        let smartSide = ["Packages/ScanEngine/Sources/ScanEngine/ScanCoordinator.swift", "App/Sources/ScanStore.swift",
                         "App/Sources/HomeView.swift", "App/Sources/HomeExtras.swift", "App/Sources/ScanOverview.swift",
                         "App/Sources/SmartCare.swift", "App/Sources/ResultsView.swift"]
        for file in smartSide {
            let text = try read(file)
            for token in ["PersonalFile", "OldLarge", "PersonalFilter", "Duplicate"] {
                #expect(!text.contains(token), "\(file) mentions \(token)")
            }
        }
    }
}
