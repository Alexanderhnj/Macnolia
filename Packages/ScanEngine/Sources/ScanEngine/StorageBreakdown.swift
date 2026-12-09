import Foundation

/// Where the disk's space goes, in the categories people know from Apple's Storage settings.
/// Read-only: each category is measured with DirectorySizer (no cloud downloads, no other
/// volumes), macOS comes from `diskutil info`, and System Data is what is left of the used
/// space, so it is always labelled as an estimate. Folders macOS guards with a consent prompt
/// (Desktop, Documents, Downloads, Pictures, Mail…) are measured only with Full Disk Access.
public enum StorageCategory: String, CaseIterable, Sendable, Identifiable {
    case applications, documents, photos, media, iCloud, developer, mail, trash, macOS, systemData

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .applications: "Applications"
        case .documents: "Documents"
        case .photos: "Photos & Pictures"
        case .media: "Music & Movies"
        case .iCloud: "iCloud Drive"
        case .developer: "Developer"
        case .mail: "Mail & Messages"
        case .trash: "Trash"
        case .macOS: "macOS"
        case .systemData: "System Data"
        }
    }

    public var explanation: String {
        switch self {
        case .applications: "Apps in Applications, for everyone and just you."
        case .documents: "Desktop, Documents and Downloads."
        case .photos: "Your Pictures folder, Photos library included."
        case .media: "Music, podcasts, movies and TV kept on this Mac."
        case .iCloud: "iCloud Drive files kept on this Mac. Files only in iCloud take no space here."
        case .developer: "Xcode, simulators, package caches, toolchains and local models."
        case .mail: "Mail downloads and Messages attachments."
        case .trash: "Things in the Trash still take space until it is emptied."
        case .macOS: "The sealed system itself. Nothing here can or should be removed."
        case .systemData: "Caches, logs, app support files, virtual memory, Time Machine snapshots and other users. Estimated: used space minus everything above."
        }
    }

    /// Paths measured for this category: `~/` means the home folder.
    public var paths: [String] {
        switch self {
        case .applications: ["/Applications", "~/Applications"]
        case .documents: ["~/Desktop", "~/Documents", "~/Downloads"]
        case .photos: ["~/Pictures"]
        case .media: ["~/Music", "~/Movies"]
        case .iCloud: ["~/Library/Mobile Documents"]
        case .developer: ["~/Library/Developer", "~/Developer", "~/.npm", "~/.pnpm-store", "~/.yarn", "~/.bun", "~/.cargo",
                          "~/.rustup", "~/.gradle", "~/.m2", "~/.cache", "~/.ollama", "~/.lmstudio", "~/.pyenv",
                          "~/.conda", "~/.nvm", "~/.docker", "/opt/homebrew",
                          "/usr/local/Homebrew", "/usr/local/Cellar", "/usr/local/Caskroom"]
        case .mail: ["~/Library/Mail", "~/Library/Messages"]
        case .trash: ["~/.Trash"]
        case .macOS, .systemData: []
        }
    }

    /// Folders behind a macOS consent prompt: measured only with Full Disk Access.
    public var needsFullDiskAccess: Bool {
        switch self {
        case .documents, .photos, .media, .iCloud, .mail, .trash: true
        default: false
        }
    }
}

public struct StorageBreakdown: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var category: StorageCategory
        /// Nil while measuring or when it could not be measured.
        public var bytes: Int64?
        public var estimated: Bool
        /// Not measured because it needs Full Disk Access (then counted in System Data).
        public var locked: Bool
        public var id: String { category.rawValue }
    }

    public var total: Int64
    public var available: Int64
    public var purgeable: Int64
    public var rows: [Row]

    public var used: Int64 { max(0, total - available) }

    /// Fills System Data with what the measured rows leave of the used space.
    public mutating func settle() {
        let known = rows.filter { $0.category != .systemData }.compactMap(\.bytes).reduce(0, +)
        if let i = rows.firstIndex(where: { $0.category == .systemData }) {
            rows[i].bytes = max(0, used - known)
            rows[i].estimated = true
        }
    }

    public static func empty(total: Int64, available: Int64, purgeable: Int64, fullDiskAccess: Bool) -> StorageBreakdown {
        StorageBreakdown(total: total, available: available, purgeable: purgeable,
                         rows: StorageCategory.allCases.map {
                             Row(category: $0, bytes: nil, estimated: $0 == .systemData,
                                 locked: $0.needsFullDiskAccess && !fullDiskAccess)
                         })
    }

    /// Measures every category it may, reporting each as it lands.
    public static func measure(home: URL, fullDiskAccess: Bool,
                               runner: CommandRunner = CommandRunner(timeout: .seconds(10)),
                               found: @escaping @Sendable (StorageCategory, Int64?) -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                found(.macOS, await systemVolumeUsed(runner: runner))
            }
            for category in StorageCategory.allCases where !category.paths.isEmpty {
                if category.needsFullDiskAccess && !fullDiskAccess { continue }
                group.addTask(priority: .userInitiated) {
                    var sum: Int64 = 0
                    for path in category.paths {
                        let url = path.hasPrefix("~/") ? home.appendingPathComponent(String(path.dropFirst(2))) : URL(fileURLWithPath: path)
                        var isDir: ObjCBool = false
                        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
                        let r = DirectorySizer(progressEvery: 50_000).measure(url)
                        if r.wasCancelled { return }
                        sum += r.allocated.bytes
                    }
                    found(category, sum)
                }
            }
        }
    }

    /// The sealed system volume's own use, from `diskutil info -plist /` (CapacityInUse).
    public static func systemVolumeUsed(runner: CommandRunner) async -> Int64? {
        guard let out = try? await runner.run("/usr/sbin/diskutil", ["info", "-plist", "/"]) else { return nil }
        return parseCapacityInUse(out)
    }

    static func parseCapacityInUse(_ plist: String) -> Int64? {
        guard let data = plist.data(using: .utf8),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return (dict["CapacityInUse"] as? NSNumber)?.int64Value
    }
}
