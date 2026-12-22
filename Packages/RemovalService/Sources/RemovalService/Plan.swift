import CleanerCore
import Foundation
import RuleCatalog

/// What the current stage of cleaning allows. Stage A: a short list of Safe rules, each
/// item sent to the Trash so it can be put back. Nothing else is accepted into a plan.
public struct StagePolicy: Sendable, Hashable {
    public var name: String
    public var allowedRuleIDs: Set<String>
    public var allowedTiers: Set<SafetyTier>

    public init(name: String, allowedRuleIDs: Set<String>, allowedTiers: Set<SafetyTier>) {
        self.name = name
        self.allowedRuleIDs = allowedRuleIDs
        self.allowedTiers = allowedTiers
    }

    /// Caches, logs and build products that rebuild themselves, found by plain paths in the
    /// home folder. Package manager caches (npm, uv, pip, Homebrew...) are removed by path like
    /// any other cache since 22 November 2026; the tool's own command is never run. Not in stage
    /// A: simulators, anything outside the home folder that is not the person's own cache or
    /// temporary file, and every Review item.
    public static let stageA = StagePolicy(
        name: "A",
        allowedRuleIDs: [
            "system.app-caches", "system.user-logs", "system.crash-reports",
            "system.updater-shipit", "system.updater-sparkle", "leftovers.claude-json-temp",
            "xcode.derived-data", "xcode.module-cache", "xcode.previews",
            "swiftpm.cache", "cargo.registry-cache", "gradle.caches",
            "claude.web-caches", "claude.logs", "vscode.logs", "cursor.logs", "codex.web-caches", "chatgpt.caches",
            "vscode.caches", "cursor.caches",
            "npm.cache", "yarn.cache", "bun.cache", "pip.cache", "uv.cache", "poetry.cache",
            "go.build-cache", "homebrew.cache", "cocoapods.cache",
            // Since 26 November 2026: caches found by their shape, and browsers' own caches.
            "system.removed-app-caches", "apps.web-caches", "apps.sandbox-caches",
            "browser.chrome-cache", "browser.edge-cache", "browser.brave-cache", "browser.vivaldi-cache",
            "browser.firefox-cache",
            // Since 22 December 2026: caches a tool tagged, caches nobody has used for two weeks,
            // old temporary files, output of projects left alone for a month, and more tools'
            // download and build caches.
            "caches.tagged", "caches.idle", "system.temp-files", "projects.idle-output",
            "system.updater-downloads", "adobe.media-cache", "devices.software-updates",
            "xcode.test-devices", "xcode.documentation-cache", "simulators.caches", "tools.caches",
        ],
        allowedTiers: [.safe])

    /// Stage B: stage A
    /// plus every Safe or Your call rule whose items go to the Trash by plain path, and that the
    /// revalidator knows how to match again right before the move. Not in it: anything a tool's
    /// own command removes (npm, Homebrew, simulators: those have their own modules), anything
    /// outside the home folder, and Protected items. Your call items are never ticked for the
    /// person: `ScanStore.recommended` keeps using stage A.
    public static func stageB(catalog: RuleCatalog) -> StagePolicy {
        let byPath: Set<String?> = [nil, "appCaches", "xcodeDerivedData", "removedAppCaches", "chromiumCaches",
                                    "containerCaches", "cachesYourCall", "taggedCaches", "idleCaches", "tempFiles",
                                    "projectBuilds", "idleProjectBuilds"]
        let ids = catalog.rules.filter { rule in
            rule.tier != .personal
                && (rule.method.kind == .trash || rule.method.kind == .direct)
                && byPath.contains(rule.provider)
        }.map(\.id)
        return StagePolicy(name: "B", allowedRuleIDs: stageA.allowedRuleIDs.union(ids).union(simctlRuleIDs),
                           allowedTiers: [.safe, .review])
    }

    /// Simulators, removed through Xcode's own simctl (SimulatorRemover), never by path. Approved
    /// with everything else on 18 November 2026; Smart Scan runs them since 22 November 2026.
    /// A booted simulator is always refused, and each one is read again from simctl right before.
    public static let simctlRuleIDs: Set<String> = ["simulators.devices", "simulators.unavailable", "simulators.runtimes"]

