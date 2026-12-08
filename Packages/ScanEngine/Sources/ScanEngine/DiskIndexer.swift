import Darwin
import Foundation
import Synchronization

/// How the disk map is built.
public struct IndexOptions: Sendable {
    /// Files smaller than this are folded into one "small files" node per folder.
    public var smallFileLimit: Int64
    /// Threads listing folders at the same time.
    public var workers: Int
    /// Folders shown but not entered, as if unreadable. Used without Full Disk Access for
    /// places where opening a folder makes macOS ask for consent (iCloud Drive, other apps'
    /// data), so a map never stalls behind a dialog.
    public var doNotEnter: Set<String>

    public init(smallFileLimit: Int64 = 1 << 20, workers: Int = min(16, max(4, ProcessInfo.processInfo.activeProcessorCount * 2)),
                doNotEnter: Set<String> = []) {
        self.smallFileLimit = smallFileLimit
        self.workers = workers
        self.doNotEnter = doNotEnter
    }

    /// Folders under `home` that make macOS ask for consent when an app without Full Disk
    /// Access opens them.
    public static func consentFolders(home: URL) -> Set<String> {
        let rel = ["Library/Mobile Documents", "Library/CloudStorage", "Library/Containers", "Library/Group Containers",
                   "Library/Application Support/FileProvider", "Library/Application Support/CloudDocs",
                   "Library/Application Support/AddressBook", "Library/Calendars", "Library/Reminders",
                   // Media libraries: macOS asks before an app may open the Music and TV libraries.
                   "Music/Music", "Music/iTunes", "Movies/TV", "Pictures/Photos Library.photoslibrary",
                   // The Trash: listing it can wait on a permission prompt.
                   ".Trash"]
        let base = home.standardizedFileURL.path
        return Set(rel.map { base + "/" + $0 })
    }
}

public struct IndexProgress: Sendable, Equatable {
    public var folders = 0
    public var files = 0
    public var bytes: Int64 = 0
    public var pendingFolders = 0
    public var elapsed: Duration = .zero
    /// Folders macOS has kept the indexer waiting on for over two seconds, usually behind a
    /// permission dialog.
    public var waitingOn: [String] = []

    public init() {}

    public init(folders: Int, files: Int, bytes: Int64, pendingFolders: Int, elapsed: Duration) {
        self.folders = folders
        self.files = files
        self.bytes = bytes
        self.pendingFolders = pendingFolders
        self.elapsed = elapsed
    }
}

/// What one indexing run found, including what it could not see.
public struct IndexReport: Sendable {
    public var rootPath: String
    public var duration: Duration
    public var totalBytes: Int64
    public var files: Int
    public var folders: Int
    public var nodes: Int
    public var approximateMemory: Int
    /// Folders that could not be listed (usually Full Disk Access or another user's files).
    public var unreadable: [String]
    /// Other volumes mounted inside the root; shown, never entered.
    public var mounts: [String]
    /// Files whose data lives only in iCloud; counted with zero local size, never downloaded.
    public var cloudOnlyFiles: Int
    public var cloudOnlyFolders: Int
    /// Extra names for files already counted (hard links), skipped so space is counted once.
    public var hardLinkRepeats: Int
    public var symlinksSkipped: Int
    /// Folders macOS was still holding behind a permission dialog when the map finished.
    public var waitingForPermission: [String]
    public var wasCancelled: Bool
}

public enum IndexEvent: Sendable {
    case progress(IndexProgress)
    case finished(IndexReport)
}

/// A running index. The tree fills in while `events` reports progress.
public final class DiskIndexRun: Sendable {
    public let tree: DiskTree
    public let events: AsyncStream<IndexEvent>
    let indexer: DiskIndexer

    init(tree: DiskTree, events: AsyncStream<IndexEvent>, indexer: DiskIndexer) {
        self.tree = tree
        self.events = events
        self.indexer = indexer
    }

    public func cancel() { indexer.cancel() }
    public var progress: IndexProgress { indexer.progress }
}

