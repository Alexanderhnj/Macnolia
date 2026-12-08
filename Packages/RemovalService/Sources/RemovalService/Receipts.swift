import CleanerCore
import Foundation

/// A record of one clean: what was asked, what happened to each path and where it went (the
/// Trash, or removed for good).
/// Written before the first move and after every item, so even a crash leaves an accurate record.
/// Holds paths only, never file contents.
public struct Receipt: Codable, Sendable, Identifiable, Hashable {
    public struct Entry: Codable, Sendable, Hashable {
        public enum Outcome: String, Codable, Sendable {
            case planned, trashed, alreadyGone, skipped, failed, putBack
            /// Removed for good: a Safe item, or something this app had moved to the Trash.
            case deleted
        }

        public var itemID: String
        public var title: String
        public var ruleID: String
        public var path: String
        public var identity: FileIdentity?
        public var bytes: Int64
        public var outcome: Outcome
        /// Where it is in the Trash now, for Put Back.
        public var trashPath: String?
        /// Why it was skipped or failed.
        public var note: String?
        public var at: Date
    }

    public var id: String
    public var stage: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var entries: [Entry]

    public var trashedBytes: Int64 { entries.filter { $0.outcome == .trashed }.map(\.bytes).reduce(0, +) }
    public var deletedBytes: Int64 { entries.filter { $0.outcome == .deleted }.map(\.bytes).reduce(0, +) }
    public var deletedCount: Int { entries.filter { $0.outcome == .deleted }.count }
    public var trashedCount: Int { entries.filter { $0.outcome == .trashed }.count }
    public var canPutBack: Bool { entries.contains { $0.outcome == .trashed && $0.trashPath != nil } }

    /// Written on every entry removed for good during a clean.
    public static let deletedNote = "Deleted right away. It cannot be put back."
}

/// Keeps receipts as JSON files in one folder. The folder is on the never-touch list.
public struct ReceiptStore: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// ~/Library/Application Support/Macnolia/Receipts
    public static func standard(home: URL) -> ReceiptStore {
        ReceiptStore(folder: home.appendingPathComponent("Library/Application Support/Macnolia/Receipts", isDirectory: true))
    }

    public func url(for receipt: Receipt) -> URL { folder.appendingPathComponent(receipt.id + ".json") }

    public func save(_ receipt: Receipt) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: url(for: receipt), options: .atomic)
    }

    /// Newest first.
    public func all() -> [Receipt] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Receipt.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public static func newID(_ date: Date = .now) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HHmmss"
        return f.string(from: date) + "-" + UUID().uuidString.prefix(6).lowercased()
    }
}
