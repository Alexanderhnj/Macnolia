import CleanerCore
import Foundation

/// A plain Markdown report of a scan, for "Export report" and docs/DRYRUN.md.
public enum MarkdownReport {
    public static func make(_ summary: ScanSummary, home: URL, title: String = "Scan report",
                            appName: String = "Macnolia") -> String {
        let items = summary.items.sorted { $0.size > $1.size }
        let safe = items.filter { $0.tier == .safe && $0.isSelectable }
        let review = items.filter { $0.tier == .review && $0.isSelectable }
        let blocked = items.filter { !$0.isSelectable }
        func sum(_ list: [ScanItem]) -> String { list.map(\.size).sum().formatted }
        func tilde(_ url: URL) -> String { url.path.replacingOccurrences(of: home.path, with: "~", options: .anchored) }
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }

        var md = "# \(title)\n\n"
        md += "\(appName) scan, \(summary.finishedAt.formatted(date: .abbreviated, time: .shortened)). "
        md += "This lists what was found; making the report removed nothing.\n\n"
        if summary.wasCancelled { md += "**The scan was stopped early, so this list is incomplete.**\n\n" }
        md += "| | Items | Size |\n|---|---:|---:|\n"
        md += "| Safe to clean | \(safe.count) | \(sum(safe)) |\n"
        md += "| Your call (review) | \(review.count) | \(sum(review)) |\n"
        md += "| Blocked right now | \(blocked.count) | \(sum(blocked)) |\n\n"
        md += "Scan took \(String(format: "%.1f", summary.duration)) s; \(summary.diagnostics.rulesRun) rules ran; "
        md += "\(summary.diagnostics.protectedHits.count) matches were refused by the never-touch list.\n\n"

        md += "## Items, largest first\n\n"
        md += "| Item | Path | Size | Tier | Rule | Reason |\n|---|---|---:|---|---|---|\n"
        for item in items {
            let tier = item.blocked.map { "\(item.tier.title), blocked: \($0.label)" } ?? item.tier.title
            var reason = item.why
            if let git = item.gitState { reason += " Git: \(git)." }
            if item.partiallyUnreadable { reason += " Some folders inside could not be read." }
            md += "| \(cell(item.title)) | `\(cell(tilde(item.url)))` | \(item.size.formatted) | \(cell(tier)) | `\(item.ruleID)` | \(cell(reason)) |\n"
        }

        // Found outside the home folder: removing these needs admin rights, and Macnolia never removes with those.
        let admin = items.filter { !$0.url.path.hasPrefix(home.path + "/") && $0.url.path != home.path }
        if !admin.isEmpty {
            md += "\n## Needs admin rights\n\n"
            md += "Left alone: Macnolia never removes anything with admin rights. \(admin.count) item\(admin.count == 1 ? "" : "s"), \(sum(admin)).\n\n"
            md += "| Item | Path | Size |\n|---|---|---:|\n"
            for item in admin { md += "| \(cell(item.title)) | `\(cell(item.url.path))` | \(item.size.formatted) |\n" }
        }

        let d = summary.diagnostics
        if !d.accessIssues.isEmpty {
            md += "\n## Could not read\n\n"
            for issue in d.accessIssues { md += "- \(issue.area): `\(tilde(URL(fileURLWithPath: issue.path)))`\n" }
        }
        if !d.protectedHits.isEmpty {
            md += "\n## Refused by the never-touch list\n\n"
            let byRule = Dictionary(grouping: d.protectedHits, by: \.ruleID)
            for (rule, hits) in byRule.sorted(by: { $0.key < $1.key }) {
                md += "- `\(rule)`: \(hits.count) path\(hits.count == 1 ? "" : "s"), e.g. `\(tilde(URL(fileURLWithPath: hits[0].path)))` (\(hits[0].reason))\n"
            }
        }
        if !d.warnings.isEmpty {
            md += "\n## Warnings\n\n"
            for w in d.warnings { md += "- \(w)\n" }
        }
        if !d.groupDurations.isEmpty {
            md += "\n## Time per group\n\n| Group | Seconds |\n|---|---:|\n"
            for (g, s) in d.groupDurations.sorted(by: { $0.value > $1.value }) {
                let name = RuleGroup(rawValue: g)?.title ?? g
                md += "| \(name) | \(String(format: "%.2f", s)) |\n"
            }
        }
        md += "\n" + StaysProtected.markdown
        return md
    }
}