    /// Why this stage will not take an item, or nil when it will.
    public func refusal(for item: ScanItem, rule: Rule?) -> String? {
        if item.tier == .personal || rule?.tier == .personal { return "Your own data is never removed" }
        guard let rule else { return "No rule offers this" }
        guard allowedTiers.contains(rule.tier), allowedTiers.contains(item.tier) else {
            return "\(rule.tier.title) items are not moved by this stage"
        }
        guard allowedRuleIDs.contains(rule.id) else {
            return rule.method.kind == .command ? "Removed with its own command, not by Macnolia" : "Handled in its own module"
        }
        if item.blocked != nil { return item.blocked?.label }
        // simctl reads simulators again itself, so they need no file record from the scan.
        if Self.simctlRuleIDs.contains(rule.id) { return nil }
        guard let ids = item.memberIdentities, ids.count == item.members.count else {
            return "Scan again first"
        }
        return nil
    }
}

/// One path to move to the Trash, as the scan saw it.
public struct PlannedMember: Sendable, Hashable, Codable {
    public var url: URL
    public var identity: FileIdentity?
}

/// One ticked item, frozen when the user confirmed.
public struct PlannedItem: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var title: String
    public var ruleID: String
    public var tier: SafetyTier
    public var ownerBundleID: String?
    public var size: ByteCount
    public var members: [PlannedMember]
    /// Removed for good instead of moved to the Trash: Safe items, which rebuild themselves, and
    /// simulators, which only simctl removes.
    public var permanent: Bool = false
    /// Removed by Xcode's simctl, not by path. RemovalService.run leaves these to the app, which
    /// runs them after the path items (they always come last in a plan).
    public var viaSimctl: Bool = false
}

public enum PlanError: Error, Equatable, CustomStringConvertible {
    case containsPersonalItem(String)

    public var description: String {
        switch self {
        case .containsPersonalItem(let title): "\(title) is your own data, so nothing in this plan was run"
        }
    }
}

/// The confirmed list. It cannot change after the user presses Clean or Move to Trash.
public struct RemovalPlan: Sendable, Hashable, Codable {
    public let items: [PlannedItem]
    public let stage: String
    public let createdAt: Date

    public var size: ByteCount { items.map(\.size).sum() }
    /// What goes for good (Safe) and what goes to the Trash.
    public var permanentSize: ByteCount { items.filter(\.permanent).map(\.size).sum() }
    public var trashSize: ByteCount { items.filter { !$0.permanent }.map(\.size).sum() }
    public var simctlItems: [PlannedItem] { items.filter(\.viaSimctl) }

    /// Items the stage would not take, with the reason, so the sheet can say what waits.
    public struct Refused: Sendable, Hashable {
        public var item: ScanItem
        public var reason: String
    }

    /// Builds a plan from ticked items. A Personal item rejects the whole plan: that should be
    /// impossible, so if it happens nothing runs. With `deleteSafe`, items whose rule and label
    /// are both Safe are removed for good; with `deleteYourCall` (the "Delete right away"
    /// setting), Your call items are too. Everything else goes to the Trash.
    public static func build(from ticked: [ScanItem], catalog: RuleCatalog, policy: StagePolicy, deleteSafe: Bool = false,
                             deleteYourCall: Bool = false,
                             now: Date = .now) throws -> (plan: RemovalPlan, refused: [Refused]) {
        if let personal = ticked.first(where: { $0.tier == .personal || catalog.rule(id: $0.ruleID)?.tier == .personal }) {
            throw PlanError.containsPersonalItem(personal.title)
        }
        var items: [PlannedItem] = []
        var refused: [Refused] = []
        for item in ticked {
            let rule = catalog.rule(id: item.ruleID)
            if let reason = policy.refusal(for: item, rule: rule) {
                refused.append(Refused(item: item, reason: reason))
                continue
            }
            let ids = item.memberIdentities ?? []
            let members = item.members.enumerated().map {
                PlannedMember(url: $0.element, identity: ids.indices.contains($0.offset) ? ids[$0.offset] : nil)
            }
            let simctl = StagePolicy.simctlRuleIDs.contains(item.ruleID)
            items.append(PlannedItem(id: item.id, title: item.title, ruleID: item.ruleID, tier: item.tier,
                                     ownerBundleID: item.ownerBundleID, size: item.size, members: members,
                                     permanent: simctl || (deleteSafe && item.tier == .safe && rule?.tier == .safe)
                                         || (deleteYourCall && item.tier == .review && rule?.tier != .personal),
                                     viaSimctl: simctl))
        }
        // Path items first, then simulators: devices before the runtimes they may need.
        let order = ["simulators.devices", "simulators.unavailable", "simulators.runtimes"]
        let paths = items.filter { !$0.viaSimctl }
        let sims = items.filter(\.viaSimctl).enumerated().sorted {
            let a = order.firstIndex(of: $0.element.ruleID) ?? 0, b = order.firstIndex(of: $1.element.ruleID) ?? 0
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
        return (RemovalPlan(items: paths + sims, stage: policy.name, createdAt: now), refused)
    }
}
