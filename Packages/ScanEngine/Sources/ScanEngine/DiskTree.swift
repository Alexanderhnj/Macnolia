import Foundation
import Synchronization

/// What a node in the disk map stands for.
public enum NodeKind: UInt8, Sendable, CaseIterable {
    case folder, package, smallFiles, mount, cloudFolder
    case video, audio, image, archive, diskImage, installer, app, document, other

    public var isFile: Bool { rawValue >= NodeKind.video.rawValue }

    /// Classifies a file or package by its extension.
    public static func classify(name: String, isDirectory: Bool) -> NodeKind {
        let ext = (name as NSString).pathExtension.lowercased()
        if isDirectory {
            if ext == "app" { return .app }
            if ext == "sparsebundle" { return .diskImage }
            return packageExtensions.contains(ext) ? .package : .folder
        }
        switch ext {
        case "mov", "mp4", "m4v", "mkv", "avi", "webm", "mts", "braw", "prores": return .video
        case "mp3", "m4a", "wav", "aiff", "aif", "flac", "caf", "logicx": return .audio
        case "jpg", "jpeg", "png", "heic", "tif", "tiff", "raw", "dng", "cr3", "nef", "arw", "psd", "gif": return .image
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "lz4": return .archive
        case "dmg", "iso", "img", "sparseimage", "vmdk", "qcow2", "vdi", "ipsw": return .diskImage
        case "pkg", "mpkg", "xip": return .installer
        case "pdf", "doc", "docx", "pages", "key", "numbers", "xls", "xlsx", "ppt", "pptx", "txt", "md", "rtf",
             "sketch", "fig", "csv", "epub": return .document
        default: return .other
        }
    }

    /// Folders macOS shows as one item. Their insides are measured but never listed as loose files.
    public static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "appex", "kext", "photoslibrary", "musiclibrary", "tvlibrary",
        "imovielibrary", "fcpbundle", "logicx", "xcarchive", "xcodeproj", "xcworkspace", "playground", "pages",
        "key", "numbers", "rtfd", "band", "sparsebundle", "photolibrary", "aplibrary", "migratedphotolibrary",
        "lrdata", "lrlibrary", "dvdmedia", "icon", "xcassets", "docarchive", "mlmodelc", "xcresult",
    ]

    /// Libraries that hold the user's media; shown as one informational row in Old & Large Files.
    public static let libraryExtensions: Set<String> = [
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "photolibrary",
        "aplibrary", "migratedphotolibrary", "lrlibrary",
    ]
}

public struct NodeFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// The file's data is only in iCloud. It takes no space here and was never downloaded.
    public static let cloudOnly = NodeFlags(rawValue: 1 << 0)
    /// The folder could not be listed (permissions or Full Disk Access).
    public static let unreadable = NodeFlags(rawValue: 1 << 1)
    /// Another volume is mounted here; it was not entered.
    public static let mountPoint = NodeFlags(rawValue: 1 << 2)
    /// The folder has been listed (its size is complete once all its subfolders are too).
    public static let listed = NodeFlags(rawValue: 1 << 3)
    /// A package or library: shown as one item.
    public static let package = NodeFlags(rawValue: 1 << 4)
    /// Holds cloud-only files somewhere inside.
    public static let hasCloud = NodeFlags(rawValue: 1 << 5)
    /// A folder (including packages, mounts and cloud-only folders).
    public static let directory = NodeFlags(rawValue: 1 << 6)
}

/// A read-only copy of one node, for the UI and tests.
public struct DiskNode: Sendable, Hashable, Identifiable {
    public var id: Int32
    public var name: String
    public var size: Int64
    public var fileCount: Int32
    public var modified: Date?
    public var accessed: Date?
    public var kind: NodeKind
    public var flags: NodeFlags
    public var parent: Int32
    public var hasChildren: Bool

    public var isFolderLike: Bool { flags.contains(.directory) }
    /// A folder that was entered and can be opened in the map.
    public var canOpen: Bool { flags.contains(.directory) && !flags.contains(.mountPoint) && !flags.contains(.cloudOnly) }
}

/// The disk map: a compact tree kept as parallel arrays (about 60 to 90 bytes a node),
/// growing while the indexer runs. Tiny files are folded into one "small files" node
/// per folder. All access goes through a lock; readers copy what they need.
public final class DiskTree: Sendable {
    public static let none: Int32 = -1

