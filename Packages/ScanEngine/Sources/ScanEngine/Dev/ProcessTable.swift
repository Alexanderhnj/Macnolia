import Darwin
import Foundation

/// One process as the Dev modules see it: identity, family, age and the memory it holds.
public struct ProcessRow: Sendable, Hashable, Identifiable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var ppid: Int32
    public var uid: UInt32
    public var name: String
    /// The executable's path ("" when macOS does not say).
    public var path: String
    /// When it started (seconds since 1970). Used to make sure a pid still means the same process.
    public var started: TimeInterval
    /// Memory footprint, as Activity Monitor shows it.
    public var footprint: Int64
    /// CPU time used since it started, in seconds.
    public var cpuSeconds: Double
    /// Whether it still has a terminal. A dev tool without one, under launchd, lost its terminal or app.
    public var hasTerminal: Bool

    public init(pid: Int32, ppid: Int32, uid: UInt32 = 501, name: String, path: String = "", started: TimeInterval,
                footprint: Int64 = 0, cpuSeconds: Double = 0, hasTerminal: Bool = false) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.name = name
        self.path = path
        self.started = started
        self.footprint = footprint
        self.cpuSeconds = cpuSeconds
        self.hasTerminal = hasTerminal
    }

    public func uptime(now: Date) -> TimeInterval { max(0, now.timeIntervalSince1970 - started) }
}

/// A read of every process this user can see, with helpers to walk families.
public struct ProcessTable: Sendable {
    public var rows: [Int32: ProcessRow]

    public init(rows: [ProcessRow]) {
        self.rows = Dictionary(rows.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The process and everything started under it.
    public func family(of pid: Int32) -> [ProcessRow] {
        var children: [Int32: [Int32]] = [:]
        for row in rows.values { children[row.ppid, default: []].append(row.pid) }
        var out: [ProcessRow] = []
        var stack = [pid]
        var seen: Set<Int32> = []
        while let p = stack.popLast() {
            guard seen.insert(p).inserted, let row = rows[p] else { continue }
            out.append(row)
            stack += children[p] ?? []
        }
        return out
    }

    /// The chain of parents up to launchd, nearest first.
    public func ancestors(of pid: Int32) -> [ProcessRow] {
        var out: [ProcessRow] = []
        var current = rows[pid]?.ppid ?? 0
        var guardCount = 0
        while current > 1, let row = rows[current], guardCount < 64 {
            out.append(row)
            current = row.ppid
            guardCount += 1
        }
        return out
    }

    /// Reads the live table (this user's processes; others are skipped).
    public static func live() -> ProcessTable {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return ProcessTable(rows: []) }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        let me = getuid()
        var rows: [ProcessRow] = []
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == me else { continue }
            var usage = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            let path = pathLen > 0 ? String(decoding: pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
            let comm = withUnsafeBytes(of: info.pbi_name) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            let name = path.isEmpty ? comm : (path as NSString).lastPathComponent
            let cpu = ok == 0 ? Double(usage.ri_user_time + usage.ri_system_time) * timebaseRatio / 1e9 : 0
            rows.append(ProcessRow(pid: pid, ppid: Int32(info.pbi_ppid), uid: info.pbi_uid, name: name, path: path,
                                   started: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6,
                                   footprint: ok == 0 ? Int64(usage.ri_phys_footprint) : 0, cpuSeconds: cpu,
                                   hasTerminal: info.e_tdev != UInt32(bitPattern: -1) && info.e_tdev != 0))
        }
        return ProcessTable(rows: rows)
    }

    private static let timebaseRatio: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(max(1, info.denom))
    }()

    /// The command line of one of this user's processes. Only used for launchd_sim (to learn
    /// which simulator it runs) and for dev tools, and always passed through `CommandSummary`
    /// before anything is shown.
    public static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return [] }
        return parseProcArgs(Array(buf.prefix(size)))
    }

    /// KERN_PROCARGS2 layout: argc (Int32), the executable path, padding NULs, then argc strings.
    static func parseProcArgs(_ buf: [UInt8]) -> [String] {
        guard buf.count > 4 else { return [] }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < buf.count, buf[i] != 0 { i += 1 }     // executable path
        while i < buf.count, buf[i] == 0 { i += 1 }     // padding
        var args: [String] = []
        while args.count < argc, i < buf.count {
            let start = i
            while i < buf.count, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    /// The working folder of one of this user's processes.
    public static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty || path == "/" ? nil : path
    }
}

/// A command line made safe to show: the program and the words that say what it is, never
/// values that could be tokens, keys or passwords.
public enum CommandSummary {
    static let secretWords = ["token", "secret", "password", "passwd", "apikey", "api-key", "api_key", "auth", "bearer",
                              "credential", "private", "session", "cookie", "key"]

    public static func make(_ args: [String], limit: Int = 4) -> String {
        // Some tools rewrite argv[0] into the whole command line ("server --flag=value"), so
        // split a first word that holds spaces and is not a real path, and filter every piece.
        var args = args
        if let head = args.first, head.contains(" "), !FileManager.default.fileExists(atPath: head) {
            args = head.split(separator: " ").map(String.init) + args.dropFirst()
        }
        guard let first = args.first else { return "" }
        let name = (first as NSString).lastPathComponent
        if isSecret(name) { return "" }
        var out = [name]
        var skipNext = false
        for arg in args.dropFirst() {
            if out.count >= limit { break }
            if skipNext { skipNext = false; continue }
            let lower = arg.lowercased()
            if arg == "--" { break }
            if secretWords.contains(where: { lower.contains($0) }) {
                // A flag like --token takes the next word as its value.
                if arg.hasPrefix("-") && !arg.contains("=") { skipNext = true }
                continue
            }
            if arg.contains("=") || arg.contains("://") || isSecret(arg) { continue }
            out.append(arg.hasPrefix("/") ? shortPath(arg) : arg)
        }
        return out.joined(separator: " ")
    }

    /// A word that looks random as a whole, or holds a long random run between separators
    /// (`--client_abc123…`), is treated as a secret.
    static func isSecret(_ s: String) -> Bool {
        if looksRandom(s) { return true }
        let runs = s.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return runs.contains { run in
            run.count >= 16 && run.contains(where: \.isNumber) && run.contains(where: \.isLetter)
                && run.contains(where: \.isUppercase) && run.contains(where: \.isLowercase)
        }
    }

    /// Long runs of letters and digits with no separators look like keys or hashes.
    static func looksRandom(_ s: String) -> Bool {
        guard s.count >= 24 else { return false }
        let alnum = s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        let hasDigit = s.contains { $0.isNumber }
        let hasLetter = s.contains { $0.isLetter }
        return Double(alnum) / Double(s.count) > 0.9 && hasDigit && hasLetter && !s.contains("/")
    }

    static func shortPath(_ p: String) -> String {
        let parts = p.split(separator: "/")
        return parts.count > 2 ? "…/" + parts.suffix(2).joined(separator: "/") : p
    }
}
