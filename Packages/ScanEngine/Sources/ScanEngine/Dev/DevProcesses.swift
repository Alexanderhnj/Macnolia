import Darwin
import Foundation

/// A process the Dev Processes module shows, with the evidence for how it is classed.
public struct DevProcess: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// Holds a TCP port.
        case server = "Dev server"
        /// Its terminal or app is gone and launchd adopted it.
        case orphan = "Orphaned"
        /// Running for a day or more with almost no CPU.
        case idle = "Long idle"
    }

    public var id: Int32 { row.pid }
    public var row: ProcessRow
    public var kind: Kind
    public var tool: String
    /// A short, redacted description of the command line.
    public var command: String
    public var ports: [Int]
    public var workingDirectory: String?
    /// The project folder it runs in, when that is under a project root.
    public var project: String?
    /// The app it belongs to, when it runs inside an app bundle or under an open app.
    public var app: String?
    public var appIsOpen: Bool
    /// Memory of the process and everything started under it.
    public var memory: Int64
    public var evidence: [String]

    /// Grouped by project, else by tool.
    public var groupKey: String { project ?? tool }

    /// Why it is never part of a bulk quit, or nil: a process of an app that is open is the
    /// app's business, quit from the app itself.
    public var protectedReason: String? {
        appIsOpen ? "Belongs to \(app ?? "an app"), which is open" : nil
    }

    public init(row: ProcessRow, kind: Kind, tool: String, command: String, ports: [Int], workingDirectory: String?,
                project: String?, app: String?, appIsOpen: Bool, memory: Int64, evidence: [String]) {
        self.row = row
        self.kind = kind
        self.tool = tool
        self.command = command
        self.ports = ports
        self.workingDirectory = workingDirectory
        self.project = project
        self.app = app
        self.appIsOpen = appIsOpen
        self.memory = memory
        self.evidence = evidence
    }
}

/// Decides which processes count as dev servers, orphans and long-idle helpers. Deliberately
/// conservative: a process is only called orphaned when every sign agrees.
public enum DevProcessClassifier {
    static let toolNames: Set<String> = ["node", "bun", "deno", "python", "python3", "ruby", "uv", "uvx", "npm", "npx", "pnpm",
                                         "yarn", "tsx", "ts-node", "esbuild", "vite", "next-server", "turbo", "webpack", "php",
                                         "java", "go", "cargo", "dotnet", "codex", "claude", "gemini", "ollama", "watchman",
                                         "rails", "puma", "gunicorn", "uvicorn", "flask", "jupyter", "jupyter-lab", "sourcekit-lsp"]

    public static func isDevTool(_ row: ProcessRow) -> Bool {
        let name = row.name.lowercased()
        if toolNames.contains(name) || name.hasPrefix("python3.") || name.contains("mcp") { return true }
        if row.path.contains("/node_modules/.bin/") || row.path.contains("/.bun/bin/") || row.path.contains("/.cargo/bin/") { return true }
        return false
    }

    /// The outermost app bundle in a path.
    static func appBundle(_ path: String) -> String? { ProcessGroup.outermostApp(path) }

    public struct Inputs: Sendable {
        public var table: ProcessTable
        /// pid -> listening TCP ports.
        public var listeners: [Int32: [Int]]
        /// pids launchd runs as jobs (from `launchctl list`).
        public var launchdJobs: Set<Int32>
        /// Paths of app bundles that are open right now.
        public var openApps: Set<String>
        public var projectRoots: [String]
        public var now: Date
        public var arguments: @Sendable (Int32) -> [String]
        public var workingDirectory: @Sendable (Int32) -> String?

        public init(table: ProcessTable, listeners: [Int32: [Int]], launchdJobs: Set<Int32>, openApps: Set<String>,
                    projectRoots: [String], now: Date = Date(),
                    arguments: @escaping @Sendable (Int32) -> [String] = { _ in [] },
                    workingDirectory: @escaping @Sendable (Int32) -> String? = { _ in nil }) {
            self.table = table
            self.listeners = listeners
            self.launchdJobs = launchdJobs
            self.openApps = openApps
            self.projectRoots = projectRoots
            self.now = now
            self.arguments = arguments
            self.workingDirectory = workingDirectory
        }
    }

    public static let orphanMinimumAge: TimeInterval = 10 * 60
    public static let idleMinimumAge: TimeInterval = 24 * 3600
    /// CPU seconds per second of life under which a process counts as idle (0.05 %).
    public static let idleCPUShare = 0.0005

