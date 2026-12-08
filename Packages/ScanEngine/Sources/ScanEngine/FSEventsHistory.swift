import CoreServices
import Darwin
import Foundation
import RuleCatalog

/// What changed on disk since an FSEvents event id, read from the system's own change log.
/// Read-only: it only listens.
enum FSEventsHistory {
    struct Change: Hashable {
        var path: String
        /// The change may be anywhere below `path` (FSEvents coalesced it).
        var recursive: Bool
    }

    static func currentEventID() -> UInt64 { FSEventsGetCurrentEventId() }

    /// The id of the event log of the disk `path` is on. A different id means the log was reset
    /// and old event ids mean nothing.
    static func logID(for path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private final class Box: @unchecked Sendable {
        var changes: [Change] = []
        var unsure = false
        var finished = false
        let until: UInt64
        let done = DispatchSemaphore(value: 0)
        init(until: UInt64) { self.until = until }
        func finish() {
            guard !finished else { return }
            finished = true
            done.signal()
        }
    }

    /// Folders changed below `root` between `since` and `until`, or nil when FSEvents cannot
    /// say for sure (events were dropped, ids wrapped, the root moved, or it took too long).
    static func changes(under root: String, since: UInt64, until: UInt64, timeout: TimeInterval = 5) -> [Change]? {
        guard since > 0, since <= until else { return nil }
        if since == until { return [] }
        let box = Box(until: until)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            guard !box.finished else { return }
            let list = unsafeBitCast(paths, to: NSArray.self)
            for i in 0..<count {
                let flag = Int(flags[i])
                if flag & kFSEventStreamEventFlagHistoryDone != 0 || ids[i] > box.until {
                    box.finish()
                    return
                }
                let unsure = kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                    | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
                if flag & unsure != 0 { box.unsure = true }
                guard let path = list[i] as? String else { continue }
                let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
                box.changes.append(Change(path: trimmed, recursive: flag & kFSEventStreamEventFlagMustScanSubDirs != 0))
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, since, 0, flags) else { return nil }
        let queue = DispatchQueue(label: "Macnolia.size-cache-events")
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        let inTime = box.done.wait(timeout: .now() + timeout) == .success
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        return queue.sync { inTime && !box.unsure ? box.changes : nil }
    }

    /// The entries whose size may be out of date after `changes`: a change is the folder itself,
    /// inside it, or in the folder that lists it, or a coalesced change above it. Each path is
    /// walked up once, so this stays quick with many thousands of events.
    static func stale(_ entries: [String], after changes: [Change]) -> [String] {
        var changedOrBelow = Set<String>()   // every changed folder and all its parents
        var changed = Set<String>()
        var recursive = Set<String>()
        for change in changes {
            var p = PathExpander.canonicalSystemAliases(change.path)
            changed.insert(p)
            if change.recursive { recursive.insert(p) }
            while p.count > 1, changedOrBelow.insert(p).inserted {
                p = (p as NSString).deletingLastPathComponent
            }
        }
        return entries.filter { entry in
            if changedOrBelow.contains(entry) { return true }
            var p = (entry as NSString).deletingLastPathComponent
            if changed.contains(p) { return true }
            while p.count > 1 {
                if recursive.contains(p) { return true }
                p = (p as NSString).deletingLastPathComponent
            }
            return false
        }
    }
}
