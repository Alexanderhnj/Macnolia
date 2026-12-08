import AppKit
import Foundation

/// Detects Full Disk Access without reading anything: it only asks whether a
/// folder that macOS guards behind Full Disk Access can be opened for listing.
enum FullDiskAccess {
    enum Status: Equatable { case granted, denied, unknown }

    static func check(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Status {
        // Only folders that Full Disk Access alone guards: macOS refuses them at once without
        // asking. (Other apps' containers are not probed: opening one makes macOS ask the user
        // and wait for an answer.)
        let guarded = ["Library/Safari", "Library/Mail", "Library/Messages",
                       "Library/Application Support/com.apple.TCC"]
        for rel in guarded {
            let path = home.appendingPathComponent(rel).path
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }  // does not exist on this Mac
            if let dir = opendir(path) {
                closedir(dir)
                return .granted
            }
            if errno == EPERM || errno == EACCES { return .denied }
        }
        return .unknown
    }

    /// Opens System Settings at Privacy & Security > Full Disk Access.
    @MainActor static func openSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }
}