/// Builds a `DiskTree` for a folder or a whole volume. Strictly read-only: it lists folders
/// with `getattrlistbulk` and opens nothing but directories. It never follows symbolic links,
/// never crosses into another volume, never makes iCloud download a file, and counts hard
/// links once.
public final class DiskIndexer: Sendable {
    public let root: String
    public let options: IndexOptions
    public let tree: DiskTree

    let queue: WorkQueue
    private let cancelled = Atomic<Bool>(false)
    private let folders = Atomic<Int>(0)
    private let files = Atomic<Int>(0)
    private let bytes = Atomic<Int64>(0)
    private let cloudFolders = Atomic<Int>(0)
    private let repeats = Atomic<Int>(0)
    private let symlinks = Atomic<Int>(0)
    private let linked = Mutex<Set<UInt64>>([])
    private let started = ContinuousClock.now
    private let rootDevice: Int32
    private let slots: [OpenSlot]

    public init(root: URL, options: IndexOptions = IndexOptions()) {
        let path = root.standardizedFileURL.path
        self.root = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        self.options = options
        tree = DiskTree(rootPath: self.root)
        slots = (0..<max(1, options.workers)).map { _ in OpenSlot() }
        var st = stat()
        rootDevice = lstat(self.root, &st) == 0 ? st.st_dev : -1
        queue = WorkQueue()
    }

    public var progress: IndexProgress {
        var p = IndexProgress(folders: folders.load(ordering: .relaxed), files: files.load(ordering: .relaxed),
                              bytes: bytes.load(ordering: .relaxed), pendingFolders: queue.pending,
                              elapsed: ContinuousClock.now - started)
        let now = ContinuousClock.now
        p.waitingOn = slots.compactMap { $0.stalled(now: now, after: .seconds(2)) }.sorted()
        return p
    }

    public func cancel() {
        cancelled.store(true, ordering: .relaxed)
        queue.cancel()
    }

    /// Starts indexing on background threads and returns at once.
    public static func start(root: URL, options: IndexOptions = IndexOptions(),
                             progressInterval: Duration = .milliseconds(150),
                             permissionGrace: Duration = .seconds(3)) -> DiskIndexRun {
        let indexer = DiskIndexer(root: root, options: options)
        let (stream, continuation) = AsyncStream<IndexEvent>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let run = DiskIndexRun(tree: indexer.tree, events: stream, indexer: indexer)
        let finished = SharedFlag()
        let finish: @Sendable (IndexReport) -> Void = { report in
            guard finished.value.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged
            else { return }
            continuation.yield(.progress(indexer.progress))
            continuation.yield(.finished(report))
            continuation.finish()
        }
        Task.detached {
            var stalledSince: ContinuousClock.Instant?
            while !finished.value.load(ordering: .relaxed), !Task.isCancelled {
                let p = indexer.progress
                continuation.yield(.progress(p))
                // Everything left is waiting on macOS (usually a permission dialog): finish
                // without those folders rather than wait for an answer that may never come.
                if !p.waitingOn.isEmpty, indexer.queue.waiting == 0, indexer.queue.pending <= p.waitingOn.count {
                    let since = stalledSince ?? .now
                    stalledSince = since
                    if ContinuousClock.now - since >= permissionGrace {
                        finish(indexer.makeReport(waitingForPermission: p.waitingOn))
                        return
                    }
                } else {
                    stalledSince = nil
                }
                try? await Task.sleep(for: progressInterval)
            }
        }
        continuation.onTermination = { _ in indexer.cancel() }
        indexer.launch { report in finish(report) }
        return run
    }

