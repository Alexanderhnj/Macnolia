import Foundation

/// Clears out the user's own Trash, on request and after a confirmation that lists what is in
/// it. It deletes through the same `Trasher` as "Free now", one top-level entry at a time, and
/// only entries that were listed when the person confirmed: something trashed a second later
/// stays. This file holds no removal call of its own.
public struct TrashEmptier: Sendable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public var url: URL
        public var bytes: Int64
        public init(url: URL, bytes: Int64) { self.url = url; self.bytes = bytes }
        public var id: String { url.path }
        public var name: String { url.lastPathComponent }
    }

    public struct Listing: Sendable, Equatable {
        public var entries: [Entry]
        /// False when macOS did not let the app look inside (Full Disk Access is off).
        public var readable: Bool
        public init(entries: [Entry], readable: Bool) { self.entries = entries; self.readable = readable }
        public var bytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }
    }

    public struct Outcome: Sendable, Equatable {
        public var removed: [Entry] = []
        public var failed: [String] = []
        public var bytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }
    }

    public let folder: URL
    let trasher: any Trasher

    /// `folder` is the Trash itself (`~/.Trash`); the trasher must agree that it holds it.
    public init(folder: URL, trasher: any Trasher) {
        self.folder = folder.standardizedFileURL
        self.trasher = trasher
    }

    public static func system(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> TrashEmptier {
        TrashEmptier(folder: home.appendingPathComponent(".Trash"), trasher: SystemTrash())
    }

    /// What is in the Trash now, with sizes. Nothing is changed.
    public func list(shouldStop: () -> Bool = { false }) -> Listing {
        let fm = FileManager.default
        guard !isLink(folder) else { return Listing(entries: [], readable: false) }
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else {
            return Listing(entries: [], readable: !fm.fileExists(atPath: folder.path))
        }
        var entries: [Entry] = []
        for name in names.sorted() where name != ".DS_Store" {
            if shouldStop() { break }
            let url = folder.appendingPathComponent(name)
            entries.append(Entry(url: url, bytes: Self.size(of: url)))
        }
        return Listing(entries: entries, readable: true)
    }

    /// Deletes the listed entries for good. Each one is checked again right before it goes: it
    /// must still sit directly in the Trash folder, and the Trash must not have become a link.
    public func empty(_ entries: [Entry], shouldStop: () -> Bool = { false }) -> Outcome {
        var outcome = Outcome()
        for entry in entries {
            if shouldStop() { break }
            let url = entry.url
            guard !isLink(folder),
                  url.deletingLastPathComponent().standardizedFileURL.path == folder.path,
                  !url.lastPathComponent.isEmpty, url.lastPathComponent != ".", url.lastPathComponent != "..",
                  trasher.holds(url) else {
                outcome.failed.append("\(entry.name): not in the Trash any more")
                continue
            }
            guard (try? url.checkResourceIsReachable()) == true || isLink(url) else { continue }  // already gone
            do {
                try trasher.deletePermanently(url)
                outcome.removed.append(entry)
            } catch {
                outcome.failed.append("\(entry.name): \(error.localizedDescription)")
            }
        }
        return outcome
    }

    private func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    /// Space on disk, never following links out of the Trash.
    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isSymbolicLink == true || values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? 0)
        }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [])
        while let child = walker?.nextObject() as? URL {
            total += Int64((try? child.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
