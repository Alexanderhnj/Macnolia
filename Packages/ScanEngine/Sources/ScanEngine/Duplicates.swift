import CryptoKit
import Darwin
import Foundation
import SafetyGuard
import Synchronization

// Duplicates: identical files found by content, for the user to review.
//
// Read-only. Files are grouped by size, then by a hash of their first and last 64 KB, then by a
// full SHA-256 of their content. Files only in iCloud are never opened (opening would download
// them). Hard links are one file, not copies. APFS clones are detected so the space a removal
// would free is stated honestly.

/// One copy of a duplicated file.
public struct DuplicateCopy: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var size: Int64
    public var created: Date?
    public var modified: Date?
    public var fileID: UInt64
    /// Bytes this copy does not share with any clone (APFS); nil when the volume cannot tell.
    public var privateSize: Int64?
    /// APFS clone family: copies with the same clone id share their storage.
    public var cloneID: UInt64?

    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, size: Int64, created: Date? = nil, modified: Date? = nil, fileID: UInt64 = 0,
                privateSize: Int64? = nil, cloneID: UInt64? = nil) {
        self.path = path
        self.size = size
        self.created = created
        self.modified = modified
        self.fileID = fileID
        self.privateSize = privateSize
        self.cloneID = cloneID
    }
}

/// A set of files with identical content.
public struct DuplicateGroup: Sendable, Hashable, Identifiable {
    public var id: String { digest }
    /// SHA-256 of the content, hex.
    public var digest: String
    public var size: Int64
    public var copies: [DuplicateCopy]
    /// The copy suggested to keep. A suggestion only: nothing is ever ticked for the user.
    public var keeper: String
    public var keeperReason: String
    /// Some copies share storage (APFS clones): removing one frees little or nothing.
    public var sharesStorage: Bool
    /// What removing every copy but the keeper would free, counting shared storage once.
    public var reclaimable: Int64

    public var kind: NodeKind { NodeKind.classify(name: (keeper as NSString).lastPathComponent, isDirectory: false) }
}

public struct DuplicateOptions: Sendable, Hashable {
    /// Files smaller than this are skipped.
    public var minimumSize: Int64 = 1_000_000
    /// Bytes read from each end of a file for the quick hash.
    public var edgeBytes = 64 * 1024
    /// Files hashed at the same time.
    public var parallel = 6

    public init(minimumSize: Int64 = 1_000_000) {
        self.minimumSize = minimumSize
    }
}

public struct DuplicateProgress: Sendable, Hashable {
    public enum Stage: Int, Sendable, Hashable { case sizes, edges, content, done }
    public var stage: Stage = .sizes
    public var done = 0
    public var total = 0
    public var bytesHashed: Int64 = 0

    public init(stage: Stage = .sizes, done: Int = 0, total: Int = 0, bytesHashed: Int64 = 0) {
        self.stage = stage
        self.done = done
        self.total = total
        self.bytesHashed = bytesHashed
    }
}

public struct DuplicateReport: Sendable {
    public var groups: [DuplicateGroup]
    public var candidates: Int
    public var sameSize: Int
    public var sameEdges: Int
    public var bytesHashed: Int64
    public var hardLinksSkipped: Int
    public var cloudOnlySkipped: Int
    public var unreadable: Int
    public var duration: Duration
    public var wasCancelled: Bool

    public var reclaimable: Int64 { groups.reduce(0) { $0 + $1.reclaimable } }
    public var duplicateCopies: Int { groups.reduce(0) { $0 + $1.copies.count - 1 } }

    public static let empty = DuplicateReport(groups: [], candidates: 0, sameSize: 0, sameEdges: 0, bytesHashed: 0,
                                              hardLinksSkipped: 0, cloudOnlySkipped: 0, unreadable: 0,
                                              duration: .zero, wasCancelled: false)
}

