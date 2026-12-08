import AppKit
import ScanEngine
import SwiftUI
import UniformTypeIdentifiers

/// Real macOS icons for files, folders, apps and disks, as Finder shows them.
///
/// Which icon is decided from the path alone (IconSource): special folders get their own
/// system icon, places where opening a file could make macOS ask for permission get an icon by
/// content type, and everything else gets the file's own Finder icon. Lookups run off the main
/// thread and are cached; nothing here ever asks macOS for permission.
enum FileIcons {
    /// File icons by path; a few thousand at most, dropped first under memory pressure.
    private nonisolated(unsafe) static let files: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 3000
        return c
    }()
    /// System and type icons: few, kept for the session.
    private nonisolated(unsafe) static let shared: NSCache<NSString, NSImage> = NSCache()

    /// Read once: whether opening any file is safe (Full Disk Access).
    static let fullDiskAccess = FullDiskAccess.check() == .granted
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func source(_ path: String, isFolder: Bool?) -> IconSource {
        let folder = isFolder ?? (path as NSString).pathExtension.isEmpty
        return IconSource.decide(path: path, home: home, isFolder: folder, fullDiskAccess: fullDiskAccess)
    }

    static func cached(_ path: String) -> NSImage? { files.object(forKey: path as NSString) }

    /// An icon from the name alone: no file access, safe on the main thread.
    static func placeholder(for path: String, isFolder: Bool? = nil) -> NSImage {
        switch source(path, isFolder: isFolder) {
        case .system(let name): return system(name) ?? typeIcon(ext: "", isFolder: true)
        case .type(let ext, let folder): return typeIcon(ext: ext, isFolder: folder)
        case .file:
            let ext = (path as NSString).pathExtension
            return typeIcon(ext: ext, isFolder: isFolder ?? ext.isEmpty)
        }
    }

    static func load(_ path: String, isFolder: Bool? = nil) async -> NSImage {
        if let hit = cached(path) { return hit }
        switch source(path, isFolder: isFolder) {
        case .system, .type:
            return placeholder(for: path, isFolder: isFolder)
        case .file:
            let image = await Task.detached(priority: .utility) { NSWorkspace.shared.icon(forFile: path) }.value
            files.setObject(image, forKey: path as NSString)
            return image
        }
    }

    static func system(_ name: String) -> NSImage? {
        let key = "sys:\(name)" as NSString
        if let hit = shared.object(forKey: key) { return hit }
        guard let image = NSImage(contentsOfFile: IconSource.coreTypes + name + ".icns") else { return nil }
        shared.setObject(image, forKey: key)
        return image
    }

    static func typeIcon(ext: String, isFolder: Bool) -> NSImage {
        let key = "type:\(isFolder ? "/" : ext.lowercased())" as NSString
        if let hit = shared.object(forKey: key) { return hit }
        let type: UTType = isFolder ? .folder : (UTType(filenameExtension: ext) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        shared.setObject(image, forKey: key)
        return image
    }
}

/// A file's or folder's macOS icon, loaded in the background.
struct FileIcon: View {
    let path: String
    var size: CGFloat
    var isFolder: Bool?
    @State private var image: NSImage?

    init(path: String, size: CGFloat, isFolder: Bool? = nil) {
        self.path = path
        self.size = size
        self.isFolder = isFolder
    }

    var body: some View {
        Image(nsImage: image ?? FileIcons.cached(path) ?? FileIcons.placeholder(for: path, isFolder: isFolder))
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .task(id: path) { image = await FileIcons.load(path, isFolder: isFolder) }
            .accessibilityHidden(true)
    }
}
