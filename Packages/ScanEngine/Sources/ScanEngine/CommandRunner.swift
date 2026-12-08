import Foundation

public enum CommandError: Error, Equatable, CustomStringConvertible {
    case notAllowed(String)
    case notFound(String)
    case failed(status: Int32, stderr: String)
    case timedOut

    public var description: String {
        switch self {
        case .notAllowed(let c): "Refused to run \(c): not on the read-only allowlist."
        case .notFound(let c): "\(c) is not installed."
        case .failed(let s, let e): "Exited with \(s): \(e)"
        case .timedOut: "Took too long and was stopped."
        }
    }
}

/// Runs a small allowlist of read-only commands: listing simulators and runtimes,
/// asking git about state, asking Docker for disk usage and listing local snapshots. Anything else is refused,
/// so no code path in the scanner can run a command that changes the disk.
public struct CommandRunner: Sendable {
    public var timeout: Duration

    public init(timeout: Duration = .seconds(20)) {
        self.timeout = timeout
    }

    /// Whether `arguments` for `executable` are on the read-only allowlist.
    public static func isAllowed(executable: String, arguments: [String]) -> Bool {
        let name = (executable as NSString).lastPathComponent
        switch name {
        case "xcrun":
            return arguments.starts(with: ["simctl", "list"]) || arguments.starts(with: ["simctl", "runtime", "list"])
                || arguments == ["--sdk", "iphonesimulator", "--show-sdk-version"]
        case "git":
            // Skip global options (-C dir, -c key=value) to find the subcommand.
            var i = 0
            while i < arguments.count, arguments[i] == "-C" || arguments[i] == "-c" { i += 2 }
            guard i < arguments.count else { return false }
            let sub = arguments[i]
            let rest = Array(arguments[(i + 1)...])
            switch sub {
            case "remote": return rest.isEmpty || rest == ["-v"]
            case "status", "rev-list", "rev-parse": return !rest.contains { $0.hasPrefix("--output") }
            case "worktree": return rest == ["list", "--porcelain"]
            case "log": return rest.count <= 3 && rest.allSatisfy { $0 == "-1" || $0.hasPrefix("--format=") || !$0.hasPrefix("-") }
                && !rest.contains { $0.hasPrefix("--output") }
            case "merge-base": return rest.count == 3 && rest[0] == "--is-ancestor"
            case "ls-files":
                // Two read-only listings: the files git ignores, and which tracked files sit
                // under given folders (everything after "--" is a path, never an option).
                return rest == ["-o", "-i", "--exclude-standard", "--directory"] || (rest.count >= 2 && rest[0] == "--")
            default: return false
            }
        case "docker":
            return arguments.starts(with: ["system", "df"])
        case "lsof":
            // Which of this user's processes listen on a TCP port. Nothing else.
            return arguments == ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pn"]
        case "brew":
            // Two read-only queries; brew never installs, upgrades or cleans up from here.
            return arguments == ["outdated", "--cask", "--greedy-auto-updates", "--json"]
                || arguments == ["info", "--cask", "--json=v2", "--installed"]
        case "diskutil":
            // The system volume's own use, for the storage overview. Nothing else.
            return arguments == ["info", "-plist", "/"]
        case "launchctl":
            // Listing what launchd has loaded; never load, unload, enable or disable.
            return arguments == ["list"] || arguments == ["print", "system"]
        case "tmutil":
            // Listing local snapshots only; no other tmutil verb is ever run.
            return arguments.count == 2 && arguments[0] == "listlocalsnapshots" && arguments[1].hasPrefix("/")
        default:
            return false
        }
    }

    /// The only commands that change state, and only by stopping something: shutting down a
    /// simulator (one by UDID, or all). They run only from a button the user clicked and
    /// confirmed; nothing in a scan calls this.
    public static func isAllowedStop(executable: String, arguments: [String]) -> Bool {
        guard (executable as NSString).lastPathComponent == "xcrun", arguments.count == 3,
              arguments[0] == "simctl", arguments[1] == "shutdown" else { return false }
        let target = arguments[2]
        return target == "all" || UUID(uuidString: target) != nil
    }

    public func runStop(_ executable: String, _ arguments: [String]) async throws -> String {
        guard Self.isAllowedStop(executable: executable, arguments: arguments) else {
            throw CommandError.notAllowed(([executable] + arguments).joined(separator: " "))
        }
        return try await execute(executable, arguments, environment: [:])
    }

