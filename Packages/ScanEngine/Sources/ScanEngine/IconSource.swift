import Foundation

/// Where a path's icon comes from. Deciding needs only the path, never the file, so it can run
/// anywhere; looking the icon up is the app's job.
public enum IconSource: Sendable, Equatable {
    /// A folder macOS draws its own way (Desktop, Downloads, Applications, iCloud Drive, a
    /// disk). The name is the icon file in CoreTypes.bundle.
    case system(String)
    /// From the content type alone (the extension, or a plain folder). Used where opening the
    /// file could make macOS ask for permission.
    case type(ext: String, isFolder: Bool)
    /// The Finder icon of the file itself (an app's own icon, a custom folder icon).
    case file

    public static let coreTypes = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

    /// Folders under the home folder with their own icon, by path relative to home.
    static let homeFolders: [String: String] = [
        "": "HomeFolderIcon", "Desktop": "DesktopFolderIcon", "Documents": "DocumentsFolderIcon",
        "Downloads": "DownloadsFolder", "Applications": "ApplicationsFolderIcon", "Library": "LibraryFolderIcon",
        "Movies": "MovieFolderIcon", "Music": "MusicFolderIcon", "Pictures": "PicturesFolderIcon",
        "Public": "PublicFolderIcon", "Developer": "DeveloperFolderIcon", ".Trash": "TrashIcon",
        "Library/Mobile Documents": "SidebariCloud", "Library/Mobile Documents/com~apple~CloudDocs": "SidebariCloud",
    ]

    static let rootFolders: [String: String] = [
        "/Applications": "ApplicationsFolderIcon", "/Library": "LibraryFolderIcon", "/System": "SystemFolderIcon",
        "/Users": "UsersFolderIcon", "/Users/Shared": "PublicFolderIcon",
    ]

    /// Places where opening a file without Full Disk Access can make macOS ask: Desktop,
    /// Documents and Downloads, iCloud and other cloud folders, other apps' data, and disks.
    static let protectedInHome = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage",
                                  "Library/Containers", "Library/Group Containers", "Library/Mail", "Library/Messages",
                                  "Library/Safari", "Library/Calendars", "Library/Reminders", "Library/Application Support/AddressBook",
                                  "Library/Application Support/FileProvider", "Library/Application Support/CloudDocs",
                                  "Pictures/Photos Library.photoslibrary", "Music/Music", "Movies/TV", ".Trash"]

    /// - Parameters:
    ///   - isFolder: whether the path is a folder (packages such as apps count as files).
    ///   - fullDiskAccess: with it, nothing asks, so every file gives its own icon.
    public static func decide(path: String, home: String, isFolder: Bool, fullDiskAccess: Bool) -> IconSource {
        let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == home { return .system(homeFolders[""]!) }
        if path.hasPrefix(home + "/") {
            let rel = String(path.dropFirst(home.count + 1))
            if let name = homeFolders[rel] { return .system(name) }
        }
        if let name = rootFolders[path] { return .system(name) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count == 2, parts[0] == "Volumes" { return .system("SidebarExternalDisk") }

        let ext = (path as NSString).pathExtension.lowercased()
        if fullDiskAccess { return .file }
        let inProtected = path.hasPrefix("/Volumes/")
            || protectedInHome.contains { path.hasPrefix(home + "/" + $0 + "/") }
        if inProtected { return .type(ext: isFolder ? "" : ext, isFolder: isFolder) }
        return .file
    }
}