public enum DuplicateFinder {
    /// Finds identical files among `paths`. `isCancelled` is polled between files and chunks.
    public static func find(paths: [String], options: DuplicateOptions = DuplicateOptions(),
                            isCancelled: @escaping @Sendable () -> Bool = { false },
                            progress: (@Sendable (DuplicateProgress) -> Void)? = nil) -> DuplicateReport {
        let clock = ContinuousClock()
        let start = clock.now
        var report = DuplicateReport.empty
        report.candidates = paths.count

        // 1. Size. One entry per file (hard links collapse onto their first path).
        progress?(DuplicateProgress(stage: .sizes, done: 0, total: paths.count))
        var seen = Set<FileKey>()
        var bySize: [Int64: [DuplicateCopy]] = [:]
        for path in paths {
            if isCancelled() { report.wasCancelled = true; break }
            guard let info = FileInfo.read(path) else { report.unreadable += 1; continue }
            guard info.isRegular, info.size >= options.minimumSize else { continue }
            if info.isDataless { report.cloudOnlySkipped += 1; continue }
            if !seen.insert(FileKey(device: info.device, fileID: info.fileID)).inserted {
                report.hardLinksSkipped += 1
                continue
            }
            bySize[info.size, default: []].append(info.copy(path: path))
        }
        let sizeGroups = bySize.values.filter { $0.count > 1 }
        report.sameSize = sizeGroups.reduce(0) { $0 + $1.count }

        // 2. First and last 64 KB.
        let edgeInputs = sizeGroups.flatMap { $0 }
        let hashed = Counter()
        let edges = hashAll(edgeInputs, parallel: options.parallel, isCancelled: isCancelled) { copy in
            let digest = Hashing.edges(copy.path, size: copy.size, edge: options.edgeBytes)
            let n = hashed.add(1)
            if n % 64 == 0 { progress?(DuplicateProgress(stage: .edges, done: n, total: edgeInputs.count)) }
            return digest
        }
        var byEdges: [String: [DuplicateCopy]] = [:]
        for (copy, digest) in zip(edgeInputs, edges) {
            guard let digest else { report.unreadable += 1; continue }
            byEdges["\(copy.size):\(digest)", default: []].append(copy)
        }
        let edgeGroups = byEdges.values.filter { $0.count > 1 }
        report.sameEdges = edgeGroups.reduce(0) { $0 + $1.count }
        if isCancelled() { report.wasCancelled = true }

        // 3. Full content, streamed.
        let fullInputs = edgeGroups.flatMap { $0 }
        let bytes = Counter()
        let done = Counter()
        let total = fullInputs.count
        let full = hashAll(fullInputs, parallel: options.parallel, isCancelled: isCancelled) { copy in
            let digest = Hashing.full(copy.path, isCancelled: isCancelled) { bytes.add($0) }
            let n = done.add(1)
            progress?(DuplicateProgress(stage: .content, done: n, total: total, bytesHashed: Int64(bytes.value)))
            return digest
        }
        report.bytesHashed = Int64(bytes.value) + Int64(edgeInputs.count * options.edgeBytes * 2)
        var byContent: [String: [DuplicateCopy]] = [:]
        for (copy, digest) in zip(fullInputs, full) {
            guard let digest else { continue }
            byContent[digest, default: []].append(copy)
        }
        if isCancelled() { report.wasCancelled = true }

        report.groups = byContent.compactMap { digest, copies in
            copies.count > 1 ? makeGroup(digest: digest, copies: copies) : nil
        }
        .sorted { ($0.reclaimable, $0.size) > ($1.reclaimable, $1.size) }
        report.duration = clock.now - start
        progress?(DuplicateProgress(stage: .done, done: total, total: total, bytesHashed: report.bytesHashed))
        return report
    }

