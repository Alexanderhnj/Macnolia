import CoreServices
import Foundation

/// Apps the user removed on their own (dragged to the Trash, deleted by an installer) and the
/// files they left behind. Only bundle-id matches in places only apps write count, the same
/// rule as the Uninstaller's Leftovers list; nothing here is ever ticked or moved.
public enum RemovedApps {
    /// Bundle id to app name, for apps in the app folders.
    public typealias Known = [String: String]

    public static func known(_ apps: [InstalledApp]) -> Known {
        var out: Known = [:]
        for app in apps where !app.isSystem { out[app.bundleID.lowercased()] = app.name }
        return out
    }

    /// Apps that were in `previous` and are gone now.
    public static func removed(previous: Known, current: Known) -> Known {
        previous.filter { current[$0.key] == nil }
    }

    /// Launch Services still knows an app that is only in the Trash; that does not count.
    public static func knownOutsideTrash(_ id: String, urls: (String) -> [URL] = launchServicesURLs) -> Bool {
        urls(id).contains { !$0.path.contains("/.Trash/") && !$0.path.contains("/.Trashes/") && FileManager.default.fileExists(atPath: $0.path) }
    }

    public static func launchServicesURLs(_ id: String) -> [URL] {
        (LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL]) ?? []
    }

    /// Leftover sets of the removed apps only, named after the app as it was installed.
    public static func leftovers(of removed: Known, installed: [InstalledApp], options: FootprintOptions,
                                 isKnownApp: (String) -> Bool = { knownOutsideTrash($0) }) -> [LeftoverSet] {
        guard !removed.isEmpty else { return [] }
        return AppFootprint.leftovers(installed: installed, options: options, isKnownApp: isKnownApp)
            .filter { removed[$0.bundleID] != nil }
            .map { set in
                var set = set
                if let name = removed[set.bundleID] { set.name = name }
                return set
            }
    }
}
