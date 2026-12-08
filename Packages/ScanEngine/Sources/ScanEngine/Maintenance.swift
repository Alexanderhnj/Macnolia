import Foundation

/// Decides when the menu bar companion warns about low disk space: when free space falls
/// under the threshold, and never more than once a day.
public struct LowDiskAlert: Sendable, Equatable {
    /// Free space as a share of the disk, 0...1, under which to warn.
    public var threshold: Double
    public var minimumInterval: TimeInterval
    /// Never warn with more free than this: 10% of a 2 TB disk is still plenty.
    public var cap: Int64

    public init(threshold: Double = 0.10, minimumInterval: TimeInterval = 24 * 3600, cap: Int64 = 20_000_000_000) {
        self.threshold = threshold
        self.minimumInterval = minimumInterval
        self.cap = cap
    }

    public func shouldNotify(free: Int64, total: Int64, lastSent: Date?, now: Date, enabled: Bool) -> Bool {
        guard enabled, total > 0, free >= 0 else { return false }
        guard Double(free) < min(Double(total) * threshold, Double(cap)) else { return false }
        if let lastSent, now.timeIntervalSince(lastSent) < minimumInterval, now >= lastSent { return false }
        return true
    }
}

/// Maintenance tasks people look for in a cleaner, explained honestly. Each runs only from its
/// own button, after a confirmation. Two need root: macOS asks for the administrator password
/// in its own dialog, and the app never sees it.
public struct MaintenanceTask: Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var symbol: String
    public var what: String
    public var helps: String
    public var cost: String
    /// Run as the user, through `CommandRunner.runCleanup`.
    public var command: Command?
    /// Run as root behind macOS's own administrator prompt. Fixed text, absolute paths.
    public var adminScript: String?

    public struct Command: Sendable, Equatable {
        public var executable: String
        public var arguments: [String]
    }

    public static let all: [MaintenanceTask] = [
        MaintenanceTask(id: "dns", title: "Flush the DNS cache", symbol: "network",
                        what: "Forgets the addresses macOS remembered for website names.",
                        helps: "When one site will not load after it moved, or after changing networks or VPNs.",
                        cost: "Nothing noticeable: names are looked up again on first visit. Needs an administrator password.",
                        adminScript: "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"),
        MaintenanceTask(id: "launchservices", title: "Rebuild the Launch Services database", symbol: "square.stack.3d.up",
                        what: "Rebuilds macOS's list of which app opens which kind of file.",
                        helps: "When \"Open With\" shows duplicates or removed apps, or files open in the wrong app.",
                        cost: "Your default apps for some file types may reset, and Finder can be slow for a minute.",
                        command: Command(executable: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                                         arguments: ["-r", "-f", "-all", "local,system,user"])),
        MaintenanceTask(id: "spotlight", title: "Reindex Spotlight for a disk", symbol: "magnifyingglass",
                        what: "Throws away Spotlight's index of a disk and builds it again.",
                        helps: "When Spotlight or Mail search misses files you know exist.",
                        cost: "Search is incomplete and the Mac works harder for minutes to hours while it rebuilds. Needs an administrator password.",
                        adminScript: "/usr/bin/mdutil -E /"),
        MaintenanceTask(id: "quicklook", title: "Clear the Quick Look thumbnail cache", symbol: "photo.on.rectangle",
                        what: "Removes the stored previews Finder and Quick Look show for files.",
                        helps: "When thumbnails look stale or wrong after a file changed.",
                        cost: "Thumbnails are drawn again as you browse, which is a little slower at first.",
                        command: Command(executable: "/usr/bin/qlmanage", arguments: ["-r", "cache"])),
    ]
}