    struct Storage: ~Copyable {
        var names = NameStore()
        var parent: [Int32] = []
        var firstChild: [Int32] = []
        var nextSibling: [Int32] = []
        var size: [Int64] = []
        var files: [Int32] = []
        var modified: [UInt32] = []
        var accessed: [UInt32] = []
        var kind: [UInt8] = []
        var flags: [UInt8] = []
        var unreadable: [Int32] = []
        var cloudOnlyFiles = 0
        var mounts: [Int32] = []

        var count: Int { names.count }

        mutating func append(name: String, parent p: Int32, kind k: NodeKind, flags f: NodeFlags,
                             size s: Int64, files n: Int32, modified m: UInt32, accessed a: UInt32) -> Int32 {
            let index = Int32(names.count)
            names.append(name)
            parent.append(p)
            firstChild.append(DiskTree.none)
            size.append(s)
            files.append(n)
            modified.append(m)
            accessed.append(a)
            kind.append(k.rawValue)
            flags.append(f.rawValue)
            if p >= 0 {
                nextSibling.append(firstChild[Int(p)])
                firstChild[Int(p)] = index
            } else {
                nextSibling.append(DiskTree.none)
            }
            return index
        }

        /// Adds bytes and file counts to a node and every folder above it.
        mutating func propagate(from node: Int32, bytes: Int64, files n: Int32) {
            var i = node
            while i >= 0 {
                size[Int(i)] &+= bytes
                files[Int(i)] &+= n
                i = parent[Int(i)]
            }
        }
    }

    let storage: Mutex<Storage>
    public let rootPath: String

    public init(rootPath: String) {
        self.rootPath = rootPath
        var s = Storage()
        _ = s.append(name: rootPath, parent: DiskTree.none, kind: .folder, flags: .directory, size: 0, files: 0, modified: 0, accessed: 0)
        storage = Mutex(s)
    }

    public var count: Int { storage.withLock { $0.count } }
    public var totalSize: Int64 { storage.withLock { $0.size[0] } }
    public var totalFiles: Int { storage.withLock { Int($0.files[0]) } }
    public var cloudOnlyFiles: Int { storage.withLock { $0.cloudOnlyFiles } }

    public func node(_ i: Int32) -> DiskNode? {
        storage.withLock { s in
            guard i >= 0, Int(i) < s.count else { return nil }
            return Self.copy(s, i)
        }
    }

    static func copy(_ s: borrowing Storage, _ i: Int32) -> DiskNode {
        let n = Int(i)
        func date(_ t: UInt32) -> Date? { t == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(t)) }
        return DiskNode(id: i, name: s.names[n], size: s.size[n], fileCount: s.files[n], modified: date(s.modified[n]),
                        accessed: date(s.accessed[n]), kind: NodeKind(rawValue: s.kind[n]) ?? .other,
                        flags: NodeFlags(rawValue: s.flags[n]), parent: s.parent[n], hasChildren: s.firstChild[n] >= 0)
    }

    /// Children of a node, largest first.
    public func children(of i: Int32) -> [DiskNode] {
        storage.withLock { s in
            var out: [DiskNode] = []
            var c = s.firstChild[Int(i)]
            while c >= 0 {
                out.append(Self.copy(s, c))
                c = s.nextSibling[Int(c)]
            }
            return out.sorted { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
        }
    }

    /// Ancestors from the root down to the node itself.
    public func lineage(of i: Int32) -> [DiskNode] {
        storage.withLock { s in
            var chain: [DiskNode] = []
            var c = i
            while c >= 0 {
                chain.append(Self.copy(s, c))
                c = s.parent[Int(c)]
            }
            return chain.reversed()
        }
    }

    public func path(of i: Int32) -> String {
        storage.withLock { s in Self.path(s, i) }
    }

    static func path(_ s: borrowing Storage, _ i: Int32) -> String {
        var parts: [String] = []
        var c = i
        while c > 0 {
            parts.append(s.names[Int(c)])
            c = s.parent[Int(c)]
        }
        let root = s.names[0]
        guard !parts.isEmpty else { return root }
        return (root == "/" ? "" : root) + "/" + parts.reversed().joined(separator: "/")
    }

    public var unreadablePaths: [String] { storage.withLock { s in s.unreadable.map { Self.path(s, $0) } } }
    public var mountPaths: [String] { storage.withLock { s in s.mounts.map { Self.path(s, $0) } } }

    /// Finds the node for a path inside the tree, if it was indexed.
    public func find(path: String) -> Int32? {
        guard path == rootPath || path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else { return nil }
        let rest = path.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1).split(separator: "/").map(String.init)
        return storage.withLock { s in
            var current: Int32 = 0
            for part in rest {
                var c = s.firstChild[Int(current)]
                var found: Int32 = DiskTree.none
                while c >= 0 {
                    if s.names.equals(Int(c), part) { found = c; break }
                    c = s.nextSibling[Int(c)]
                }
                guard found >= 0 else { return nil }
                current = found
            }
            return current
        }
    }

    /// Visits every node (read-only, under the lock). Keep the body cheap.
    public func forEach(_ body: (DiskNode, String) -> Void) {
        storage.withLock { s in
            for i in 0..<s.count { body(Self.copy(s, Int32(i)), "") }
        }
    }

    /// Bytes the arrays use, roughly (strings counted by their UTF-8 length when stored out of line).
    public var approximateBytes: Int {
        storage.withLock { s in
            let fixed = s.count * (4 * 3 + 8 + 4 + 4 + 4 + 1 + 1 + 4)
            var heap = 0
            heap += s.names.byteCount
            return fixed + heap
        }
    }
}