    /// Builds a group: picks a keeper and works out what removing the other copies would free.
    public static func makeGroup(digest: String, copies: [DuplicateCopy], home: String = SafetyGuard.currentHome.path) -> DuplicateGroup {
        let (keeper, reason) = KeeperChoice.choose(copies, home: home)
        let ordered = [keeper] + copies.filter { $0.path != keeper.path }.sorted { $0.path < $1.path }
        // Storage: copies in the same clone family share blocks. Removing a copy frees only its
        // private bytes, and a whole family's shared bytes only when no member is kept.
        var sharesStorage = false
        var families: [UInt64: [DuplicateCopy]] = [:]
        var loose: [DuplicateCopy] = []
        for c in ordered {
            if let id = c.cloneID, let priv = c.privateSize, priv < c.size { families[id, default: []].append(c) } else { loose.append(c) }
        }
        var freed: Int64 = 0
        for c in loose where c.path != keeper.path { freed += c.privateSize ?? c.size }
        for (_, members) in families {
            sharesStorage = true
            let keepsOne = members.contains { $0.path == keeper.path }
            let removed = members.filter { $0.path != keeper.path }
            let privateBytes = removed.reduce(Int64(0)) { $0 + ($1.privateSize ?? 0) }
            if keepsOne {
                freed += privateBytes
            } else {
                // The shared blocks go too, but only once the last member of the family goes.
                let shared = max(0, (members.first?.size ?? 0) - (members.first?.privateSize ?? 0))
                freed += privateBytes + shared
            }
        }
        return DuplicateGroup(digest: digest, size: keeper.size, copies: ordered, keeper: keeper.path,
                              keeperReason: reason, sharesStorage: sharesStorage, reclaimable: freed)
    }

    /// Runs `work` on every input with a fixed number of threads. Each thread asks the kernel
    /// never to download iCloud placeholders, so a file that turned cloud-only fails to open
    /// instead of being fetched.
    static func hashAll(_ inputs: [DuplicateCopy], parallel: Int, isCancelled: @escaping @Sendable () -> Bool,
                        work: @escaping @Sendable (DuplicateCopy) -> String?) -> [String?] {
        guard !inputs.isEmpty else { return [] }
        let results = ResultBox(count: inputs.count)
        let next = Counter()
        let workers = max(1, min(parallel, inputs.count))
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
            while !isCancelled() {
                let i = next.add(1) - 1
                guard i < inputs.count else { break }
                results.set(i, work(inputs[i]))
            }
        }
        return results.values
    }
}

/// Picks the copy to keep, with a reason a person can check.
public enum KeeperChoice {
    /// Folders people organise themselves rank above places files land on their own.
    static func placeRank(_ path: String, home: String) -> Int {
        let rel = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : path
        let top = rel.split(separator: "/").first.map(String.init) ?? ""
        switch top {
        case "Downloads": return 3
        case "Desktop": return 2
        case "Library", ".Trash": return 4
        default: return rel.contains("/tmp/") || rel.hasPrefix("tmp/") ? 3 : 0
        }
    }

    public static func choose(_ copies: [DuplicateCopy], home: String) -> (DuplicateCopy, String) {
        precondition(!copies.isEmpty)
        let ranked = copies.sorted { a, b in
            let ra = placeRank(a.path, home: home), rb = placeRank(b.path, home: home)
            if ra != rb { return ra < rb }
            let ca = a.created ?? .distantFuture, cb = b.created ?? .distantFuture
            if ca != cb { return ca < cb }
            if a.path.count != b.path.count { return a.path.count < b.path.count }
            return a.path < b.path
        }
        let keeper = ranked[0]
        let others = ranked.dropFirst()
        let r = placeRank(keeper.path, home: home)
        let reason: String
        if others.contains(where: { placeRank($0.path, home: home) > r }) {
            reason = r == 0 ? "In a folder you organise, not in Downloads or on the Desktop" : "In a more lasting place than the other copies"
        } else if let c = keeper.created, others.allSatisfy({ ($0.created ?? .distantFuture) > c }) {
            reason = "The oldest copy, likely the original"
        } else if others.allSatisfy({ $0.path.count > keeper.path.count }) {
            reason = "The shortest path"
        } else {
            reason = "First by name; the copies are otherwise alike"
        }
        return (keeper, reason)
    }
}

