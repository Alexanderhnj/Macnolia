import Darwin
import Foundation
import Synchronization

/// One thing inside a folder, as `getattrlistbulk` reports it. Names and attributes only:
/// nothing is ever opened but folders.
public struct BulkEntry: Sendable {
    public enum Kind: Sendable, Equatable { case directory, file, symlink, other }

    public var name: String
    /// The path of the folder holding it, relative to the walk's top ("" for direct children).
    public var parent: String
    /// 1 for direct children of the top.
    public var depth: Int
    public var kind: Kind
    public var device: Int32
    public var flags: UInt32
    /// Seconds since 1970.
    public var modified: Int
    /// When it was last changed in any way (moved here, renamed, copied with an old date).
    public var changed: Int = 0
    /// When it was last read, as far as the volume records it.
    public var accessed: Int = 0
    /// Bytes on disk (files, links and folders).
    public var allocSize: Int64
    public var linkCount: UInt32
    public var fileID: UInt64
    /// APFS clone details, when asked for and the volume knows them (0 otherwise).
    public var cloneID: UInt64
    public var cloneRefCount: UInt32
    /// A mount point or an automount trigger.
    public var isMountPoint: Bool
    /// False for the second and later names of a hard-linked file, which share one copy of data.
    public var isFirstLink: Bool

    /// `SF_DATALESS`: the data lives only in the cloud (a file provider placeholder).
    public static let datalessFlag: UInt32 = 0x4000_0000
    public var isDataless: Bool { flags & Self.datalessFlag != 0 }

    public var relativePath: String { parent.isEmpty ? name : parent + "/" + name }
}

/// What the walk does after an entry.
public enum BulkVisit: Sendable {
    /// Carry on (and enter it, if it is a folder on the same disk).
    case go
    /// Carry on, but do not enter this folder.
    case skip
    /// Stop the whole walk.
    case stop
}

/// How a walk ended.
public struct BulkWalkSummary: Sendable, Hashable {
    /// Folders that could not be opened or listed.
    public var unreadable = 0
    /// Folders listed, the top included.
    public var folders = 0
    public var entries = 0
    /// A visitor asked to stop.
    public var stopped = false
    public var cancelled = false
}

/// A fast, strictly read-only walk of a folder tree with `getattrlistbulk`, on several threads.
///
/// - Never follows symbolic links (folders are opened with `O_NOFOLLOW`, links are reported, not entered).
/// - Never enters another volume, a mount point or a cloud-only folder.
/// - Never makes iCloud download anything: each thread turns materialising off while it works.
/// - Opens only folders, never a file's contents. Never writes.
///
/// Each thread keeps its own `State`, made by `makeState` and given back at the end, so visitors
/// need no locks. `visit` is called from several threads at once.
public enum BulkWalk {
    public static var defaultThreads: Int { min(8, max(2, ProcessInfo.processInfo.activeProcessorCount)) }

    public static func walk<State>(
        _ top: String, threads: Int = BulkWalk.defaultThreads, clones: Bool = false,
        cancelled: @Sendable () -> Bool = { false },
        makeState: () -> State,
        visit: (inout State, BulkEntry) -> BulkVisit
    ) -> (states: [State], summary: BulkWalkSummary) {
        let root = top.count > 1 && top.hasSuffix("/") ? String(top.dropLast()) : top
        var st = stat()
        let count = max(1, threads)
        var states = (0..<count).map { _ in makeState() }
        guard lstat(root, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            return (states, BulkWalkSummary())
        }
        let shared = Shared(device: Int32(st.st_dev), clones: clones)
        shared.queue.push([Job(path: root, rel: "", depth: 0)])

        states.withUnsafeMutableBufferPointer { buffer in
            let base = UnsafeMutableBufferPointerBox(buffer)
            withoutActuallyEscaping(visit) { visit in
                withoutActuallyEscaping(cancelled) { cancelled in
                    let box = ClosureBox(visit: visit, cancelled: cancelled)
                    DispatchQueue.concurrentPerform(iterations: count) { index in
                        worker(shared, state: &base.buffer[index], box: box)
                    }
                }
            }
        }
        var summary = shared.summary.withLock { $0 }
        summary.stopped = shared.stopped.load(ordering: .relaxed)
        return (states, summary)
    }

    // MARK: Internals

    struct Job {
        var path: String
        var rel: String
        var depth: Int
    }

    final class Shared: @unchecked Sendable {
        let device: Int32
        let clones: Bool
        let queue = JobQueue()
        let stopped = Atomic<Bool>(false)
        let links = Mutex<Set<UInt64>>([])
        let summary = Mutex(BulkWalkSummary())

