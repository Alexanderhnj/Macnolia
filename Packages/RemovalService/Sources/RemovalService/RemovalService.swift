import CleanerCore
import Foundation
import SafetyGuard

/// Runs a confirmed plan: checks every path again, then removes Safe items for good and moves
/// the rest to the Trash, writes a receipt, and reports item by item. Synchronous; run it off
/// the main thread.
public enum RemovalService {
    public enum ItemOutcome: Sendable, Equatable {
        /// All of it went to the Trash.
        case trashed(bytes: Int64)
        /// All of it was removed for good (Safe items only).
        case deleted(bytes: Int64)
        /// Some paths went, some were left (with the first reason).
        case partly(bytes: Int64, reason: String)
        case alreadyGone
        case skipped(String)
        case failed(String)

        public var bytes: Int64 {
            switch self {
            case .trashed(let b), .deleted(let b), .partly(let b, _): b
            default: 0
            }
        }
    }

    public struct ItemResult: Sendable, Equatable, Identifiable {
        public var item: PlannedItem
        public var outcome: ItemOutcome
        public var id: String { item.id }

        public init(item: PlannedItem, outcome: ItemOutcome) {
            self.item = item
            self.outcome = outcome
        }
    }

    public enum Event: Sendable {
        case started(index: Int, of: Int, title: String)
        case finished(ItemResult)
    }

    public struct RunResult: Sendable {
        public var receipt: Receipt
        public var results: [ItemResult]
        /// Why the run stopped before the end, if it did.
        public var stoppedEarly: String?
        public var bytesMoved: Int64 { results.map(\.outcome.bytes).reduce(0, +) }
        /// Of that, what was removed for good rather than moved to the Trash.
        public var bytesDeleted: Int64 { receipt.deletedBytes }
    }

    /// Three never-touch refusals in a row mean the plan no longer matches the disk.
    static let guardRefusalLimit = 3