    public static func classify(_ input: Inputs) -> [DevProcess] {
        var out: [DevProcess] = []
        for row in input.table.rows.values {
            let ports = (input.listeners[row.pid] ?? []).sorted()
            let devTool = isDevTool(row)
            let bundle = appBundle(row.path)
            // Processes of apps are the app's business unless they are a dev server.
            if bundle != nil && ports.isEmpty && !devTool { continue }
            let age = row.uptime(now: input.now)
            let ancestorApp = input.table.ancestors(of: row.pid).lazy.compactMap { appBundle($0.path) }.first
            let app = bundle ?? ancestorApp
            let appOpen = app.map { input.openApps.contains($0) } ?? false

            var kind: DevProcess.Kind?
            var evidence: [String] = []
            let parentGone = row.ppid == 1
            if devTool, parentGone, !input.launchdJobs.contains(row.pid), !row.hasTerminal, age >= orphanMinimumAge,
               !(bundle.map { input.openApps.contains($0) } ?? false) {
                kind = .orphan
                evidence = ["Parent is launchd: the terminal or app that started it has closed",
                            "Not a job launchd manages", "No terminal attached",
                            "Running for \(duration(age))"]
            } else if !ports.isEmpty, devTool || isUnderProjects(row, input) {
                kind = .server
                evidence = ["Listening on " + ports.map { ":\($0)" }.joined(separator: ", ")]
                if parentGone { evidence.append("Its terminal or app has closed") }
            } else if devTool, age >= idleMinimumAge, row.cpuSeconds / max(1, age) < idleCPUShare {
                kind = .idle
                evidence = ["Running for \(duration(age))", String(format: "Used %.0f s of CPU in that time", row.cpuSeconds)]
            }
            guard let kind else { continue }
            if let app { evidence.append(appOpen ? "Belongs to \(name(ofApp: app)), which is open" : "Started by \(name(ofApp: app))") }
            let cwd = input.workingDirectory(row.pid)
            let project = cwd.flatMap { projectName(for: $0, roots: input.projectRoots) }
            let memory = input.table.family(of: row.pid).reduce(0) { $0 + $1.footprint }
            out.append(DevProcess(row: row, kind: kind, tool: toolName(row), command: CommandSummary.make(input.arguments(row.pid)),
                                  ports: ports, workingDirectory: cwd, project: project, app: app.map(name(ofApp:)),
                                  appIsOpen: appOpen, memory: memory, evidence: evidence))
        }
        // A child of a listed process is already counted in its parent's memory.
        let listed = Set(out.map(\.row.pid))
        out.removeAll { p in input.table.ancestors(of: p.row.pid).contains { listed.contains($0.pid) } }
        return out.sorted { $0.memory > $1.memory }
    }

    static func isUnderProjects(_ row: ProcessRow, _ input: Inputs) -> Bool {
        guard let cwd = input.workingDirectory(row.pid) else { return false }
        return input.projectRoots.contains { cwd.hasPrefix($0 + "/") }
    }

    static func projectName(for cwd: String, roots: [String]) -> String? {
        for root in roots where cwd.hasPrefix(root + "/") {
            return cwd.dropFirst(root.count + 1).split(separator: "/").first.map(String.init)
        }
        return nil
    }

    static func toolName(_ row: ProcessRow) -> String {
        let n = row.name
        if n.lowercased().hasPrefix("python") { return "Python" }
        return n
    }

    static func name(ofApp path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    static func duration(_ t: TimeInterval) -> String {
        if t < 3600 { return "\(Int(t / 60)) min" }
        if t < 86_400 { return "\(Int(t / 3600)) h" }
        let d = Int(t / 86_400)
        return "\(d) day\(d == 1 ? "" : "s")"
    }

    /// Parses `lsof -nP -iTCP -sTCP:LISTEN -F pn`: "p<pid>" then "n<address>:<port>" lines.
    public static func parseListeners(_ output: String) -> [Int32: [Int]] {
        var out: [Int32: Set<Int>] = [:]
        var pid: Int32?
        for line in output.split(separator: "\n") {
            if line.hasPrefix("p") { pid = Int32(line.dropFirst()) }
            if line.hasPrefix("n"), let pid, let colon = line.lastIndex(of: ":"), let port = Int(line[line.index(after: colon)...]) {
                out[pid, default: []].insert(port)
            }
        }
        return out.mapValues { $0.sorted() }
    }

    /// Parses `launchctl list`: "PID Status Label", PID "-" when not running.
    public static func parseLaunchctl(_ output: String) -> Set<Int32> {
        Set(output.split(separator: "\n").dropFirst().compactMap { line in
            line.split(separator: "\t").first.flatMap { Int32($0) }
        })
    }
}

/// Reads everything the classifier needs from this Mac.
public struct DevProcessScanner: Sendable {
    public var runner: CommandRunner
    public var projectRoots: [URL]
    public var openApps: Set<String>