    /// Indexes and waits for the result.
    public static func index(root: URL, options: IndexOptions = IndexOptions()) async -> (DiskTree, IndexReport) {
        let indexer = DiskIndexer(root: root, options: options)
        let report = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<IndexReport, Never>) in
                indexer.launch { c.resume(returning: $0) }
            }
        } onCancel: {
            indexer.cancel()
        }
        return (indexer.tree, report)
    }

    func launch(completion: @escaping @Sendable (IndexReport) -> Void) {
        Self.raiseDescriptorLimit(to: options.workers * (Self.localDepth + 2) + 256)
        queue.push([Job(node: 0, path: root)])
        let remaining = SharedCount(options.workers)
        for n in 0..<options.workers {
            let thread = Thread { [self] in
                worker(slots[n])
                if remaining.value.subtract(1, ordering: .acquiringAndReleasing).newValue == 0 {
                    completion(makeReport())
                }
            }
            thread.name = "Macnolia disk index \(n)"
            thread.qualityOfService = .userInitiated
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    /// Each thread keeps one folder open per level it walks on its own. The default soft
    /// limit (256) is lifted for this process only, never above the hard limit.
    static func raiseDescriptorLimit(to wanted: Int) {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < rlim_t(wanted) else { return }
        limit.rlim_cur = min(rlim_t(wanted), limit.rlim_max)
        _ = setrlimit(RLIMIT_NOFILE, &limit)
    }

    func makeReport(waitingForPermission: [String] = []) -> IndexReport {
        IndexReport(rootPath: root, duration: ContinuousClock.now - started, totalBytes: tree.totalSize,
                    files: tree.totalFiles, folders: folders.load(ordering: .relaxed), nodes: tree.count,
                    approximateMemory: tree.approximateBytes, unreadable: tree.unreadablePaths, mounts: tree.mountPaths,
                    cloudOnlyFiles: tree.cloudOnlyFiles, cloudOnlyFolders: cloudFolders.load(ordering: .relaxed),
                    hardLinkRepeats: repeats.load(ordering: .relaxed), symlinksSkipped: symlinks.load(ordering: .relaxed),
                    waitingForPermission: waitingForPermission,
                    wasCancelled: cancelled.load(ordering: .relaxed) && waitingForPermission.isEmpty)
    }

    // MARK: Listing

    private func worker(_ slot: OpenSlot) {
        // Listing a folder must never make iCloud (or any file provider) download its contents.
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        let size = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        while let job = queue.pop() {
            if !cancelled.load(ordering: .relaxed) {
                slot.begin(job.path)
                let fd = open(job.path, Self.openFlags)
                slot.end()
                if fd >= 0 {
                    list(fd: fd, node: job.node, path: job.path, depth: 0, buffer: buffer, size: size, slot: slot)
                    close(fd)
                } else {
                    markUnreadable(job.node)
                }
            }
            queue.finish()
        }
    }

    private static let openFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    /// How deep one thread goes on its own before handing folders back to the queue.
    private static let localDepth = 16

    private func markUnreadable(_ node: Int32) {
        _ = tree.add(listingOf: node, entries: [], directBytes: 0, directFiles: 0, cloudOnly: 0, unreadable: true)
    }

    /// Lists one open folder, then its subfolders: on this thread through `openat` (cheap: no
    /// path lookup) while other threads have work, or through the queue when they are idle.
    private func list(fd: Int32, node: Int32, path: String, depth: Int, buffer: UnsafeMutableRawPointer, size: Int,
                      slot: OpenSlot) {
        folders.add(1, ordering: .relaxed)

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = Attr.common
        request.dirattr = Attr.dirMountStatus
        request.fileattr = Attr.fileLinkCount | Attr.fileAllocSize

        var entries: [DiskTree.Entry] = []
        var enterNames: [String] = []
        var smallBytes: Int64 = 0
        var smallCount: Int32 = 0
        var smallNewest: UInt32 = 0
        var smallAccessed: UInt32 = 0
        var directBytes: Int64 = 0
        var directFiles: Int32 = 0
        var cloudOnly = 0
        var failed = false

        while !cancelled.load(ordering: .relaxed) {
            let count = getattrlistbulk(fd, &request, buffer, size, 0)
            if count < 0 { failed = true; break }
            if count == 0 { break }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                guard let e = RawEntry(entry) else { continue }
                let modified = UInt32(clamping: e.modified)
                let accessed = UInt32(clamping: e.accessed)
                switch Self.outcome(for: e, rootDevice: rootDevice, smallFileLimit: options.smallFileLimit) {
                case .folder(let kind, let flags, let enter):
                    if flags.contains(.cloudOnly) { cloudFolders.add(1, ordering: .relaxed) }
                    entries.append(.init(name: e.name, kind: kind, flags: flags, size: 0, files: 0,
                                         modified: modified, accessed: accessed, enter: enter))
                    if enter { enterNames.append(e.name) }
                case .file(let kind, let bytesHere, let small, let cloud):
                    if e.linkCount > 1 {
                        let first = linked.withLock { $0.insert(e.fileID).inserted }
                        if !first { repeats.add(1, ordering: .relaxed); continue }
                    }
                    directFiles += 1
                    if cloud {
                        // Only in iCloud: a named placeholder with no local data, never downloaded.
                        cloudOnly += 1
                        entries.append(.init(name: e.name, kind: kind, flags: .cloudOnly, size: 0, files: 1,
                                             modified: modified, accessed: accessed, enter: false))
                        continue
                    }
                    directBytes += bytesHere
                    if small {
                        smallBytes += bytesHere
                        smallCount += 1
                        smallNewest = max(smallNewest, modified)
                        smallAccessed = max(smallAccessed, accessed)
                    } else {
                        entries.append(.init(name: e.name, kind: kind, flags: [], size: bytesHere, files: 1,
                                             modified: modified, accessed: accessed, enter: false))
                    }
                case .symlink:
                    symlinks.add(1, ordering: .relaxed)
                case .ignored:
                    break
                }
            }
        }
        files.add(Int(directFiles), ordering: .relaxed)
        bytes.add(directBytes, ordering: .relaxed)
        if smallCount > 0 {
            entries.append(.init(name: DiskTree.smallFilesName, kind: .smallFiles, flags: [], size: smallBytes,
                                 files: smallCount, modified: smallNewest, accessed: smallAccessed, enter: false))
        }
        // Sizes of the entries themselves were set on append; count them upward once.
        let created = tree.add(listingOf: node, entries: entries, directBytes: directBytes, directFiles: directFiles,
                               cloudOnly: cloudOnly, unreadable: failed && entries.isEmpty)
        var handOff: [Job] = []
        for (child, name) in zip(created, enterNames) {
            if cancelled.load(ordering: .relaxed) { break }
            let childPath = path == "/" ? "/" + name : path + "/" + name
            if !options.doNotEnter.isEmpty, options.doNotEnter.contains(childPath) {
                markUnreadable(child)
                continue
            }
            if depth < Self.localDepth, queue.waiting >= options.workers {
                slot.begin(childPath)
                let cfd = openat(fd, name, Self.openFlags)
                slot.end()
                if cfd >= 0 {
                    list(fd: cfd, node: child, path: childPath, depth: depth + 1, buffer: buffer, size: size, slot: slot)
                    close(cfd)
                } else if errno == EMFILE || errno == ENFILE {
                    handOff.append(Job(node: child, path: childPath))  // out of descriptors: let the queue retry
                } else {
                    markUnreadable(child)
                }
            } else {
                handOff.append(Job(node: child, path: childPath))
            }
        }
        queue.push(handOff)
    }
}