// MARK: - Writing (used by the indexer)

extension DiskTree {
    struct Entry {
        var name: String
        var kind: NodeKind
        var flags: NodeFlags
        var size: Int64
        var files: Int32
        var modified: UInt32
        var accessed: UInt32
        /// A subfolder the indexer will list next.
        var enter: Bool
    }

    /// Adds one folder's listing: subfolders (sized later), large files, and one node for the small ones.
    /// Returns the indexes of the entries marked `enter`, in the order given.
    func add(listingOf dir: Int32, entries: [Entry], directBytes: Int64, directFiles: Int32,
             cloudOnly: Int, unreadable: Bool) -> [Int32] {
        storage.withLock { s in
            var created: [Int32] = []
            for e in entries {
                let i = s.append(name: e.name, parent: dir, kind: e.kind, flags: e.flags, size: e.size, files: e.files,
                                 modified: e.modified, accessed: e.accessed)
                if e.enter { created.append(i) }
                if e.flags.contains(.mountPoint) { s.mounts.append(i) }
            }
            s.propagate(from: dir, bytes: directBytes, files: directFiles)
            var f = NodeFlags(rawValue: s.flags[Int(dir)])
            f.insert(.listed)
            if unreadable {
                f.insert(.unreadable)
                s.unreadable.append(dir)
            }
            if cloudOnly > 0 {
                s.cloudOnlyFiles += cloudOnly
                var c = dir
                while c >= 0 {
                    s.flags[Int(c)] |= NodeFlags.hasCloud.rawValue
                    c = s.parent[Int(c)]
                }
                f.insert(.hasCloud)
            }
            s.flags[Int(dir)] = f.rawValue
            return created
        }
    }

    /// For tests and synthetic trees: adds a node and counts its size upward.
    @discardableResult
    public func addSynthetic(name: String, parent: Int32, kind: NodeKind, size: Int64 = 0, files: Int32 = 0,
                             flags: NodeFlags = []) -> Int32 {
        storage.withLock { s in
            let f = kind.isFile || kind == .smallFiles ? flags : flags.union(.directory)
            let i = s.append(name: name, parent: parent, kind: kind, flags: f, size: 0, files: 0, modified: 0, accessed: 0)
            if size > 0 || files > 0 { s.propagate(from: i, bytes: size, files: files) }
            return i
        }
    }
}

/// Node names packed into one UTF-8 buffer (about 4 bytes of overhead a name instead of a
/// String's 16 plus a heap block for anything longer than 15 bytes).
struct NameStore {
    private var bytes: [UInt8] = []
    private var ends: [UInt32] = []

    var count: Int { ends.count }
    var byteCount: Int { bytes.count }

    mutating func append(_ name: String) {
        bytes.append(contentsOf: name.utf8)
        ends.append(UInt32(bytes.count))
    }

    subscript(i: Int) -> String {
        let start = i == 0 ? 0 : Int(ends[i - 1])
        let end = Int(ends[i])
        return bytes.withUnsafeBufferPointer { String(decoding: UnsafeBufferPointer(rebasing: $0[start..<end]), as: UTF8.self) }
    }

    /// Compares a stored name with `other` without making a String.
    func equals(_ i: Int, _ other: String) -> Bool {
        let start = i == 0 ? 0 : Int(ends[i - 1])
        let end = Int(ends[i])
        var o = other.utf8.makeIterator()
        for k in start..<end { guard o.next() == bytes[k] else { return false } }
        return o.next() == nil
    }
}