    public static func run(_ plan: RemovalPlan, checker: any PathChecker, trasher: any Trasher, receipts: ReceiptStore?,
                           shouldStop: @Sendable () -> Bool = { false },
                           onEvent: @Sendable (Event) -> Void = { _ in }) -> RunResult {
        var receipt = Receipt(id: ReceiptStore.newID(), stage: plan.stage, startedAt: .now, entries: plan.items.flatMap { item in
            item.members.map {
                Receipt.Entry(itemID: item.id, title: item.title, ruleID: item.ruleID, path: $0.url.path, identity: $0.identity,
                              bytes: 0, outcome: .planned, trashPath: nil, note: nil, at: .now)
            }
        })
        try? receipts?.save(receipt)

        var results: [ItemResult] = []
        var stopped: String?
        var refusalsInARow = 0

        // Simulators come last in a plan and are run by the app through simctl.
        for (index, item) in plan.items.enumerated() where !item.viaSimctl {
            if shouldStop() { stopped = "Stopped"; break }
            onEvent(.started(index: index, of: plan.items.count, title: item.title))

            // Check every path of the item first, then the size of the whole, then move.
            var passed: [(member: PlannedMember, bytes: Int64, keep: [String], names: [String])] = []
            var firstSkip: String?
            var gone = 0
            var guardHit = false
            for member in item.members {
                switch checker.check(member, of: item) {
                case .ok(let bytes): passed.append((member, bytes, [], []))
                case .okKeeping(let bytes, let keep, let names): passed.append((member, bytes, keep, names))
                case .alreadyGone:
                    gone += 1
                    update(&receipt, item, member.url, .alreadyGone)
                case .skip(let reason, let isGuard):
                    guardHit = guardHit || isGuard
                    firstSkip = firstSkip ?? reason
                    update(&receipt, item, member.url, .skipped, note: reason)
                }
            }
            refusalsInARow = guardHit ? refusalsInARow + 1 : 0

            var outcome: ItemOutcome
            if !passed.isEmpty, Revalidator.sizeJumped(planned: item.size, measured: passed.map(\.bytes).reduce(0, +)) {
                for p in passed { update(&receipt, item, p.member.url, .skipped, note: "Grew a lot since the scan") }
                outcome = .skipped("Grew a lot since the scan: something is writing there now")
            } else {
                var moved: Int64 = 0
                var failure: String?
                var keptNote: String?
                for p in passed {
                    if shouldStop() { failure = failure ?? "Stopped"; update(&receipt, item, p.member.url, .skipped, note: "Stopped"); continue }
                    // Last look right before moving: still the same file.
                    guard let id = p.member.identity, let now = FileIdentity.of(p.member.url), now.isSameFile(as: id), !now.isSymlink else {
                        failure = failure ?? "Changed just now"
                        update(&receipt, item, p.member.url, .skipped, note: "Changed just now")
                        continue
                    }
                    if !p.keep.isEmpty {
                        // Everything but the protected entries, which stay with the folders above them.
                        let kept = "kept \(Revalidator.WalkResult.list(p.names)), which is protected"
                        keptNote = keptNote ?? kept
                        let around = removeAround(p.member.url, keep: p.keep, permanent: item.permanent, trasher: trasher)
                        for (child, trashed) in around.removed {
                            receipt.entries.append(Receipt.Entry(itemID: item.id, title: item.title, ruleID: item.ruleID, path: child.path,
                                                                 identity: nil, bytes: 0, outcome: item.permanent ? .deleted : .trashed,
                                                                 trashPath: trashed?.path,
                                                                 note: item.permanent ? Receipt.deletedNote : nil, at: .now))
                        }
                        if let error = around.error { failure = failure ?? describe(error) }
                        if !around.removed.isEmpty {
                            moved += p.bytes
                            update(&receipt, item, p.member.url, item.permanent ? .deleted : .trashed, bytes: p.bytes,
                                   note: "Kept in place: " + p.keep.joined(separator: ", "))
                        } else {
                            update(&receipt, item, p.member.url, .failed, note: around.error.map(describe) ?? "Nothing could go")
                        }
                        continue
                    }
                    do {
                        if item.permanent {
                            try trasher.deletePermanently(p.member.url)
                            moved += p.bytes
                            update(&receipt, item, p.member.url, .deleted, bytes: p.bytes, note: Receipt.deletedNote)
                        } else {
                            let trashed = try trasher.moveToTrash(p.member.url)
                            moved += p.bytes
                            update(&receipt, item, p.member.url, .trashed, bytes: p.bytes, trashPath: trashed?.path)
                        }
                    } catch {
                        let message = describe(error)
                        failure = failure ?? message
                        update(&receipt, item, p.member.url, .failed, note: message)
                    }
                }
                let reason = failure ?? firstSkip ?? keptNote
                if moved > 0 || (!passed.isEmpty && failure == nil) {
                    outcome = reason == nil ? (item.permanent ? .deleted(bytes: moved) : .trashed(bytes: moved))
                        : .partly(bytes: moved, reason: reason!)
                } else if passed.isEmpty, gone == item.members.count {
                    outcome = .alreadyGone
                } else if let failure, !passed.isEmpty {
                    outcome = .failed(failure)
                } else {
                    outcome = .skipped(reason ?? "Left alone")
                }
            }
            let result = ItemResult(item: item, outcome: outcome)
            results.append(result)
            try? receipts?.save(receipt)
            onEvent(.finished(result))

            if refusalsInARow >= guardRefusalLimit {
                stopped = "Stopped: several items were protected, so the scan looks out of date. Scan again."
                break
            }
        }
        // Whatever was not reached stays "planned" in the receipt; mark it skipped.
        for i in receipt.entries.indices where receipt.entries[i].outcome == .planned {
            receipt.entries[i].outcome = .skipped
            receipt.entries[i].note = stopped ?? "Not reached"
        }
        receipt.finishedAt = .now
        try? receipts?.save(receipt)
        return RunResult(receipt: receipt, results: results, stoppedEarly: stopped)
    }

    // MARK: Put Back

    public struct PutBackResult: Sendable, Equatable {
        public var restored = 0
        public var notes: [String] = []
    }

    /// Moves trashed paths of a receipt back, only where the original place is free and the
    /// thing in the Trash is still the same file.
    public static func putBack(_ receipt: inout Receipt, itemID: String? = nil, trasher: any Trasher,
                               receipts: ReceiptStore?) -> PutBackResult {
        var result = PutBackResult()
        for i in receipt.entries.indices {
            let e = receipt.entries[i]
            guard e.outcome == .trashed, itemID == nil || e.itemID == itemID, let trashPath = e.trashPath else { continue }
            let trashed = URL(fileURLWithPath: trashPath)
            let original = URL(fileURLWithPath: e.path)
            guard let now = FileIdentity.of(trashed) else { result.notes.append("\(e.title): no longer in the Trash"); continue }
            if let id = e.identity, !now.isSameFile(as: id) { result.notes.append("\(e.title): the Trash holds something else now"); continue }
            guard FileIdentity.of(original) == nil else { result.notes.append("\(e.title): something new is in its place"); continue }
            guard FileIdentity.of(original.deletingLastPathComponent()) != nil else {
                result.notes.append("\(e.title): its folder is gone"); continue
            }
            do {
                try trasher.moveBack(from: trashed, to: original)
                receipt.entries[i].outcome = .putBack
                receipt.entries[i].at = .now
                result.restored += 1
            } catch {
                result.notes.append("\(e.title): \(describe(error))")
            }
        }
        try? receipts?.save(receipt)
        return result
    }

    // MARK: Free it now

