import CleanerCore
import Foundation
import RuleCatalog

/// Runs, right after a scan, the same check a clean runs right before anything goes, so the
/// results tick and count only what a clean will really take. Read-only: it never changes a file.
public enum Precheck {
    public enum Outcome: Sendable, Equatable {
        /// Every path passes.
        case fine
        /// Some paths pass: only these members (indexes into `ScanItem.members`) would go, and
        /// they measure `bytes` now.
        case partly(members: [Int], bytes: Int64)
        /// Nothing would go, for this reason.
        case refused(String)
    }

    /// Checks each item the policy would take. Items the policy refuses (a tool's own command,
    /// another module, a simulator), and items that are locked already, are not looked at.
    public static func run(_ items: [ScanItem], catalog: RuleCatalog, policy: StagePolicy, checker: any PathChecker,
                           concurrency: Int = 2) async -> [String: Outcome] {
        let todo = items.filter { item in
            item.isSelectable && !StagePolicy.simctlRuleIDs.contains(item.ruleID)
                && policy.refusal(for: item, rule: catalog.rule(id: item.ruleID)) == nil
        }
        var outcomes: [String: Outcome] = [:]
        await withTaskGroup(of: (String, Outcome).self) { group in
            var pending = todo[...]
            func addNext() {
                guard let item = pending.popFirst() else { return }
                group.addTask { (item.id, check(item, catalog: catalog, policy: policy, checker: checker)) }
            }
            for _ in 0..<max(1, concurrency) { addNext() }
            while let (id, outcome) = await group.next() {
                outcomes[id] = outcome
                addNext()
            }
        }
        return outcomes
    }

    public static func check(_ item: ScanItem, catalog: RuleCatalog, policy: StagePolicy, checker: any PathChecker) -> Outcome {
        guard let planned = (try? RemovalPlan.build(from: [item], catalog: catalog, policy: policy))?.plan.items.first else {
            return .refused(policy.refusal(for: item, rule: catalog.rule(id: item.ruleID)) ?? "Not taken by a clean")
        }
        var kept: [Int] = []
        var bytes: Int64 = 0
        var firstSkip: String?
        var keeping = false
        for (index, member) in planned.members.enumerated() {
            if Task.isCancelled { return .fine }
            switch checker.check(member, of: planned) {
            case .ok(let b):
                kept.append(index)
                bytes += b
            case .okKeeping(let b, _, _):
                kept.append(index)
                bytes += b
                keeping = true
            case .alreadyGone:
                continue
            case .skip(let reason, _):
                firstSkip = firstSkip ?? reason
            }
        }
        if kept.count == planned.members.count, !keeping { return .fine }
        if kept.isEmpty { return .refused(firstSkip ?? "Already gone") }
        return .partly(members: kept, bytes: bytes)
    }

    /// The items with the outcomes applied: refused ones are locked with their reason (so they
    /// are never ticked or counted), partly passing ones keep only the members that pass.
    public static func apply(_ outcomes: [String: Outcome], to items: [ScanItem]) -> [ScanItem] {
        items.map { item in
            guard let outcome = outcomes[item.id] else { return item }
            var item = item
            switch outcome {
            case .fine:
                break
            case .refused(let reason):
                item.blocked = .wontClean(reason)
            case .partly(let members, let bytes):
                let ids = item.memberIdentities
                item.members = members.map { item.members[$0] }
                item.memberIdentities = ids.map { ids in members.map { ids.indices.contains($0) ? ids[$0] : nil } }
                item.memberCount = item.members.count
                item.size = ByteCount(bytes)
            }
            return item
        }
    }
}