extension DiskIndexer {
    enum Outcome: Equatable {
        case folder(NodeKind, NodeFlags, enter: Bool)
        case file(NodeKind, bytes: Int64, small: Bool, cloudOnly: Bool)
        case symlink
        case ignored
    }

    /// What to do with one listed entry. Pure, so the rules for mounts, iCloud placeholders
    /// and links can be tested without building those on disk.
    static func outcome(for e: RawEntry, rootDevice: Int32, smallFileLimit: Int64) -> Outcome {
        let dataless = e.flags & Attr.datalessFlag != 0
        switch e.type {
        case Attr.typeDirectory:
            var kind = e.nameHasDot ? NodeKind.classify(name: e.name, isDirectory: true) : .folder
            var flags: NodeFlags = .directory
            if kind == .package || kind == .app || kind == .diskImage { flags.insert(.package) }
            if e.device != rootDevice || e.mountStatus & Attr.mountPointOrTrigger != 0 {
                return .folder(.mount, [.directory, .mountPoint], enter: false)
            }
            if dataless {
                kind = .cloudFolder
                flags = [.directory, .cloudOnly]
                return .folder(kind, flags, enter: false)
            }
            return .folder(kind, flags, enter: true)
        case Attr.typeRegular:
            if !dataless, e.allocSize < smallFileLimit { return .file(.other, bytes: e.allocSize, small: true, cloudOnly: false) }
            let kind = NodeKind.classify(name: e.name, isDirectory: false)
            if dataless { return .file(kind, bytes: 0, small: false, cloudOnly: true) }
            return .file(kind, bytes: e.allocSize, small: false, cloudOnly: false)
        case Attr.typeSymlink:
            return .symlink
        default:
            return .ignored  // sockets, pipes, devices: no space worth showing
        }
    }
}