/// The user's ticks in one group, with the rule that at least one copy always stays unticked.
public struct DuplicateSelection: Sendable, Hashable {
    public private(set) var ticked: Set<String> = []

    public init() {}

    /// Ticks or unticks a copy. Refuses (returns false) to tick the last unticked copy of a group.
    @discardableResult
    public mutating func toggle(_ path: String, in group: DuplicateGroup) -> Bool {
        if ticked.contains(path) {
            ticked.subtract([path])
            return true
        }
        guard canTick(path, in: group) else { return false }
        ticked.insert(path)
        return true
    }

    public func canTick(_ path: String, in group: DuplicateGroup) -> Bool {
        guard group.copies.contains(where: { $0.path == path }), !ticked.contains(path) else { return false }
        let tickedHere = group.copies.filter { ticked.contains($0.path) }.count
        return tickedHere + 1 < group.copies.count
    }

    public func isTicked(_ path: String) -> Bool { ticked.contains(path) }

    public mutating func clear() { ticked = [] }

    /// Bytes the ticked copies would free, counting clones honestly.
    public func freedBytes(_ groups: [DuplicateGroup]) -> Int64 {
        var total: Int64 = 0
        for g in groups {
            let removed = g.copies.filter { ticked.contains($0.path) }
            guard !removed.isEmpty else { continue }
            let kept = g.copies.filter { !ticked.contains($0.path) }
            for c in removed {
                if let id = c.cloneID, let priv = c.privateSize, priv < c.size {
                    let familyKept = kept.contains { $0.cloneID == id }
                    let firstRemovedOfFamily = removed.first { $0.cloneID == id }?.path == c.path
                    total += priv + (!familyKept && firstRemovedOfFamily ? c.size - priv : 0)
                } else {
                    total += c.privateSize ?? c.size
                }
            }
        }
        return total
    }

    /// Ticked copies that still exist in `groups` (drops paths from older results).
    public mutating func keepOnly(_ groups: [DuplicateGroup]) {
        let all = Set(groups.flatMap { $0.copies.map(\.path) })
        ticked = ticked.intersection(all)
    }
}

// MARK: Candidates

extension DiskTree {
    /// Folder names whose contents are tools' working files, never the user's copies.
    public static let duplicateSkipFolders: Set<String> = [
        "node_modules", ".git", ".build", "DerivedData", "Pods", "Carthage", ".venv", "venv", "__pycache__",
        ".gradle", ".next", ".nuxt", ".turbo", ".parcel-cache", "target", ".cargo", ".swiftpm", "bower_components",
        ".tox", ".mypy_cache", ".pytest_cache", "site-packages", "vendor", "SourcePackages", "Intermediates.noindex",
        "Index.noindex", "ModuleCache.noindex", "xcuserdata",
    ]

    /// Children that mark a "Build" folder as Xcode's.
    static let buildMarkers: Set<String> = ["Products", "Intermediates.noindex", "SourcePackages", "Index.noindex"]

