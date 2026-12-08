import CoreServices
import Foundation
import SafetyGuard

/// Old & Large Files: the user's own big files, for the user to decide about.
///
/// Kept apart from Smart Scan on purpose. Nothing here becomes a cleaning item, nothing is
/// ever preselected or called junk, and nothing feeds a Smart Scan total or selection.
public enum PersonalKind: String, Sendable, CaseIterable, Hashable {
    case video, archive, diskImage, installer, app, document, other

    public var title: String {
        switch self {
        case .video: "Videos"
        case .archive: "Archives"
        case .diskImage: "Disk images"
        case .installer: "Installers"
        case .app: "Apps"
        case .document: "Documents"
        case .other: "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .video: "film"
        case .archive: "archivebox"
        case .diskImage: "externaldrive"
        case .installer: "shippingbox"
        case .app: "app.dashed"
        case .document: "doc.richtext"
        case .other: "doc"
        }
    }

    init(_ kind: NodeKind) {
        switch kind {
        case .video: self = .video
        case .archive: self = .archive
        case .diskImage: self = .diskImage
        case .installer: self = .installer
        case .app: self = .app
        case .document: self = .document
        default: self = .other
        }
    }
}

public struct PersonalFile: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var size: Int64
    public var kind: PersonalKind
    public var modified: Date?
    /// When the file was last opened. From Spotlight when it knows, otherwise the file's access time.
    public var lastOpened: Date?
    public var lastOpenedFromSpotlight: Bool
    /// The top folder in the home folder: Downloads, Documents, Movies, and so on.
    public var location: String

    public var url: URL { URL(fileURLWithPath: path) }

    /// .dmg, .pkg or .xip in Downloads that has not been touched for 30 days. Still the user's call.
    public func isInstallerLeftover(now: Date = Date()) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard location == "Downloads", ["dmg", "pkg", "mpkg", "xip"].contains(ext) else { return false }
        let last = max(lastOpened ?? .distantPast, modified ?? .distantPast)
        return now.timeIntervalSince(last) > 30 * 86_400
    }
}

/// A photo, music or video library: shown as one row so its insides are never listed.
public struct LibraryRow: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var size: Int64
    public var title: String
}

public struct PersonalFilesResult: Sendable {
    public var files: [PersonalFile]
    public var libraries: [LibraryRow]
    /// Large files left out because SafetyGuard treats them as credentials or app data.
    public var protectedSkipped: Int

    public static let empty = PersonalFilesResult(files: [], libraries: [], protectedSkipped: 0)
}

public enum PersonalFiles {
    /// Smallest size collected; the screen's threshold can go down to this.
    public static let floor: Int64 = 10_000_000

    /// The user's own files of at least `minimumSize` in a home-folder index.
    ///
    /// Left out: everything in ~/Library and in hidden folders, files inside apps, packages and
    /// libraries (libraries become one informational row), system areas, and anything
    /// SafetyGuard treats as a credential, database or app data.
    public static func collect(from tree: DiskTree, home: URL, minimumSize: Int64 = floor,
                               lastOpened: (String) -> Date? = PersonalFiles.spotlightLastUsed) -> PersonalFilesResult {
        let candidates = tree.personalCandidates(minimumSize: minimumSize)
        let homePath = tree.rootPath
        var files: [PersonalFile] = []
        var libraries: [LibraryRow] = []
        var protected = 0
        for c in candidates {
            let rel = c.path.dropFirst(homePath.count).split(separator: "/")
            let location = rel.first.map(String.init) ?? ""
            let ext = (c.node.name as NSString).pathExtension.lowercased()
            if NodeKind.libraryExtensions.contains(ext) {
                libraries.append(LibraryRow(path: c.path, name: c.node.name, size: c.node.size, title: libraryTitle(ext)))
                continue
            }
            let url = URL(fileURLWithPath: c.path)
            if SafetyGuard.sensitiveContent(for: url) != nil
                || SafetyGuard.protection(for: url, home: home).map({ !allowsListing($0) }) == true {
                protected += 1
                continue
            }
            let spotlight = lastOpened(c.path)
            let accessed = c.node.accessed.map { max($0, c.node.modified ?? $0) }
            files.append(PersonalFile(path: c.path, name: c.node.name, size: c.node.size,
                                      kind: personalKind(c.node, ext: ext), modified: c.node.modified,
                                      lastOpened: spotlight ?? accessed, lastOpenedFromSpotlight: spotlight != nil,
                                      location: location))
        }
        files.sort { $0.size > $1.size }
        libraries.sort { $0.size > $1.size }
        return PersonalFilesResult(files: files, libraries: libraries, protectedSkipped: protected)
    }

    /// Personal folders (Documents, Downloads and the rest) are listed; that is the point of
    /// the screen. Credentials, databases, app data and system areas never are.
    static func allowsListing(_ reason: ProtectionReason) -> Bool {
        switch reason.kind {
        case .personalLocation:
            let userTrees = ["~/Documents", "~/Desktop", "~/Pictures", "~/Movies", "~/Music", "~/Downloads",
                             "~/Public", "~/Sites"]
            return userTrees.contains(reason.matched)
        case .userLibrary:
            // Pages, Numbers, Sketch and similar documents are the user's own files.
            let ext = (reason.matched as NSString).pathExtension.lowercased()
            return !NodeKind.libraryExtensions.contains(ext)
        default:
            return false
        }
    }

    static func personalKind(_ node: DiskNode, ext: String) -> PersonalKind {
        if ["pages", "key", "numbers", "rtfd", "sketch", "fig", "logicx", "band"].contains(ext) { return .document }
        return PersonalKind(node.kind)
    }

