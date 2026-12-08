import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import Vision

/// What Similar Photos knows about one image: read from a small thumbnail, never from the
/// full file more than once, and never from a file whose data is only in iCloud.
public struct PhotoMetrics: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var size: Int64
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Variance of the Laplacian on a 256 px grey thumbnail: higher is sharper.
    public var sharpness: Double
    /// 64-bit difference hash of a 9 × 8 grey thumbnail.
    public var dHash: UInt64
    public var modified: Date?

    public var pixels: Int { pixelWidth * pixelHeight }
    public var name: String { (path as NSString).lastPathComponent }
    public var isEdited: Bool { SimilarPhotos.isEdited(name: name) }

    public init(path: String, size: Int64, pixelWidth: Int, pixelHeight: Int, sharpness: Double, dHash: UInt64,
                modified: Date? = nil) {
        self.path = path
        self.size = size
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.sharpness = sharpness
        self.dHash = dHash
        self.modified = modified
    }
}

/// Photos that look alike, with the one Macnolia would keep and why.
public struct SimilarGroup: Sendable, Hashable, Identifiable {
    public var id: String { members.map(\.path).sorted().joined(separator: "|") }
    public var members: [PhotoMetrics]
    /// Index into `members` of the suggested best shot.
    public var best: Int
    public var reason: String

    public var bestShot: PhotoMetrics { members[best] }
    /// What letting go of everything but the best shot would free.
    public var reclaimable: Int64 { members.enumerated().filter { $0.offset != best }.reduce(0) { $0 + $1.element.size } }
}

public struct SimilarReport: Sendable {
    public var groups: [SimilarGroup]
    public var examined: Int
    public var cloudOnlySkipped: Int
    public var unreadable: Int
    public var wasCancelled: Bool
    /// Byte-identical copies left out: Duplicates already offers those.
    public var exactCopiesSkipped: Int = 0

    public var reclaimable: Int64 { groups.reduce(0) { $0 + $1.reclaimable } }
    public static let empty = SimilarReport(groups: [], examined: 0, cloudOnlySkipped: 0, unreadable: 0, wasCancelled: false)
}

public struct SimilarProgress: Sendable, Equatable {
    public var done: Int = 0
    public var total: Int = 0
    public init() {}
}

/// Ticks for Similar Photos: nothing is ticked for the user, and one photo in every group
/// always stays unticked.
public struct SimilarSelection: Sendable, Equatable {
    public private(set) var ticked: Set<String> = []
    public init() {}

    public func canTick(_ path: String, in group: SimilarGroup) -> Bool {
        if ticked.contains(path) { return true }
        let others = group.members.filter { $0.path != path }
        return others.contains { !ticked.contains($0.path) }
    }

    public mutating func toggle(_ path: String, in group: SimilarGroup) {
        if ticked.remove(path) != nil { return }
        guard canTick(path, in: group) else { return }
        ticked.insert(path)
    }

    public mutating func keepOnly(_ groups: [SimilarGroup]) {
        let paths = Set(groups.flatMap { $0.members.map(\.path) })
        ticked.formIntersection(paths)
    }

    public mutating func clear() { ticked = [] }

    public func freedBytes(_ groups: [SimilarGroup]) -> Int64 {
        groups.flatMap(\.members).filter { ticked.contains($0.path) }.reduce(0) { $0 + $1.size }
    }
}

