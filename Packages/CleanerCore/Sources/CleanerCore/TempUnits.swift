import Darwin
import Foundation

/// Whether a file or folder is left over: the person's own, with nothing in it written, moved or
/// read for a while, and not open in any program. The scan asks this for temporary files and for
/// caches nobody names, and the re-check right before a clean asks again. Read-only.
public enum IdleCheck {
    public enum Verdict: Sendable, Equatable {
        case leftOver
        /// Something in it was used at this time.
        case used(Date)
        /// Not the person's own, a link, a socket, or it holds something that must stay.
        case notOffered
    }

    /// - Parameter holds: things that keep the whole unit (a repository, a key).
    public static func look(at path: String, idleSince cutoff: Date, openPaths: Set<String>,
                            holds: @escaping @Sendable (BulkEntry) -> Bool = { _ in false }) -> Verdict {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_uid == getuid() else { return .notOffered }
        let kind = st.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else { return .notOffered }
        let limit = Int(cutoff.timeIntervalSince1970)
        // A folder's own read time moves whenever anything lists it, so only files count there.
        let top = max(st.st_mtimespec.tv_sec, st.st_ctimespec.tv_sec, kind == S_IFREG ? st.st_atimespec.tv_sec : 0)
        if top > limit { return .used(Date(timeIntervalSince1970: TimeInterval(top))) }
        if openPaths.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) { return .used(Date()) }
        guard kind == S_IFDIR else { return .leftOver }

        struct State { var newest = 0; var holds = false }
        let walked = BulkWalk.walk(path, threads: 2, makeState: { State() }) { (s: inout State, e: BulkEntry) -> BulkVisit in
            if e.isMountPoint || e.isDataless || holds(e) { s.holds = true; return .stop }
            let used = max(e.modified, e.changed, e.kind == .file ? e.accessed : 0)
            if used > s.newest { s.newest = used }
            return used > limit ? .stop : .go
        }
        if walked.states.contains(where: \.holds) || walked.summary.unreadable > 0 { return .notOffered }
        let newest = walked.states.map(\.newest).max() ?? 0
        return newest > limit ? .used(Date(timeIntervalSince1970: TimeInterval(newest))) : .leftOver
    }

}

/// The shared temporary folder, taken in whole units (`CacheShapes.isTempUnit`).
public enum TempUnits {
    public static let defaultFolder = URL(fileURLWithPath: "/private/tmp", isDirectory: true)

    /// Every unit in the temporary folder: direct children, and one level of session folders for
    /// tools that keep many in one place.
    public static func units(in folder: String) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where !CacheShapes.isSystemTempName(name) {
            let path = folder + "/" + name
            guard CacheShapes.holdsTempSessions(name) else { out.append(path); continue }
            for project in (try? fm.contentsOfDirectory(atPath: path)) ?? [] {
                for session in (try? fm.contentsOfDirectory(atPath: path + "/" + project)) ?? [] {
                    out.append(path + "/" + project + "/" + session)
                }
            }
        }
        return out.filter { CacheShapes.isTempUnit($0, tempDir: folder) }.sorted()
    }
}

/// The files and working folders the person's own programs have open right now, below one folder.
/// Asks the kernel about each process; opens nothing.
public enum OpenFiles {
    public static func paths(under folder: String) -> Set<String> {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        var out = Set<String>()
        let prefix = folder + "/"
        func add(_ raw: UnsafeRawBufferPointer) {
            let path = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            let real = path.hasPrefix("/tmp/") || path.hasPrefix("/var/") ? "/private" + path : path
            if real.hasPrefix(prefix) { out.insert(real) }
        }
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var cwd = proc_vnodepathinfo()
            let cwdSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &cwd, cwdSize) == cwdSize {
                withUnsafeBytes(of: &cwd.pvi_cdir.vip_path) { add($0) }
            }
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.stride + 8)
            let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
            guard got > 0 else { continue }
            for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
                withUnsafeBytes(of: &info.pvip.vip_path) { add($0) }
            }
        }
        return out
    }
}