        init(device: Int32, clones: Bool) {
            self.device = device
            self.clones = clones
        }
    }

    /// Hands out folders to list. `pop` waits while other threads may still add work, and
    /// returns nil once nothing is left anywhere (or the walk stopped).
    final class JobQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [Job] = []
        private var active = 0
        private var halted = false

        func push(_ more: [Job]) {
            guard !more.isEmpty else { return }
            condition.lock()
            jobs.append(contentsOf: more)
            if more.count > 1 { condition.broadcast() } else { condition.signal() }
            condition.unlock()
        }

        func pop() -> Job? {
            condition.lock()
            defer { condition.unlock() }
            while jobs.isEmpty, active > 0, !halted { condition.wait() }
            if halted || jobs.isEmpty {
                condition.broadcast()
                return nil
            }
            active += 1
            return jobs.removeLast()
        }

        func finished() {
            condition.lock()
            active -= 1
            if active == 0, jobs.isEmpty { condition.broadcast() }
            condition.unlock()
        }

        func halt() {
            condition.lock()
            halted = true
            condition.broadcast()
            condition.unlock()
        }
    }

    struct UnsafeMutableBufferPointerBox<State>: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<State>
        init(_ buffer: UnsafeMutableBufferPointer<State>) { self.buffer = buffer }
    }

    struct ClosureBox<State>: @unchecked Sendable {
        let visit: (inout State, BulkEntry) -> BulkVisit
        let cancelled: () -> Bool
    }

    static let openFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    private static func worker<State>(_ shared: Shared, state: inout State, box: ClosureBox<State>) {
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previous >= 0 { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous) }
        }
        let size = 128 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var local = BulkWalkSummary()
        while let job = shared.queue.pop() {
            if !shared.stopped.load(ordering: .relaxed) {
                if box.cancelled() {
                    local.cancelled = true
                    shared.stopped.store(true, ordering: .relaxed)
                    shared.queue.halt()
                } else {
                    list(job, shared: shared, state: &state, box: box, buffer: buffer, size: size, summary: &local)
                }
            }
            shared.queue.finished()
        }
        let done = local
        shared.summary.withLock {
            $0.unreadable += done.unreadable
            $0.folders += done.folders
            $0.entries += done.entries
            $0.cancelled = $0.cancelled || done.cancelled
        }
    }

    private static func list<State>(_ job: Job, shared: Shared, state: inout State, box: ClosureBox<State>,
                                    buffer: UnsafeMutableRawPointer, size: Int, summary: inout BulkWalkSummary) {
        let fd = open(job.path, openFlags)
        guard fd >= 0 else { summary.unreadable += 1; return }
        defer { close(fd) }
        summary.folders += 1

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = BulkAttr.common
        request.dirattr = BulkAttr.dirMountStatus | BulkAttr.dirAllocSize
        request.fileattr = BulkAttr.fileLinkCount | BulkAttr.fileAllocSize
        var options: UInt64 = 0
        if shared.clones {
            request.forkattr = BulkAttr.extCloneID | BulkAttr.extCloneRefCount
            options = UInt64(FSOPT_ATTR_CMN_EXTENDED)
        }
        var children: [Job] = []
        while true {
            let count = getattrlistbulk(fd, &request, buffer, size, options)
            if count < 0 { summary.unreadable += 1; break }
            if count == 0 { break }
            var pointer = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(pointer.loadUnaligned(as: UInt32.self))
                defer { pointer += length }
                guard var entry = BulkAttr.decode(pointer, parent: job.rel, depth: job.depth + 1) else { continue }
                summary.entries += 1
                if entry.kind == .file, entry.linkCount > 1 {
                    let key = entry.fileID
                    entry.isFirstLink = shared.links.withLock { $0.insert(key).inserted }
                }
                switch box.visit(&state, entry) {
                case .stop:
                    shared.stopped.store(true, ordering: .relaxed)
                    shared.queue.halt()
                    return
                case .skip:
                    continue
                case .go:
                    if entry.kind == .directory, entry.device == shared.device, !entry.isMountPoint, !entry.isDataless {
                        children.append(Job(path: job.path == "/" ? "/" + entry.name : job.path + "/" + entry.name,
                                            rel: entry.relativePath, depth: job.depth + 1))
                    }
                }
            }
            if shared.stopped.load(ordering: .relaxed) { return }
        }
        shared.queue.push(children)
    }
}

