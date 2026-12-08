import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import CleanerCore
@testable import ScanEngine

@Suite("Similar Photos")
struct SimilarPhotosTests {
    private func photo(_ path: String, size: Int64 = 1_000_000, w: Int = 4000, h: Int = 3000, sharp: Double = 100,
                       hash: UInt64 = 0) -> PhotoMetrics {
        PhotoMetrics(path: path, size: size, pixelWidth: w, pixelHeight: h, sharpness: sharp, dHash: hash)
    }

    @Test func dHashAndHamming() {
        let rising = (0..<8).flatMap { _ in (0..<9).map { UInt8($0 * 20) } }
        let falling = (0..<8).flatMap { _ in (0..<9).map { UInt8(200 - $0 * 20) } }
        #expect(SimilarPhotos.dHash(gray9x8: rising) == UInt64.max)
        #expect(SimilarPhotos.dHash(gray9x8: falling) == 0)
        #expect(SimilarPhotos.hamming(0b1011, 0b0001) == 2)
    }

    @Test func sharpEdgesScoreHigherThanSmoothGradients() {
        let w = 32, h = 32
        let checker = (0..<(w * h)).map { i in UInt8(((i % w) / 2 + (i / w) / 2) % 2 == 0 ? 0 : 255) }
        let smooth = (0..<(w * h)).map { i in UInt8((i % w) * 8) }
        #expect(SimilarPhotos.sharpness(gray: checker, width: w, height: h) > SimilarPhotos.sharpness(gray: smooth, width: w, height: h) * 10)
    }

    @Test func groupsNeedCloseHashesAndConfirmation() {
        let items = [photo("/a", hash: 0), photo("/b", hash: 0b111), photo("/c", hash: UInt64.max), photo("/d", hash: 0b1)]
        #expect(SimilarPhotos.group(items) == [[0, 1, 3]])
        // Vision says /b is a different scene: it leaves the group.
        #expect(SimilarPhotos.group(items) { a, b in a != 1 && b != 1 } == [[0, 3]])
    }

    @Test func aChainOfLooselyAlikeShotsIsNotOneGroup() {
        // a~b and b~c, but a and c are far apart: only a and b group.
        let items = [photo("/a", hash: 0), photo("/b", hash: 0x3F), photo("/c", hash: 0xFFF)]
        #expect(SimilarPhotos.group(items, maxHamming: 6) == [[0, 1]])
    }

    @Test func bestShotPrefersEditedThenSharpThenLargest() {
        #expect(SimilarPhotos.best([photo("/IMG_1.jpg"), photo("/IMG_1 (edited).jpg")]) == (1, "Edited"))
        #expect(SimilarPhotos.best([photo("/a.jpg", sharp: 100), photo("/b.jpg", sharp: 200)]) == (1, "Sharpest"))
        #expect(SimilarPhotos.best([photo("/a.jpg", w: 1000, h: 800), photo("/b.jpg", w: 4000, h: 3000)]) == (1, "Largest"))
        #expect(SimilarPhotos.best([photo("/a.jpg", size: 9), photo("/b.jpg", size: 5)]).reason == "Largest file")
    }

    @Test func oneInEveryGroupAlwaysStaysUnticked() {
        let g = SimilarGroup(members: [photo("/a"), photo("/b"), photo("/c")], best: 0, reason: "Sharpest")
        var s = SimilarSelection()
        #expect(s.ticked.isEmpty)
        s.toggle("/a", in: g)
        s.toggle("/b", in: g)
        #expect(!s.canTick("/c", in: g))
        s.toggle("/c", in: g)
        #expect(s.ticked == ["/a", "/b"])
        #expect(s.freedBytes([g]) == 2_000_000)
        s.toggle("/a", in: g)
        #expect(s.canTick("/c", in: g))
    }

    @Test func findsTwoTakesOfOneSceneAndLeavesADifferentOneAlone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macnolia-photos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ name: String, shift: CGFloat, circles: Bool) throws -> String {
            let w = 320, h = 240
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(red: 0.95, green: 0.8, blue: 0.2, alpha: 1))
            if circles {
                ctx.fillEllipse(in: CGRect(x: 100 + shift, y: 70, width: 110, height: 110))
                ctx.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.2, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: 50))
            } else {
                for i in 0..<12 { ctx.fill(CGRect(x: i * 28, y: 0, width: 12, height: h)) }
            }
            let url = dir.appendingPathComponent(name)
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
            #expect(CGImageDestinationFinalize(dest))
            return url.path
        }
        let a = try write("take1.png", shift: 0, circles: true)
        let b = try write("take2.png", shift: 4, circles: true)
        let c = try write("stripes.png", shift: 0, circles: false)
        let report = SimilarPhotos.find([(a, 200_000), (b, 210_000), (c, 200_000)])
        #expect(report.examined == 3)
        #expect(report.groups.count == 1)
        #expect(Set(report.groups.first?.members.map(\.path) ?? []) == [a, b])
    }

    @Test func exactCopiesAreLeftToDuplicates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macnolia-exact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data((0..<150_000).map { _ in UInt8.random(in: 0...255) })
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg"), c = dir.appendingPathComponent("c.jpg")
        try bytes.write(to: a)
        try bytes.write(to: b)
        try Data(bytes.reversed()).write(to: c)
        let out = SimilarPhotos.withoutExactCopies([(a.path, 150_000), (b.path, 150_000), (c.path, 150_000)], isCancelled: { false })
        #expect(out.skipped == 1)
        #expect(out.files.count == 2)
        #expect(out.files.contains { $0.path == c.path })
    }
}

@Suite struct CollectorOverlapTests {
    @Test func oneMemberAggregateCoversOnlyItsMember() async {
        let collector = Collector(emit: { _ in })
        let folder = URL(fileURLWithPath: "/tmp/macnolia-x/Logs")
        let temp = ScanItem(id: "temp|one", url: folder, memberCount: 1, members: [folder.appendingPathComponent("a.tmp")],
                            title: "Temp", size: ByteCount(10), tier: .safe, ruleID: "temp", group: .leftovers, owner: "macOS")
        let inside = ScanItem(id: "logs|app", url: folder.appendingPathComponent("App"), title: "App logs",
                              size: ByteCount(20), tier: .safe, ruleID: "logs", group: .logs, owner: "App")
        #expect(await collector.add(temp))
        #expect(await collector.add(inside))
        #expect(await collector.summary(duration: 0, cancelled: false).items.count == 2)
    }
}