public enum SimilarPhotos {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "dng", "cr3",
                                                      "nef", "arw", "raw", "webp"]
    /// Smallest photo considered (icons and UI images are smaller).
    public static let minimumSize: Int64 = 100_000

    // MARK: Pure parts (unit-tested)

    /// Difference hash from a 9 × 8 grey image (row-major, 72 bytes).
    public static func dHash(gray9x8 g: [UInt8]) -> UInt64 {
        precondition(g.count == 72)
        var h: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                h <<= 1
                if g[y * 9 + x] < g[y * 9 + x + 1] { h |= 1 }
            }
        }
        return h
    }

    public static func hamming(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// Variance of the 4-neighbour Laplacian.
    public static func sharpness(gray g: [UInt8], width w: Int, height h: Int) -> Double {
        guard w > 2, h > 2, g.count >= w * h else { return 0 }
        var sum = 0.0, sq = 0.0, n = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Double(g[y * w + x])
                let l = Double(g[y * w + x - 1]) + Double(g[y * w + x + 1]) + Double(g[(y - 1) * w + x]) + Double(g[(y + 1) * w + x]) - 4 * c
                sum += l
                sq += l * l
                n += 1
            }
        }
        let mean = sum / n
        return sq / n - mean * mean
    }

    public static func isEdited(name: String) -> Bool {
        let n = name.lowercased()
        return n.contains("edited") || n.contains("_edit") || n.contains("-edit") || n.contains(" edit")
    }

    /// Groups items whose hashes are within `maxHamming` and that `confirm` agrees on
    /// (Vision's feature distance in the app). Single items are dropped.
    public static func group(_ items: [PhotoMetrics], maxHamming: Int = 12,
                             confirm: (Int, Int) -> Bool = { _, _ in true }) -> [[Int]] {
        // Complete linkage: a photo joins a group only if it looks like every photo already in
        // it, so a chain of loosely alike shots never becomes one group.
        var assigned = [Bool](repeating: false, count: items.count)
        var groups: [[Int]] = []
        for i in items.indices where !assigned[i] {
            var members = [i]
            for j in (i + 1)..<items.count where !assigned[j] {
                if members.allSatisfy({ hamming(items[$0].dHash, items[j].dHash) <= maxHamming }),
                   members.allSatisfy({ confirm($0, j) }) {
                    members.append(j)
                }
            }
            if members.count > 1 {
                for m in members { assigned[m] = true }
                groups.append(members)
            }
        }
        return groups
    }

    /// The photo to keep, and the reason in a few words. An edited copy wins (the user worked
    /// on it); then one clearly sharper (by 15 %); then the most pixels; then the largest file.
    public static func best(_ m: [PhotoMetrics]) -> (index: Int, reason: String) {
        precondition(!m.isEmpty)
        if let e = m.indices.first(where: { m[$0].isEdited }), m.filter(\.isEdited).count == 1 {
            return (e, "Edited")
        }
        let bySharp = m.indices.sorted { m[$0].sharpness > m[$1].sharpness }
        if m.count > 1, m[bySharp[0]].sharpness > m[bySharp[1]].sharpness * 1.15 {
            return (bySharp[0], "Sharpest")
        }
        let byPixels = m.indices.sorted { (m[$0].pixels, m[$0].size) > (m[$1].pixels, m[$1].size) }
        if m.count > 1, m[byPixels[0]].pixels > m[byPixels[1]].pixels {
            return (byPixels[0], "Largest")
        }
        let bySize = m.indices.sorted { m[$0].size > m[$1].size }
        return (bySize[0], "Largest file")
    }

    // MARK: Reading images

    /// Whether the file's data is only in iCloud. Such files are never opened, so nothing is
    /// downloaded.
    public static func isDataless(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return true }
        return st.st_flags & UInt32(SF_DATALESS) != 0
    }

    static func thumbnail(_ path: String, maxPixel: Int) -> (CGImage, width: Int, height: Int)? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                     kCGImageSourceShouldCacheImmediately: false]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return (img, w, h)
    }

    static func gray(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: width * height)
        buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return buf
    }

    /// Reads one photo's metrics and its Vision feature print. Nil when it cannot be read or is
    /// only in iCloud.
    public static func analyse(_ path: String, size: Int64) -> (PhotoMetrics, VNFeaturePrintObservation?)? {
        guard !isDataless(path), let (thumb, w, h) = thumbnail(path, maxPixel: 512) else { return nil }
        let small = gray(thumb, width: 9, height: 8)
        let tw = min(256, thumb.width), th = max(1, Int(Double(thumb.height) * Double(tw) / Double(max(1, thumb.width))))
        let sharp = sharpness(gray: gray(thumb, width: tw, height: th), width: tw, height: th)
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        let metrics = PhotoMetrics(path: path, size: size, pixelWidth: w > 0 ? w : thumb.width, pixelHeight: h > 0 ? h : thumb.height,
                                   sharpness: sharp, dHash: dHash(gray9x8: small), modified: modified)
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFit
        let handler = VNImageRequestHandler(cgImage: thumb, options: [:])
        try? handler.perform([request])
        return (metrics, request.results?.first)
    }

    /// Feature distance under which two photos count as the same shot (Vision's prints for
    /// near-identical photos sit well below this; different scenes above 0.6).
    public static let featureThreshold: Float = 0.35

    /// Leaves one copy of each set of byte-identical photos (the one Duplicates would keep), so
    /// Similar Photos never shows the same pair Duplicates already offers.
    static func withoutExactCopies(_ files: [(path: String, size: Int64)],
                                   isCancelled: @escaping @Sendable () -> Bool) -> (files: [(path: String, size: Int64)], skipped: Int) {
        let dupes = DuplicateFinder.find(paths: files.map(\.path), options: DuplicateOptions(minimumSize: minimumSize),
                                         isCancelled: isCancelled)
        let drop = Set(dupes.groups.flatMap { g in g.copies.map(\.path).filter { $0 != g.keeper } })
        return (files.filter { !drop.contains($0.path) }, drop.count)
    }

    /// Finds groups of similar photos among `paths` (with their sizes).
    public static func find(_ all: [(path: String, size: Int64)], isCancelled: @escaping @Sendable () -> Bool = { false },
                            progress: @escaping @Sendable (SimilarProgress) -> Void = { _ in }) -> SimilarReport {
        let (files, exactCopies) = withoutExactCopies(all, isCancelled: isCancelled)
        /// Results gathered from the parallel readers, guarded by its lock.
        final class Gather: @unchecked Sendable {
            let lock = NSLock()
            var report = SimilarReport.empty
            var items: [PhotoMetrics] = []
            var prints: [VNFeaturePrintObservation?] = []
            var progress = SimilarProgress()
        }
        let g = Gather()
        g.progress.total = files.count
        // Read in parallel; Vision and ImageIO are safe to use from several threads.
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            if isCancelled() { return }
            let f = files[i]
            let dataless = isDataless(f.path)
            let result = dataless ? nil : analyse(f.path, size: f.size)
            g.lock.lock()
            if dataless { g.report.cloudOnlySkipped += 1 }
            else if let (m, print) = result { g.items.append(m); g.prints.append(print) }
            else { g.report.unreadable += 1 }
            g.progress.done += 1
            let snapshot = g.progress
            g.lock.unlock()
            if snapshot.done % 25 == 0 || snapshot.done == snapshot.total { progress(snapshot) }
        }
        var report = g.report
        report.exactCopiesSkipped = exactCopies
        // Threads finish in any order; sort by path so the groups come out the same every run.
        let order = g.items.indices.sorted { g.items[$0].path.localizedStandardCompare(g.items[$1].path) == .orderedAscending }
        let items = order.map { g.items[$0] }
        let prints = order.map { g.prints[$0] }
        if isCancelled() { report.wasCancelled = true; return report }
        report.examined = items.count
        let groups = group(items) { a, b in
            guard let pa = prints[a], let pb = prints[b] else { return false }
            var d: Float = 1
            do { try pa.computeDistance(&d, to: pb) } catch { return false }
            return d <= featureThreshold
        }
        report.groups = groups.map { idx in
            let members = idx.map { items[$0] }
            let b = best(members)
            return SimilarGroup(members: members, best: b.index, reason: b.reason)
        }.sorted { $0.reclaimable > $1.reclaimable }
        return report
    }
}