extension DiskTree {
    public static let smallFilesName = "Small files"
}

// MARK: - getattrlistbulk

/// Attribute bits from <sys/attr.h>, as the attrgroup_t the call expects.
enum Attr {
    static let cmnReturned: attrgroup_t = 0x8000_0000
    static let cmnError: attrgroup_t = 0x2000_0000
    static let cmnName: attrgroup_t = 0x0000_0001
    static let cmnDevID: attrgroup_t = 0x0000_0002
    static let cmnObjType: attrgroup_t = 0x0000_0008
    static let cmnModTime: attrgroup_t = 0x0000_0400
    static let cmnAccTime: attrgroup_t = 0x0000_1000
    static let cmnFlags: attrgroup_t = 0x0004_0000
    static let cmnFileID: attrgroup_t = 0x0200_0000
    static let common = cmnReturned | cmnError | cmnName | cmnDevID | cmnObjType | cmnModTime | cmnAccTime | cmnFlags | cmnFileID

    static let dirMountStatus: attrgroup_t = 0x0000_0004
    static let fileLinkCount: attrgroup_t = 0x0000_0001
    static let fileAllocSize: attrgroup_t = 0x0000_0004

    /// DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER (an automount that would mount if entered).
    static let mountPointOrTrigger: UInt32 = 0x1 | 0x2
    /// SF_DATALESS: the data is not on this Mac (a file provider placeholder).
    static let datalessFlag: UInt32 = 0x4000_0000

    static let typeRegular: UInt32 = 1  // VREG
    static let typeDirectory: UInt32 = 2  // VDIR
    static let typeSymlink: UInt32 = 5  // VLNK
}

/// One entry of a getattrlistbulk buffer. Attributes come in bit order after the
/// returned-attributes set (and the error code), and only those marked as returned are packed.
struct RawEntry {
    private var given: String?
    private var nameBytes = UnsafeRawBufferPointer(start: nil, count: 0)
    /// Decoded only when needed: most entries are small files that never get a node.
    var name: String { given ?? String(decoding: nameBytes, as: UTF8.self) }
    var nameHasDot: Bool { given.map { $0.contains(".") } ?? nameBytes.contains(UInt8(ascii: ".")) }
    var device: Int32 = 0
    var type: UInt32 = 0
    var modified: Int = 0
    var accessed: Int = 0
    var flags: UInt32 = 0
    var fileID: UInt64 = 0
    var mountStatus: UInt32 = 0
    var linkCount: UInt32 = 1
    var allocSize: Int64 = 0

    init(name: String, type: UInt32, device: Int32 = 0, flags: UInt32 = 0, mountStatus: UInt32 = 0,
         linkCount: UInt32 = 1, allocSize: Int64 = 0) {
        given = name
        self.type = type
        self.device = device
        self.flags = flags
        self.mountStatus = mountStatus
        self.linkCount = linkCount
        self.allocSize = allocSize
    }