    /// Files that could be duplicates: the user's own files, outside ~/Library, dot-folders,
    /// packages (apps, libraries, documents saved as packages), git working trees (their files
    /// are managed by git) and build or dependency folders.
    /// Cloud-only files are left out; they are never opened.
    public func duplicateCandidates(minimumSize: Int64, home: URL) -> (paths: [String], cloudOnly: Int, protected: Int) {
        let raw: [(String, Bool)] = storage.withLock { s in
            var blocked = [Bool](repeating: false, count: s.count)
            // Folders recognised by what is inside them: git working trees (a ".git" folder or
            // file) and Xcode build folders.
            for i in 1..<max(1, s.count) {
                let p = Int(s.parent[i])
                guard p > 0 else { continue }
                let name = s.names[i]
                if name == ".git" { blocked[p] = true }
                if DiskTree.buildMarkers.contains(name), ["Build", "build"].contains(s.names[p]) { blocked[p] = true }
            }
            var out: [(String, Bool)] = []
            for i in 1..<max(1, s.count) {
                let p = Int(s.parent[i])
                if blocked[p] || blocked[i] { blocked[i] = true; continue }
                let name = s.names[i]
                let flags = NodeFlags(rawValue: s.flags[i])
                if name.hasPrefix(".") || (p == 0 && name == "Library") || DiskTree.duplicateSkipFolders.contains(name)
                    || flags.contains(.package) || flags.contains(.mountPoint) {
                    blocked[i] = true
                    continue
                }
                if flags.contains(.directory) { continue }
                let kind = NodeKind(rawValue: s.kind[i]) ?? .other
                if kind == .smallFiles { continue }
                if flags.contains(.cloudOnly) { out.append((DiskTree.path(s, Int32(i)), true)); continue }
                // Allocated size can be below the logical size (clones, compression), so take a
                // margin here; the finder checks the real length.
                if s.size[i] * 2 >= minimumSize { out.append((DiskTree.path(s, Int32(i)), false)) }
            }
            return out
        }
        var paths: [String] = []
        var cloud = 0
        var protected = 0
        var repoCache: [String: Bool] = [:]
        for (path, isCloud) in raw {
            if isCloud { cloud += 1; continue }
            if DiskTree.isInGitWorkTree(path, stopAt: rootPath, cache: &repoCache) { continue }
            let url = URL(fileURLWithPath: path)
            if SafetyGuard.sensitiveContent(for: url) != nil
                || SafetyGuard.protection(for: url, home: home).map({ !PersonalFiles.allowsListing($0) }) == true {
                protected += 1
                continue
            }
            paths.append(path)
        }
        return (paths, cloud, protected)
    }
}

extension DiskTree {
    /// Whether a folder above `path` (up to `stopAt`) holds a ".git" folder or file. Worktrees
    /// have a small ".git" file that the index folds into "small files", so this asks the disk.
    static func isInGitWorkTree(_ path: String, stopAt: String, cache: inout [String: Bool]) -> Bool {
        var dir = (path as NSString).deletingLastPathComponent
        var visited: [String] = []
        var answer = false
        while dir.count >= stopAt.count, dir.hasPrefix(stopAt) {
            if let known = cache[dir] { answer = known; break }
            visited.append(dir)
            var st = stat()
            if lstat(dir + "/.git", &st) == 0 { answer = true; break }
            if dir == stopAt { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        for v in visited { cache[v] = answer }
        return answer
    }
}

// MARK: Low level

struct FileKey: Hashable {
    var device: Int32
    var fileID: UInt64
}

/// What one getattrlist call says about a file, including its APFS clone details.
struct FileInfo {
    var isRegular: Bool
    var isDataless: Bool
    var device: Int32
    var fileID: UInt64
    var size: Int64
    var created: Date?
    var modified: Date?
    var privateSize: Int64?
    var cloneID: UInt64?

    func copy(path: String) -> DuplicateCopy {
        DuplicateCopy(path: path, size: size, created: created, modified: modified, fileID: fileID,
                      privateSize: privateSize, cloneID: cloneID)
    }

    static func read(_ path: String) -> FileInfo? {
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FLAGS)
            | attrgroup_t(ATTR_CMN_FILEID)
        al.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        al.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) | attrgroup_t(ATTR_CMNEXT_CLONEID)
        var buf = [UInt8](repeating: 0, count: 512)
        let rc = getattrlist(path, &al, &buf, buf.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        guard rc == 0 else { return nil }
        return buf.withUnsafeBytes { b -> FileInfo in
            var p = b.baseAddress! + 4
            let ret = p.loadUnaligned(as: attribute_set_t.self)
            p += MemoryLayout<attribute_set_t>.size
            var info = FileInfo(isRegular: false, isDataless: false, device: 0, fileID: 0, size: 0)
            func has(_ bit: Int32) -> Bool { ret.commonattr & attrgroup_t(bit) != 0 }
            if has(ATTR_CMN_DEVID) { info.device = p.loadUnaligned(as: Int32.self); p += 4 }
            if has(ATTR_CMN_OBJTYPE) { info.isRegular = p.loadUnaligned(as: UInt32.self) == VREG.rawValue; p += 4 }
            if has(ATTR_CMN_CRTIME) { info.created = date(p.loadUnaligned(as: timespec.self)); p += MemoryLayout<timespec>.size }
            if has(ATTR_CMN_MODTIME) { info.modified = date(p.loadUnaligned(as: timespec.self)); p += MemoryLayout<timespec>.size }
            if has(ATTR_CMN_FLAGS) { info.isDataless = p.loadUnaligned(as: UInt32.self) & 0x4000_0000 != 0; p += 4 }
            if has(ATTR_CMN_FILEID) { info.fileID = p.loadUnaligned(as: UInt64.self); p += 8 }
            if ret.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { info.size = p.loadUnaligned(as: Int64.self); p += 8 }
            if ret.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 { info.privateSize = p.loadUnaligned(as: Int64.self); p += 8 }
            if ret.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 { info.cloneID = p.loadUnaligned(as: UInt64.self); p += 8 }
            return info
        }
    }

    init(isRegular: Bool, isDataless: Bool, device: Int32, fileID: UInt64, size: Int64) {
        self.isRegular = isRegular
        self.isDataless = isDataless
        self.device = device
        self.fileID = fileID
        self.size = size
    }

    private static func date(_ t: timespec) -> Date? {
        t.tv_sec == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1e9)
    }
}