/// Attribute bits from <sys/attr.h>, and how one `getattrlistbulk` entry is packed: the
/// returned set (and an error code) first, then each returned attribute in bit order.
enum BulkAttr {
    static let cmnName: attrgroup_t = 0x0000_0001
    static let cmnDevID: attrgroup_t = 0x0000_0002
    static let cmnObjType: attrgroup_t = 0x0000_0008
    static let cmnModTime: attrgroup_t = 0x0000_0400
    static let cmnChangeTime: attrgroup_t = 0x0000_0800
    static let cmnAccessTime: attrgroup_t = 0x0000_1000
    static let cmnFlags: attrgroup_t = 0x0004_0000
    static let cmnFileID: attrgroup_t = 0x0200_0000
    static let cmnError: attrgroup_t = 0x2000_0000
    static let cmnReturned: attrgroup_t = 0x8000_0000
    static let common = cmnReturned | cmnError | cmnName | cmnDevID | cmnObjType | cmnModTime | cmnChangeTime
        | cmnAccessTime | cmnFlags | cmnFileID

    static let dirMountStatus: attrgroup_t = 0x0000_0004
    static let dirAllocSize: attrgroup_t = 0x0000_0008
    static let fileLinkCount: attrgroup_t = 0x0000_0001
    static let fileAllocSize: attrgroup_t = 0x0000_0004
    static let extCloneID: attrgroup_t = 0x0000_0100
    static let extCloneRefCount: attrgroup_t = 0x0000_1000

    /// DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER.
    static let mountPointOrTrigger: UInt32 = 0x1 | 0x2

    static func decode(_ start: UnsafeRawPointer, parent: String, depth: Int) -> BulkEntry? {
        var p = start + 4
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size
        let common = returned.commonattr
        if common & cmnError != 0 {
            let error = p.loadUnaligned(as: UInt32.self)
            p += 4
            if error != 0 { return nil }
        }
        guard common & cmnName != 0 else { return nil }
        let ref = p.loadUnaligned(as: attrreference_t.self)
        let nameBytes = UnsafeRawBufferPointer(start: p + Int(ref.attr_dataoffset), count: max(0, Int(ref.attr_length) - 1))
        p += MemoryLayout<attrreference_t>.size
        var e = BulkEntry(name: String(decoding: nameBytes, as: UTF8.self), parent: parent, depth: depth, kind: .other,
                          device: 0, flags: 0, modified: 0, allocSize: 0, linkCount: 1, fileID: 0, cloneID: 0,
                          cloneRefCount: 0, isMountPoint: false, isFirstLink: true)
        if common & cmnDevID != 0 { e.device = p.loadUnaligned(as: Int32.self); p += 4 }
        if common & cmnObjType != 0 {
            switch p.loadUnaligned(as: UInt32.self) {
            case 1: e.kind = .file  // VREG
            case 2: e.kind = .directory  // VDIR
            case 5: e.kind = .symlink  // VLNK
            default: e.kind = .other
            }
            p += 4
        }
        if common & cmnModTime != 0 { e.modified = p.loadUnaligned(as: Int.self); p += MemoryLayout<timespec>.size }
        if common & cmnChangeTime != 0 { e.changed = p.loadUnaligned(as: Int.self); p += MemoryLayout<timespec>.size }
        if common & cmnAccessTime != 0 { e.accessed = p.loadUnaligned(as: Int.self); p += MemoryLayout<timespec>.size }
        if common & cmnFlags != 0 { e.flags = p.loadUnaligned(as: UInt32.self); p += 4 }
        if common & cmnFileID != 0 { e.fileID = p.loadUnaligned(as: UInt64.self); p += 8 }
        if returned.dirattr & dirMountStatus != 0 {
            e.isMountPoint = p.loadUnaligned(as: UInt32.self) & mountPointOrTrigger != 0
            p += 4
        }
        if returned.dirattr & dirAllocSize != 0 { e.allocSize = p.loadUnaligned(as: Int64.self); p += 8 }
        if returned.fileattr & fileLinkCount != 0 { e.linkCount = p.loadUnaligned(as: UInt32.self); p += 4 }
        if returned.fileattr & fileAllocSize != 0 { e.allocSize = p.loadUnaligned(as: Int64.self); p += 8 }
        if returned.forkattr & extCloneID != 0 { e.cloneID = p.loadUnaligned(as: UInt64.self); p += 8 }
        if returned.forkattr & extCloneRefCount != 0 { e.cloneRefCount = p.loadUnaligned(as: UInt32.self); p += 4 }
        return e
    }
}
