import CleanerCore
import Foundation
import Testing
@testable import ScanEngine

/// The report names what needs admin rights, with sizes, and what stays protected and why.
@Suite("Report: admin rights and what stays protected")
struct ReportProtectedTests {
    let home = URL(fileURLWithPath: "/Users/tester")

    func item(_ path: String, _ bytes: Int64) -> ScanItem {
        ScanItem(url: URL(fileURLWithPath: path), title: (path as NSString).lastPathComponent, size: ByteCount(bytes),
                 tier: .safe, ruleID: "test.rule", group: .xcode, owner: "Test")
    }

    @Test func listsAdminItemsWithSizes() {
        let summary = ScanSummary(items: [item("/Library/Caches/com.example.daemon", 5_000_000),
                                          item("/Users/tester/Library/Caches/com.example.app", 1_000)],
                                  diagnostics: ScanDiagnostics(), duration: 1, finishedAt: .now, wasCancelled: false)
        let md = MarkdownReport.make(summary, home: home)
        let section = md.components(separatedBy: "## Needs admin rights").last ?? ""
        #expect(md.contains("## Needs admin rights"))
        #expect(section.contains("/Library/Caches/com.example.daemon"))
        #expect(section.contains("1 item"))
        #expect(!section.components(separatedBy: "## What stays protected").first!.contains("com.example.app"))
    }

    @Test func noAdminSectionWhenEverythingIsInHome() {
        let summary = ScanSummary(items: [item("/Users/tester/Library/Caches/a", 10)], diagnostics: ScanDiagnostics(),
                                  duration: 1, finishedAt: .now, wasCancelled: false)
        #expect(!MarkdownReport.make(summary, home: home).contains("## Needs admin rights"))
    }

    @Test func saysWhatStaysProtected() {
        let md = MarkdownReport.make(ScanSummary(items: [], diagnostics: ScanDiagnostics(), duration: 1, finishedAt: .now,
                                                 wasCancelled: false), home: home)
        #expect(md.contains("## What stays protected"))
        for e in StaysProtected.entries { #expect(md.contains(e.what)) }
        #expect(StaysProtected.entries.allSatisfy { !$0.why.isEmpty && $0.why.count < 110 })
    }
}