    public struct FreeResult: Sendable, Equatable {
        public var freed: Int64 = 0
        public var count = 0
        public var notes: [String] = []
    }

    /// Removes for good what this receipt moved to the Trash and that is still there, so the space
    /// comes back now. Only those paths: the rest of the Trash is never touched. Each one must
    /// still sit inside the Trash and still be the same file the clean moved.
    public static func deleteTrashed(_ receipt: inout Receipt, itemID: String? = nil, trasher: any Trasher,
                                     receipts: ReceiptStore?) -> FreeResult {
        var result = FreeResult()
        for i in receipt.entries.indices {
            let e = receipt.entries[i]
            guard e.outcome == .trashed, itemID == nil || e.itemID == itemID, let trashPath = e.trashPath else { continue }
            let trashed = URL(fileURLWithPath: trashPath)
            guard trasher.holds(trashed) else { result.notes.append("\(e.title): not in the Trash"); continue }
            guard let now = FileIdentity.of(trashed) else { result.notes.append("\(e.title): no longer in the Trash"); continue }
            guard let id = e.identity, now.isSameFile(as: id), !now.isSymlink else {
                result.notes.append("\(e.title): the Trash holds something else now"); continue
            }
            do {
                try trasher.deletePermanently(trashed)
                receipt.entries[i].outcome = .deleted
                receipt.entries[i].trashPath = nil
                receipt.entries[i].at = .now
                result.freed += e.bytes
                result.count += 1
            } catch {
                result.notes.append("\(e.title): \(describe(error))")
            }
        }
        try? receipts?.save(receipt)
        return result
    }

    // MARK: Keeping protected entries

    /// Removes everything inside `top` except the `keep` entries (relative paths) and the
    /// folders that lead to them, each through the trasher. Lists folders only to find what to
    /// remove; never follows a link (a link is removed as a link). Stops at the first error.
    static func removeAround(_ top: URL, keep: [String], permanent: Bool, trasher: any Trasher)
        -> (removed: [(URL, URL?)], error: (any Error)?) {
        let kept = Set(keep)
        var leads: Set<String> = []
        for k in keep {
            var parts = k.split(separator: "/").map(String.init)
            while parts.count > 1 {
                parts.removeLast()
                leads.insert(parts.joined(separator: "/"))
            }
        }
        var removed: [(URL, URL?)] = []
        func visit(_ rel: String) throws {
            let dir = rel.isEmpty ? top : top.appendingPathComponent(rel)
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() {
                let childRel = rel.isEmpty ? name : rel + "/" + name
                if kept.contains(childRel) { continue }
                let child = dir.appendingPathComponent(name)
                if leads.contains(childRel) {
                    // Only into a real folder; a link where a folder was is left alone.
                    guard let id = FileIdentity.of(child), id.isDirectory, !id.isSymlink else { continue }
                    try visit(childRel)
                    continue
                }
                if permanent {
                    try trasher.deletePermanently(child)
                    removed.append((child, nil))
                } else {
                    removed.append((child, try trasher.moveToTrash(child)))
                }
            }
        }
        do { try visit("") } catch { return (removed, error) }
        return (removed, nil)
    }

    // MARK: Helpers

    /// Records the outcome of an item run outside `run` (a simulator, through simctl) and saves.
    public static func record(_ receipt: inout Receipt, _ result: ItemResult, receipts: ReceiptStore?) {
        let entry: (Receipt.Entry.Outcome, String?) = switch result.outcome {
        case .deleted, .partly: (.deleted, nil)
        case .trashed: (.trashed, nil)
        case .alreadyGone: (.alreadyGone, nil)
        case .skipped(let why): (.skipped, why)
        case .failed(let why): (.failed, why)
        }
        let share = result.outcome.bytes / Int64(max(1, result.item.members.count))
        for member in result.item.members {
            update(&receipt, result.item, member.url, entry.0, bytes: entry.0 == .deleted ? share : 0, note: entry.1)
        }
        try? receipts?.save(receipt)
    }

    static func update(_ receipt: inout Receipt, _ item: PlannedItem, _ url: URL, _ outcome: Receipt.Entry.Outcome,
                       bytes: Int64 = 0, trashPath: String? = nil, note: String? = nil) {
        guard let i = receipt.entries.firstIndex(where: { $0.itemID == item.id && $0.path == url.path }) else { return }
        receipt.entries[i].outcome = outcome
        receipt.entries[i].bytes = bytes
        receipt.entries[i].trashPath = trashPath
        receipt.entries[i].note = note
        receipt.entries[i].at = .now
    }

    static func describe(_ error: any Error) -> String {
        let ns = error as NSError
        let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
        if ns.code == NSFileWriteNoPermissionError || posix == Int(EPERM) || posix == Int(EACCES) {
            return "macOS did not allow this"
        }
        return ns.localizedDescription
    }
}