    init?(_ start: UnsafeRawPointer) {
        var p = start + 4
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size
        let common = returned.commonattr
        if common & Attr.cmnError != 0 {
            let error = p.loadUnaligned(as: UInt32.self)
            p += 4
            if error != 0 { return nil }
        }
        guard common & Attr.cmnName != 0 else { return nil }
        let ref = p.loadUnaligned(as: attrreference_t.self)
        let nameBytes = UnsafeRawBufferPointer(start: p + Int(ref.attr_dataoffset), count: max(0, Int(ref.attr_length) - 1))
        self.nameBytes = nameBytes
        p += MemoryLayout<attrreference_t>.size
        if common & Attr.cmnDevID != 0 { device = p.loadUnaligned(as: Int32.self); p += 4 }
        if common & Attr.cmnObjType != 0 { type = p.loadUnaligned(as: UInt32.self); p += 4 }
        if common & Attr.cmnModTime != 0 { modified = p.loadUnaligned(as: Int.self); p += MemoryLayout<timespec>.size }
        if common & Attr.cmnAccTime != 0 { accessed = p.loadUnaligned(as: Int.self); p += MemoryLayout<timespec>.size }
        if common & Attr.cmnFlags != 0 { flags = p.loadUnaligned(as: UInt32.self); p += 4 }
        if common & Attr.cmnFileID != 0 { fileID = p.loadUnaligned(as: UInt64.self); p += 8 }
        if returned.dirattr & Attr.dirMountStatus != 0 { mountStatus = p.loadUnaligned(as: UInt32.self); p += 4 }
        if returned.fileattr & Attr.fileLinkCount != 0 { linkCount = p.loadUnaligned(as: UInt32.self); p += 4 }
        if returned.fileattr & Attr.fileAllocSize != 0 { allocSize = p.loadUnaligned(as: Int64.self); p += 8 }
    }
}

// MARK: - Work queue

/// What one worker is opening right now, so a folder macOS holds back can be named.
final class OpenSlot: Sendable {
    private let state = Mutex<(path: String?, since: ContinuousClock.Instant)>((nil, .now))

    func begin(_ path: String) { state.withLock { $0 = (path, .now) } }
    func end() { state.withLock { $0.path = nil } }

    func stalled(now: ContinuousClock.Instant, after: Duration) -> String? {
        state.withLock { s in s.path.flatMap { now - s.since > after ? $0 : nil } }
    }
}

final class SharedFlag: Sendable { let value = Atomic<Bool>(false) }
final class SharedCount: Sendable {
    let value: Atomic<Int>
    init(_ n: Int) { value = Atomic(n) }
}

struct Job: Sendable {
    var node: Int32
    var path: String
}

/// Folders waiting to be listed, breadth first so the map fills in from the middle outward.
final class WorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private let queued = Atomic<Int>(0)
    /// Folders queued and not yet taken (read without the lock).
    var waiting: Int { queued.load(ordering: .relaxed) }
    private var jobs: [Job] = []
    private var head = 0
    private var active = 0
    private var done = false

    var pending: Int { condition.withLock { jobs.count - head + active } }

    func push(_ more: [Job]) {
        guard !more.isEmpty else { return }
        condition.withLock {
            jobs.append(contentsOf: more)
            queued.add(more.count, ordering: .relaxed)
            condition.broadcast()
        }
    }

    func pop() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if done { return nil }
            if head < jobs.count {
                let job = jobs[head]
                head += 1
                queued.subtract(1, ordering: .relaxed)
                if head > 4096, head * 2 > jobs.count {
                    jobs.removeFirst(head)
                    head = 0
                }
                active += 1
                return job
            }
            if active == 0 {
                done = true
                condition.broadcast()
                return nil
            }
            condition.wait()
        }
    }

    func finish() {
        condition.withLock {
            active -= 1
            if active == 0, head >= jobs.count {
                done = true
                condition.broadcast()
            }
        }
    }

    func cancel() {
        condition.withLock {
            jobs.removeAll()
            head = 0
            queued.store(0, ordering: .relaxed)
            condition.broadcast()
        }
    }
}