    public init(runner: CommandRunner = CommandRunner(), projectRoots: [URL], openApps: Set<String>) {
        self.runner = runner
        self.projectRoots = projectRoots
        self.openApps = openApps
    }

    public func scan(table: ProcessTable = .live()) async -> [DevProcess] {
        let lsof = (try? await runner.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pn"])) ?? ""
        let launchctl = (try? await runner.run("/bin/launchctl", ["list"])) ?? ""
        let input = DevProcessClassifier.Inputs(
            table: table, listeners: DevProcessClassifier.parseListeners(lsof),
            launchdJobs: DevProcessClassifier.parseLaunchctl(launchctl), openApps: openApps,
            projectRoots: projectRoots.map(\.path),
            arguments: { ProcessTable.arguments(of: $0) }, workingDirectory: { ProcessTable.workingDirectory(of: $0) })
        return DevProcessClassifier.classify(input)
    }
}

/// Stopping things, the only state changes the Dev modules make: a polite quit (SIGTERM),
/// then, if the user asks, a force quit (SIGKILL). Each one is a button the user clicked and
/// confirmed. A pid is only signalled while it is still the same process that was shown.
public protocol ProcessSignalling: Sendable {
    func startTime(of pid: Int32) -> TimeInterval?
    func send(_ signal: Int32, to pid: Int32) -> Bool
    /// Whether the process leads its own process group (a dev server started from a shell
    /// does), so its children can be stopped with it.
    func leadsOwnGroup(_ pid: Int32) -> Bool
    func sendToGroup(_ signal: Int32, leader pid: Int32) -> Bool
}

public extension ProcessSignalling {
    func leadsOwnGroup(_ pid: Int32) -> Bool { false }
    func sendToGroup(_ signal: Int32, leader pid: Int32) -> Bool { false }
}

public struct LiveSignaller: ProcessSignalling {
    public init() {}

    /// Never Macnolia's own group.
    public func leadsOwnGroup(_ pid: Int32) -> Bool {
        pid > 1 && pid != getpid() && getpgid(pid) == pid && pid != getpgrp()
    }

    public func sendToGroup(_ signal: Int32, leader pid: Int32) -> Bool { killpg(pid, signal) == 0 }

    public func startTime(of pid: Int32) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else { return nil }
        return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6
    }

    public func send(_ signal: Int32, to pid: Int32) -> Bool { kill(pid, signal) == 0 }
}

public struct ProcessStopper: Sendable {
    public enum Outcome: Sendable, Equatable {
        case signalled
        /// Already gone.
        case gone
        /// The pid now belongs to another process; nothing was sent.
        case changed
        case refused
    }

    public var signaller: any ProcessSignalling

    public init(signaller: any ProcessSignalling = LiveSignaller()) {
        self.signaller = signaller
    }

    /// Signals the process, and its whole group when it leads one (the way Control-C stops a
    /// dev server and the watchers it started), once it is checked to be the same process,
    /// owned by this user, that was shown.
    public func quit(_ row: ProcessRow, force: Bool = false) -> Outcome {
        guard row.pid > 1 else { return .refused }
        guard let started = signaller.startTime(of: row.pid) else { return .gone }
        guard abs(started - row.started) < 1 else { return .changed }
        let signal = force ? SIGKILL : SIGTERM
        if signaller.leadsOwnGroup(row.pid) {
            return signaller.sendToGroup(signal, leader: row.pid) ? .signalled : .refused
        }
        return signaller.send(signal, to: row.pid) ? .signalled : .refused
    }

    public func isRunning(_ row: ProcessRow) -> Bool {
        guard let started = signaller.startTime(of: row.pid) else { return false }
        return abs(started - row.started) < 1
    }
}

/// Shuts simulators down through simctl. Booted devices only; data stays.
public struct SimulatorStopper: Sendable {
    public var xcrunPath: String
    public var runner: CommandRunner

    public init(xcrunPath: String, runner: CommandRunner = CommandRunner()) {
        self.xcrunPath = xcrunPath
        self.runner = runner
    }

    public func shutDown(udid: String) async throws {
        _ = try await runner.runStop(xcrunPath, ["simctl", "shutdown", udid])
    }

    public func shutDownAll() async throws {
        _ = try await runner.runStop(xcrunPath, ["simctl", "shutdown", "all"])
    }
}
