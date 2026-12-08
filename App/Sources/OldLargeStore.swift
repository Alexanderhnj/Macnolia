import AppKit
import CleanerCore
import Foundation
import Observation
import ScanEngine
import SwiftUI

/// Old & Large Files: the user's own big files, listed for the user to decide about.
///
/// Deliberately separate from Smart Scan: its own list, its own ticks, its own total. Nothing
/// here is ever ticked on its own, called junk, or added to a Smart Scan figure.
@MainActor @Observable
final class OldLargeStore {
    enum Phase: Equatable { case idle, indexing, done }
    enum Grouping: String, CaseIterable { case none, kind }

    private(set) var phase: Phase = .idle
    private(set) var result: PersonalFilesResult = .empty
    private(set) var progress = IndexProgress()
    private(set) var indexDuration: Duration?
    var filter: PersonalFilter = {
        var f = PersonalFilter()
        // Start with what is most likely forgotten: big and not opened for half a year.
        f.minimumSize = max(Prefs.largeFileMinimum, PersonalFiles.floor)
        f.age = .sixMonths
        f.sort = .size
        return f
    }()
    var grouping: Grouping = .none
    /// The user's own ticks. Always starts empty.
    var checked: Set<String> = []
    var quickLookURL: URL?

    private var run: DiskIndexRun?

    var shown: [PersonalFile] { filter.apply(result.files) }

    /// Files the age filter hides right now, to offer showing them.
    var hiddenByAge: Int {
        guard filter.age != .any else { return 0 }
        var f = filter
        f.age = .any
        return f.apply(result.files).count - shown.count
    }

    var groups: [(kind: PersonalKind, files: [PersonalFile], total: Int64)] { PersonalFilter.groupedByKind(shown) }

    /// Only ticked files the current filter shows: a hidden file is never moved unseen.
    var checkedFiles: [PersonalFile] { shown.filter { checked.contains($0.path) } }

    var checkedTotal: ByteCount { ByteCount(checkedFiles.reduce(0) { $0 + $1.size }) }

    var locations: [String] { Array(Set(result.files.map(\.location))).sorted() }

    var installerLeftoverCount: Int { PersonalFilter.installerLeftovers.apply(result.files).count }

    /// Uses the Space Map's home index when it has one; otherwise indexes the home folder.
    func load(reusing map: DiskMapStore) {
        guard phase == .idle else { return }
        if map.phase == .done, map.scope == .home, let tree = map.tree {
            collect(from: tree, took: map.report?.duration)
            return
        }
        reindex()
    }

    func reindex() {
        run?.cancel()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let run = DiskIndexer.start(root: home, options: DiskMapStore.indexOptions())
        self.run = run
        phase = .indexing
        Task { [weak self] in
            for await event in run.events {
                guard let self, self.run === run else { return }
                switch event {
                case .progress(let p): self.progress = p
                case .finished(let r):
                    self.run = nil
                    self.collect(from: run.tree, took: r.duration)
                }
            }
        }
    }

    private func collect(from tree: DiskTree, took: Duration?) {
        phase = .indexing
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task.detached(priority: .userInitiated) { [weak self] in
            // Spotlight lookups for a few hundred files: off the main actor.
            let result = PersonalFiles.collect(from: tree, home: home)
            await MainActor.run {
                guard let self else { return }
                self.result = result
                self.indexDuration = took
                self.checked = self.checked.intersection(result.files.map(\.path))
                animate(.smooth) { self.phase = .done }
            }
        }
    }

    // MARK: Ticks (the user's only)

    func toggle(_ file: PersonalFile) {
        if checked.contains(file.path) { checked.remove(file.path) } else { checked.insert(file.path) }
    }

    func isChecked(_ file: PersonalFile) -> Bool { checked.contains(file.path) }

    func clearChecks() { checked = [] }

    // MARK: Looking (read-only)

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func quickLook(_ path: String) { quickLookURL = URL(fileURLWithPath: path) }


    /// Drops files that are no longer there, after a move to the Trash.
    func forgetGone() {
        result.files.removeAll { !Self.exists($0.path) }
        checked = checked.filter(Self.exists)
    }

    private static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

}

