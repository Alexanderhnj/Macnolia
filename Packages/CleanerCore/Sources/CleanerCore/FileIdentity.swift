import Foundation

/// Which file a path pointed to when it was looked at: device and inode, read with `lstat`
/// (links are never followed). Cleaning compares this with the path right before acting, so a
/// folder that was replaced, or swapped for a link, since the scan is left alone.
public struct FileIdentity: Codable, Sendable, Hashable {
    public var device: Int64
    public var inode: UInt64
    public var isDirectory: Bool
    public var isSymlink: Bool

    public init(device: Int64, inode: UInt64, isDirectory: Bool, isSymlink: Bool) {
        self.device = device
        self.inode = inode
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
    }

    /// Reads the identity of a path without following links. Nil when it does not exist.
    public static func of(_ url: URL) -> FileIdentity? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        let type = st.st_mode & S_IFMT
        return FileIdentity(device: Int64(st.st_dev), inode: UInt64(st.st_ino),
                            isDirectory: type == S_IFDIR, isSymlink: type == S_IFLNK)
    }

    /// Same file: same device and inode.
    public func isSameFile(as other: FileIdentity) -> Bool { device == other.device && inode == other.inode }
}
