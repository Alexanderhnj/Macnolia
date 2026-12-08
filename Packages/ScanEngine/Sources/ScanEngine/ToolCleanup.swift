import Foundation

/// The cleanup command of a tool that keeps its own store (pnpm, Go, Docker, the simulator
/// system cache). Deleting those folders by hand can break the tool, so its own command does
/// it. The table is fixed: one rule, one command, no placeholders.
public struct ToolCleanup: Sendable, Equatable, Identifiable {
    /// The rule this command cleans.
    public var id: String
    public var tool: String
    public var arguments: [String]
    /// What the person gives up, in a short sentence for the confirmation.
    public var cost: String

    /// The command as typed in Terminal.
    public var display: String { ([tool] + arguments).joined(separator: " ") }

    public static let all: [ToolCleanup] = [
        ToolCleanup(id: "pnpm.store", tool: "pnpm", arguments: ["store", "prune"],
                    cost: "Packages no project uses any more leave the store. pnpm downloads them again if needed."),
        ToolCleanup(id: "go.module-cache", tool: "go", arguments: ["clean", "-modcache"],
                    cost: "Every downloaded Go module goes. The next build downloads what it needs again."),
        ToolCleanup(id: "docker.build-cache", tool: "docker", arguments: ["builder", "prune", "-f"],
                    cost: "Unused build cache goes. The next image build takes longer."),
        ToolCleanup(id: "docker.images", tool: "docker", arguments: ["image", "prune", "-a", "-f"],
                    cost: "Every image no container uses goes. Docker pulls or builds them again when needed."),
        ToolCleanup(id: "simulators.dyld-cache", tool: "xcrun", arguments: ["simctl", "runtime", "dyld_shared_cache", "remove", "--all"],
                    cost: "Simulators start slower the first time while the cache is built again."),
    ]

    public static func forRule(_ id: String) -> ToolCleanup? { all.first { $0.id == id } }

    /// Where tools are looked for. Never the shell's PATH, which a project could have changed.
    public static func searchFolders(home: URL) -> [String] {
        ["/usr/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/local/go/bin",
         home.appendingPathComponent("Library/pnpm").path, home.appendingPathComponent(".local/bin").path,
         "/Applications/Docker.app/Contents/Resources/bin"]
    }

    /// The tool's full path, or nil when it is not installed in a known place.
    public func locate(home: URL, isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        Self.searchFolders(home: home).map { $0 + "/" + tool }.first(where: isExecutable)
    }

    /// A plain PATH for the tool itself (pnpm starts node, docker starts its helpers).
    public static func environment(home: URL) -> [String: String] {
        ["PATH": (searchFolders(home: home) + ["/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")]
    }
}

/// When the automatic clean is due. It only ever takes what Smart Scan ticks by itself (the
/// Safe tier), and only while the app or its menu bar item is running.
public enum CleanSchedule: String, Sendable, CaseIterable, Identifiable {
    case off = "Off", daily = "Every day", weekly = "Every week", monthly = "Every month"
    public var id: String { rawValue }

    public var interval: TimeInterval? {
        switch self {
        case .off: nil
        case .daily: 86_400
        case .weekly: 7 * 86_400
        case .monthly: 30 * 86_400
        }
    }

    /// Due when it never ran or the interval has passed. A clock set back counts as due.
    public func isDue(last: Date?, now: Date) -> Bool {
        guard let interval else { return false }
        guard let last else { return true }
        return now < last || now.timeIntervalSince(last) >= interval
    }
}