    static func libraryTitle(_ ext: String) -> String {
        switch ext {
        case "photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary": "Photos library"
        case "musiclibrary": "Music library"
        case "tvlibrary": "TV library"
        case "imovielibrary": "iMovie library"
        case "fcpbundle": "Final Cut Pro library"
        case "lrlibrary": "Lightroom library"
        default: "Library"
        }
    }

    /// Spotlight's "last opened" date for a file. Reads metadata only, never the file.
    public static let spotlightLastUsed: @Sendable (String) -> Date? = { path in
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}

// MARK: - Filters

public struct PersonalFilter: Sendable, Equatable {
    public enum Age: String, Sendable, CaseIterable {
        case any, sixMonths, oneYear, twoYears
        public var title: String {
            switch self {
            case .any: "Any time"
            case .sixMonths: "Not opened in 6 months"
            case .oneYear: "Not opened in a year"
            case .twoYears: "Not opened in 2 years"
            }
        }
        var days: Double? {
            switch self {
            case .any: nil
            case .sixMonths: 182
            case .oneYear: 365
            case .twoYears: 730
            }
        }
    }

    public enum SizeBand: String, Sendable, CaseIterable {
        case any, upTo1GB, oneTo5GB, over5GB
        public var title: String {
            switch self {
            case .any: "Any size"
            case .upTo1GB: "Under 1 GB"
            case .oneTo5GB: "1 to 5 GB"
            case .over5GB: "Over 5 GB"
            }
        }
        func contains(_ bytes: Int64) -> Bool {
            switch self {
            case .any: true
            case .upTo1GB: bytes < 1_000_000_000
            case .oneTo5GB: bytes >= 1_000_000_000 && bytes < 5_000_000_000
            case .over5GB: bytes >= 5_000_000_000
            }
        }
    }

    public enum Sort: String, Sendable, CaseIterable {
        case size, lastOpened
    }

    public var minimumSize: Int64 = 100_000_000
    public var band: SizeBand = .any
    public var age: Age = .any
    public var kinds: Set<PersonalKind> = []
    public var location: String?
    public var installerLeftoversOnly = false
    public var sort: Sort = .size

    public init() {}

    /// The saved filter for installers left in Downloads: .dmg, .pkg and .xip older than 30 days.
    public static var installerLeftovers: PersonalFilter {
        var f = PersonalFilter()
        f.minimumSize = PersonalFiles.floor
        f.installerLeftoversOnly = true
        return f
    }

    public func apply(_ files: [PersonalFile], now: Date = Date()) -> [PersonalFile] {
        let out = files.filter { f in
            guard f.size >= minimumSize, band.contains(f.size) else { return false }
            if !kinds.isEmpty, !kinds.contains(f.kind) { return false }
            if let location, f.location != location { return false }
            if installerLeftoversOnly, !f.isInstallerLeftover(now: now) { return false }
            if let days = age.days {
                // A file changed recently was used recently, whatever Spotlight says.
                let last = max(f.lastOpened ?? .distantPast, f.modified ?? .distantPast)
                if now.timeIntervalSince(last) < days * 86_400 { return false }
            }
            return true
        }
        switch sort {
        case .size: return out.sorted { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path }
        case .lastOpened:
            return out.sorted {
                let a = $0.lastOpened ?? $0.modified ?? .distantPast
                let b = $1.lastOpened ?? $1.modified ?? .distantPast
                return a != b ? a < b : $0.path < $1.path
            }
        }
    }

    /// Files grouped by kind, largest group first.
    public static func groupedByKind(_ files: [PersonalFile]) -> [(kind: PersonalKind, files: [PersonalFile], total: Int64)] {
        Dictionary(grouping: files, by: \.kind)
            .map { (kind: $0.key, files: $0.value, total: $0.value.reduce(0) { $0 + $1.size }) }
            .sorted { $0.total > $1.total }
    }
}

// MARK: - Tree walk

extension DiskTree {
    struct Candidate {
        var node: DiskNode
        var path: String
    }

    /// Nodes that could be personal files: big files, apps and disk-image packages, and libraries,
    /// outside ~/Library, hidden folders and other packages. Parents always come before their
    /// children in the arrays, so one pass decides each node from its parent.
    func personalCandidates(minimumSize: Int64) -> [Candidate] {
        storage.withLock { s in
            var blocked = [Bool](repeating: false, count: s.count)
            var out: [Candidate] = []
            for i in 1..<max(1, s.count) {
                let p = Int(s.parent[i])
                let name = s.names[i]
                let flags = NodeFlags(rawValue: s.flags[i])
                if blocked[p] { blocked[i] = true; continue }
                if name.hasPrefix(".") || (p == 0 && name == "Library") { blocked[i] = true; continue }
                let kind = NodeKind(rawValue: s.kind[i]) ?? .other
                if flags.contains(.package) {
                    // The package is one row at most; its insides never are.
                    blocked[i] = true
                    let ext = (name as NSString).pathExtension.lowercased()
                    let listable = kind == .app || kind == .diskImage || NodeKind.libraryExtensions.contains(ext)
                        || ["pages", "key", "numbers", "rtfd", "logicx", "band"].contains(ext)
                    if listable, s.size[i] >= minimumSize {
                        out.append(Candidate(node: DiskTree.copy(s, Int32(i)), path: DiskTree.path(s, Int32(i))))
                    }
                    continue
                }
                if flags.contains(.directory) || kind == .smallFiles { continue }
                // Cloud-only files take no space here, so they are never listed.
                if s.size[i] >= minimumSize, !flags.contains(.cloudOnly) {
                    out.append(Candidate(node: DiskTree.copy(s, Int32(i)), path: DiskTree.path(s, Int32(i))))
                }
            }
            return out
        }
    }
}