    /// Commands an app update the user clicked may run, and nothing else: unpacking a signed
    /// archive inside the staging folder (ditto, tar, hdiutil attach/detach), `brew upgrade --cask`
    /// for one cask, `mas upgrade` for one App Store id, and the Gatekeeper check `spctl --assess`.
    /// Every path must be inside `staging`; none of them removes anything.
    public static func isAllowedUpdate(executable: String, arguments a: [String], staging: String) -> Bool {
        // /var and /tmp are links to /private/...; compare without that prefix.
        func plain(_ p: String) -> String {
            let std = (p as NSString).standardizingPath
            return std.hasPrefix("/private/") ? String(std.dropFirst("/private".count)) : std
        }
        let root = plain(staging)
        func inside(_ p: String) -> Bool {
            let std = plain(p)
            return !p.contains("..") && root.count > 1 && (std == root || std.hasPrefix(root + "/"))
        }
        let token = #"^[a-z0-9][a-z0-9@._+-]{0,100}$"#
        switch (executable as NSString).lastPathComponent {
        case "ditto":
            if a.count == 4, a[0] == "-x", a[1] == "-k" { return inside(a[2]) && inside(a[3]) }
            return a.count == 2 && a[0].hasSuffix(".app") && inside(a[0]) && inside(a[1])
        case "tar":
            return a.count == 4 && a[0] == "-xf" && a[2] == "-C" && inside(a[1]) && inside(a[3])
        case "hdiutil":
            if a.count == 7, Array(a[0..<5]) == ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint"] {
                return inside(a[5]) && inside(a[6])
            }
            return a.count == 3 && a[0] == "detach" && a[1] == "-force" && inside(a[2])
        case "spctl":
            return a.count == 4 && Array(a[0..<3]) == ["--assess", "--type", "execute"] && inside(a[3])
        case "brew":
            return a.count == 3 && a[0] == "upgrade" && a[1] == "--cask" && a[2].range(of: token, options: .regularExpression) != nil
        case "mas":
            return a.count == 2 && a[0] == "upgrade" && !a[1].isEmpty && a[1].allSatisfy(\.isNumber)
        default:
            return false
        }
    }

    /// Runs one update command (see `isAllowedUpdate`), passing each output line to `onLine`.
    public func runUpdate(_ executable: String, _ arguments: [String], staging: String, environment: [String: String] = [:],
                          onLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        guard Self.isAllowedUpdate(executable: executable, arguments: arguments, staging: staging) else {
            throw CommandError.notAllowed(([executable] + arguments).joined(separator: " "))
        }
        return try await execute(executable, arguments, environment: environment, onLine: onLine)
    }

    public func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) async throws -> String {
        guard Self.isAllowed(executable: executable, arguments: arguments) else {
            throw CommandError.notAllowed(([executable] + arguments).joined(separator: " "))
        }
        return try await execute(executable, arguments, environment: environment)
    }

    private func execute(_ executable: String, _ arguments: [String], environment: [String: String],
                         onLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw CommandError.notFound(executable) }
        let timeout = self.timeout
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env.merge(environment) { _, new in new }
            process.environment = env
            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            let box = OutputBox()
            out.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                box.append(d, err: false)
                if let onLine { String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline).forEach { onLine(String($0)) } }
            }
            err.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                box.append(d, err: true)
                if let onLine { String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline).forEach { onLine(String($0)) } }
            }
            process.terminationHandler = { p in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                box.append(out.fileHandleForReading.readDataToEndOfFile(), err: false)
                if box.timedOut {
                    continuation.resume(throwing: CommandError.timedOut)
                } else if p.terminationStatus == 0 {
                    continuation.resume(returning: box.stdout)
                } else {
                    continuation.resume(throwing: CommandError.failed(status: p.terminationStatus, stderr: box.stderr))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: CommandError.notFound(executable))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) {
                if process.isRunning {
                    box.timedOut = true
                    process.terminate()
                }
            }
        }
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var errData = Data()
    private var _timedOut = false

    func append(_ data: Data, err: Bool) {
        lock.withLock { if err { errData.append(data) } else { out.append(data) } }
    }
    var stdout: String { lock.withLock { String(decoding: out, as: UTF8.self) } }
    var stderr: String { lock.withLock { String(decoding: errData, as: UTF8.self) } }
    var timedOut: Bool {
        get { lock.withLock { _timedOut } }
        set { lock.withLock { _timedOut = newValue } }
    }
}

// MARK: Cleanup commands

extension CommandRunner {
    /// A tool's own cleanup command, word for word from `ToolCleanup.all` or `MaintenanceTask`:
    /// nothing is built from scan data, a path or user input. They run only from a button the
    /// person clicked and confirmed with the command in front of them.
    public static func isAllowedCleanup(executable: String, arguments: [String]) -> Bool {
        let name = (executable as NSString).lastPathComponent
        return ToolCleanup.all.contains { $0.tool == name && $0.arguments == arguments }
            || MaintenanceTask.all.contains { $0.command.map { $0.executable == executable && $0.arguments == arguments } ?? false }
    }

    public func runCleanup(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) async throws -> String {
        guard Self.isAllowedCleanup(executable: executable, arguments: arguments) else {
            throw CommandError.notAllowed(([executable] + arguments).joined(separator: " "))
        }
        return try await execute(executable, arguments, environment: environment)
    }
}
