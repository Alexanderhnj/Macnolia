import CleanerCore
import Darwin
import Foundation
import Synchronization

/// The result of measuring one folder.
public struct SizeResult: Sendable, Hashable, Codable {
    public var allocated: ByteCount
    public var files: Int
    public var folders: Int
    /// Folders that could not be read (permission or Full Disk Access).
    public var unreadable: Int
    /// Files skipped because they live only in the cloud (dataless).
    public var skippedCloudOnly: Int
    /// Mount points not crossed into.
    public var skippedOtherVolumes: Int
    public var wasCancelled: Bool

    public static let empty = SizeResult(allocated: .zero, files: 0, folders: 0, unreadable: 0,
                                         skippedCloudOnly: 0, skippedOtherVolumes: 0, wasCancelled: false)
}

/// Live progress while measuring.
public struct SizeProgress: Sendable, Hashable {
    public var allocated: ByteCount
    public var files: Int
    public var currentFolder: String
}

/// A fast, strictly read-only directory size walker built on `getattrlistbulk`, on several
/// threads (CleanerCore's `BulkWalk`).
///
/// - Counts **allocated** size (blocks on disk), like `du`, not logical length.
/// - Counts each hard-linked file once (by inode).
/// - Counts APFS clones by what removing the folder would give back: a family of full clones
///   (files that share all their blocks) counts once when every member is inside, and not at
///   all when a member lives outside, since its blocks stay. Partly shared clones count in full.
/// - Never follows symbolic links and never crosses into another volume.
/// - Skips dataless (cloud-only) files and folders without materialising them, and asks the
///   kernel not to download anything while it walks.
/// - Never opens a file's contents. Never writes.
public struct DirectorySizer: Sendable {
    /// How often to report progress, in files.
    public var progressEvery: Int
    public var threads: Int

    public init(progressEvery: Int = 2_000, threads: Int = BulkWalk.defaultThreads) {
        self.progressEvery = max(1, progressEvery)
        self.threads = max(1, threads)
    }

    /// Measures `url`. Runs synchronously on the calling thread (and a few helpers); call it from
    /// a background task. `isCancelled` is checked as it goes; the async version wires it to the
    /// calling task.
    public func measure(_ url: URL, progress: (@Sendable (SizeProgress) -> Void)? = nil,
                        isCancelled: @escaping @Sendable () -> Bool = { false }) -> SizeResult {
        var result = SizeResult.empty
        if Task.isCancelled || isCancelled() { result.wasCancelled = true; return result }
        let path = url.path
        var st = stat()
        guard lstat(path, &st) == 0 else { return result }
        if st.st_flags & Self.datalessFlag != 0 {
            result.skippedCloudOnly = 1
            return result
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            result.files = 1
            result.allocated = ByteCount(Int64(st.st_blocks) * 512)
            progress?(SizeProgress(allocated: result.allocated, files: 1, currentFolder: path))
            return result
        }

        struct Family { var alloc: Int64; var seen: Int; var members: UInt32 }
        struct State {
            var bytes: Int64 = 0
            var files = 0
            var folders = 0
            var cloud = 0
            var mounts = 0
            var sinceReport = 0
            var families: [UInt64: Family] = [:]
        }
        let rootDevice = Int32(st.st_dev)
        let every = progressEvery
        let totals = ProgressTotals()
        let walked = BulkWalk.walk(path, threads: threads, clones: true, cancelled: isCancelled,
                                   makeState: { State() }) { (s: inout State, e: BulkEntry) -> BulkVisit in
            switch e.kind {
            case .directory:
                if e.device != rootDevice || e.isMountPoint { s.mounts += 1; return .skip }
                if e.isDataless { s.cloud += 1; return .skip }
                s.folders += 1
                s.bytes += e.allocSize
            case .file, .symlink, .other:
                if e.isDataless { s.cloud += 1; return .go }
                guard e.isFirstLink else { return .go }
                s.files += 1
                if e.kind == .file, e.cloneRefCount > 1, e.cloneID != 0 {
                    s.families[e.cloneID, default: Family(alloc: e.allocSize, seen: 0, members: e.cloneRefCount)].seen += 1
                } else {
                    s.bytes += e.allocSize
                }
                if let progress {
                    s.sinceReport += 1
                    if s.sinceReport >= every {
                        let (bytes, files) = totals.add(bytes: s.bytes, files: s.sinceReport)
                        s.bytes = 0
                        s.sinceReport = 0
                        progress(SizeProgress(allocated: ByteCount(bytes), files: files, currentFolder: path + "/" + e.parent))
                    }
                }
            }
            return .go
        }
        var families: [UInt64: Family] = [:]
        var bytes = totals.bytes + Int64(st.st_blocks) * 512
        for s in walked.states {
            bytes += s.bytes
            result.files += s.files
            result.folders += s.folders
            result.skippedCloudOnly += s.cloud
            result.skippedOtherVolumes += s.mounts
            for (id, f) in s.families {
                families[id, default: Family(alloc: f.alloc, seen: 0, members: f.members)].seen += f.seen
            }
        }
        // A full-clone family frees its blocks only when every member goes.
        for f in families.values where f.seen >= Int(f.members) { bytes += f.alloc }
        result.folders += 1  // the top
        result.allocated = ByteCount(bytes)
        result.unreadable = walked.summary.unreadable
        result.wasCancelled = walked.summary.cancelled
        progress?(SizeProgress(allocated: result.allocated, files: result.files, currentFolder: path))
        return result
    }

    /// `SF_DATALESS` from <sys/stat.h>: the file's data lives only in the cloud.
    static let datalessFlag: UInt32 = 0x4000_0000

    /// Bytes and files already reported, shared by the walking threads.
    final class ProgressTotals: Sendable {
        private let state = Mutex<(bytes: Int64, files: Int)>((0, 0))
        func add(bytes: Int64, files: Int) -> (Int64, Int) {
            state.withLock { $0.bytes += bytes; $0.files += files; return ($0.bytes, $0.files) }
        }
        var bytes: Int64 { state.withLock { $0.bytes } }
    }
}

extension DirectorySizer {
    /// Async convenience: measures on a background executor and reports progress.
    /// Cancelling the calling task stops the walk.
    public func measure(_ url: URL, progress: (@Sendable (SizeProgress) -> Void)? = nil) async -> SizeResult {
        let flag = SizerCancelFlag()
        let task = Task.detached(priority: .userInitiated) { [self] in
            self.measure(url, progress: progress, isCancelled: { flag.isSet })
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            flag.set()
            task.cancel()
        }
    }
}

/// Set once from any thread, read from any thread.
public final class SizerCancelFlag: Sendable {
    private let value = Atomic<Bool>(false)
    public init() {}
    public func set() { value.store(true, ordering: .relaxed) }
    public var isSet: Bool { value.load(ordering: .relaxed) }
}
