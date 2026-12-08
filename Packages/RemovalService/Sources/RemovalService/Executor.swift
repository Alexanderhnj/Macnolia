import Foundation

/// Moves things to the Trash and back, and removes for good what a plan marks as
/// permanent: Safe items, which rebuild themselves, items the person chose to delete right away,
/// and items this app moved to the Trash itself when the person asks to free that space now.
/// Every removal in the app goes through a `Trasher`, and this file is the only one in the project
/// allowed to call file-moving APIs (the no-removal test enforces it). Nothing here decides what
/// to remove: `RemovalService` checks every path first and only then calls in. A clean never
/// empties the Trash; `TrashEmptier` does that on request, through the same `Trasher`.
public protocol Trasher: Sendable {
    /// Moves one path to the Trash and returns where it went.
    func moveToTrash(_ url: URL) throws -> URL?
    /// Moves a trashed path back to where it was. The caller has checked that place is free.
    func moveBack(from trashed: URL, to original: URL) throws
    /// Removes one path for good. The caller has checked it is still the file the plan named.
    func deletePermanently(_ url: URL) throws
    /// Whether a path sits inside this Trash, so "free it now" never reaches anywhere else.
    func holds(_ url: URL) -> Bool
}

/// Raised by a Trasher that does not remove for good.
public struct PermanentRemovalUnavailable: Error, CustomStringConvertible {
    public var description: String { "This Trash does not remove things for good" }
}

extension Trasher {
    public func deletePermanently(_ url: URL) throws { throw PermanentRemovalUnavailable() }
    public func holds(_ url: URL) -> Bool { false }
}

/// The system Trash, through Finder's own rules (`trashItem`): items keep their names and can be
/// put back from Finder too.
public struct SystemTrash: Trasher {
    public init() {}

    public func moveToTrash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public func moveBack(from trashed: URL, to original: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: original)
    }

    public func deletePermanently(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    /// The home folder's Trash, or a volume's `.Trashes` folder.
    public func holds(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").standardizedFileURL.path
        return path.hasPrefix(home + "/") || (path.hasPrefix("/Volumes/") && path.contains("/.Trashes/"))
    }
}

// MARK: App updates

/// Swaps an app for a checked newer copy (from ScanEngine's SparkleStager): the installed app
/// goes to the Trash, the new copy moves into its place. Nothing is deleted, so Put Back can
/// restore the old version. Only whole .app bundles, never anything inside one.
public enum AppSwap {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var description: String
    }

    /// Returns where the old copy went in the Trash.
    @discardableResult
    public static func install(_ staged: URL, replacing installed: URL, trasher: Trasher = SystemTrash()) throws -> URL {
        let staged = staged.standardizedFileURL, installed = installed.standardizedFileURL
        guard staged.pathExtension == "app", installed.pathExtension == "app" else {
            throw Failure(description: "Only whole apps are swapped.")
        }
        guard !staged.path.hasPrefix(installed.path + "/"), staged != installed else {
            throw Failure(description: "The new copy is inside the old one.")
        }
        guard FileManager.default.fileExists(atPath: staged.path) else { throw Failure(description: "The new copy is gone.") }
        let trashed: URL
        do {
            guard let t = try trasher.moveToTrash(installed) else { throw Failure(description: "The old copy could not go to the Trash.") }
            trashed = t
        } catch let f as Failure { throw f } catch {
            throw Failure(description: "macOS did not let Macnolia move the old copy to the Trash (\(error.localizedDescription)).")
        }
        do {
            try FileManager.default.moveItem(at: staged, to: installed)
        } catch {
            try? trasher.moveBack(from: trashed, to: installed)
            throw Failure(description: "The new copy could not be put in place, so the old one was put back.")
        }
        return trashed
    }

    /// Undoes `install`: the new copy goes to the Trash and the old one comes back.
    public static func putBack(trashedOld: URL, installed: URL, trasher: Trasher = SystemTrash()) throws {
        guard trashedOld.pathExtension == "app", installed.pathExtension == "app" else {
            throw Failure(description: "Only whole apps are put back.")
        }
        guard FileManager.default.fileExists(atPath: trashedOld.path) else {
            throw Failure(description: "The old copy is no longer in the Trash.")
        }
        if FileManager.default.fileExists(atPath: installed.path) {
            guard (try trasher.moveToTrash(installed)) != nil else { throw Failure(description: "The new copy could not go to the Trash.") }
        }
        try trasher.moveBack(from: trashedOld, to: installed)
    }
}

/// A Trash stand-in: a plain folder. For Debug fixture runs and tests, so test apps never land
/// in the person's own Trash.
public struct FolderTrash: Trasher {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    public func moveToTrash(_ url: URL) throws -> URL? {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(UUID().uuidString.prefix(8) + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }

    public func moveBack(from trashed: URL, to original: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: original)
    }

    public func deletePermanently(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    public func holds(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }
}