extension DiskTree {
    /// Photos that Similar Photos may look at: the user's own images of 100 KB or more, with the
    /// same exclusions as Duplicates (~/Library, hidden folders, packages such as the Photos
    /// library, git trees, credentials). Cloud-only files are counted, never opened.
    public func similarPhotoCandidates(home: URL) -> (files: [(path: String, size: Int64)], cloudOnly: Int) {
        let c = duplicateCandidates(minimumSize: SimilarPhotos.minimumSize, home: home)
        let files: [(path: String, size: Int64)] = c.paths.compactMap { path in
            guard SimilarPhotos.imageExtensions.contains((path as NSString).pathExtension.lowercased()),
                  let id = find(path: path), let node = node(id), node.size >= SimilarPhotos.minimumSize else { return nil }
            return (path, node.size)
        }
        return (files, c.cloudOnly)
    }

    /// Photos libraries in the index: shown as information only, never looked inside.
    public func photoLibraries() -> [LibraryRow] {
        personalCandidates(minimumSize: 1).compactMap { c in
            let ext = (c.node.name as NSString).pathExtension.lowercased()
            guard ["photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary"].contains(ext) else { return nil }
            return LibraryRow(path: c.path, name: c.node.name, size: c.node.size, title: "Photos library")
        }
    }
}