enum Hashing {
    /// Opens read-only, never following a symlink and never through a cloud placeholder.
    static func open(_ path: String) -> Int32? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        if fstat(fd, &st) != 0 || (st.st_mode & S_IFMT) != S_IFREG || st.st_flags & 0x4000_0000 != 0 {
            close(fd)
            return nil
        }
        _ = fcntl(fd, F_NOCACHE, 1)
        return fd
    }

    /// SHA-256 of the first and last `edge` bytes (the whole file when it is small).
    static func edges(_ path: String, size: Int64, edge: Int) -> String? {
        guard let fd = open(path) else { return nil }
        defer { close(fd) }
        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: edge)
        func chunk(at offset: Int64, length: Int) -> Bool {
            buf.withUnsafeMutableBytes { b in
                var got = 0
                while got < length {
                    let n = pread(fd, b.baseAddress! + got, length - got, off_t(offset) + off_t(got))
                    if n <= 0 { return false }
                    got += n
                }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: b[0..<length]))
                return true
            }
        }
        if size <= Int64(edge * 2) {
            var offset: Int64 = 0
            while offset < size {
                let len = Int(min(Int64(edge), size - offset))
                guard chunk(at: offset, length: len) else { return nil }
                offset += Int64(len)
            }
        } else {
            guard chunk(at: 0, length: edge), chunk(at: size - Int64(edge), length: edge) else { return nil }
        }
        return hex(hasher.finalize())
    }

    /// SHA-256 of the whole file, read in 1 MB pieces.
    static func full(_ path: String, isCancelled: () -> Bool, read: (Int) -> Void) -> String? {
        guard let fd = open(path) else { return nil }
        defer { close(fd) }
        var hasher = SHA256()
        let size = 1 << 20
        let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buf.deallocate() }
        while true {
            if isCancelled() { return nil }
            let n = Darwin.read(fd, buf.baseAddress!, size)
            if n < 0 { return nil }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buf[0..<n]))
            read(n)
        }
        return hex(hasher.finalize())
    }

    static func hex(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }
}

final class Counter: Sendable {
    private let v = Atomic<Int>(0)
    /// Adds and returns the new value.
    @discardableResult func add(_ n: Int) -> Int { v.add(n, ordering: .relaxed).newValue }
    var value: Int { v.load(ordering: .relaxed) }
}

final class ResultBox: Sendable {
    private let store: Mutex<[String?]>
    init(count: Int) { store = Mutex([String?](repeating: nil, count: count)) }
    func set(_ i: Int, _ v: String?) { store.withLock { $0[i] = v } }
    var values: [String?] { store.withLock { $0 } }
}
