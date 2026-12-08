import AppKit
import CleanerCore
import DesignSystem
import Observation
import RemovalService
import ScanEngine
import SwiftUI

/// The steps that used to be left to the person: a tool's own cleanup command, emptying the
/// Trash, and the maintenance tasks. Each runs only from its own button, after a confirmation
/// that shows exactly what will happen, and says afterwards what it did.
@MainActor @Observable
final class ToolActions {
    enum State: Equatable {
        case running
        case done(String)
        case failed(String)
    }

    private(set) var states: [String: State] = [:]
    /// The Trash as it was listed for the confirmation; only these entries go.
    private(set) var trash: TrashEmptier.Listing?

    /// `--demo-clean` (Debug builds only): every action waits a moment and changes nothing.
    static var demo: Bool { CleanStore.demoRun }

    func state(_ id: String) -> State? { states[id] }
    var busy: Bool { states.values.contains(.running) }

    // MARK: Tool commands

    /// Runs the fixed cleanup command of the rule behind `item`, then measures what is left.
    func run(_ cleanup: ToolCleanup, for item: ScanItem, store: ScanStore) {
        guard states[item.id] != .running else { return }
        states[item.id] = .running
        Task {
            let home = FileManager.default.homeDirectoryForCurrentUser
            if Self.demo {
                try? await Task.sleep(for: .seconds(1.2))
                states[item.id] = .done("Demo run: the command did not run")
                return
            }
            guard let path = cleanup.locate(home: home) else {
                states[item.id] = .failed("\(cleanup.tool) was not found on this Mac")
                return
            }
            do {
                _ = try await CommandRunner(timeout: .seconds(900))
                    .runCleanup(path, cleanup.arguments, environment: ToolCleanup.environment(home: home))
                let freed = await store.remeasureAfterTool(item)
                if freed > 0 { Stats.shared.record(.clean, bytes: freed, count: 1, module: item.module.rawValue) }
                states[item.id] = .done(freed > 0 ? "Done. \(Formats.size(freed)) freed" : "Done. Nothing was left to remove")
                DiskChange.post()
            } catch {
                states[item.id] = .failed(Self.short(error))
            }
        }
    }

    // MARK: The Trash

    /// Lists the Trash for the confirmation. Nothing is removed here.
    func listTrash() async {
        if Self.demo {
            trash = TrashEmptier.Listing(entries: [], readable: true)
            return
        }
        trash = await Task.detached(priority: .userInitiated) { TrashEmptier.system().list() }.value
    }

    func forgetTrashListing() { trash = nil }

    /// Deletes what the confirmation listed. This cannot be undone, and the dialog says so.
    func emptyTrash(for item: ScanItem, store: ScanStore) {
        Task { _ = await emptyTrashNow(for: item, store: store) }
    }

    /// Empties what was listed and returns how it went (Smart Scan's plan waits for it).
    @discardableResult
    func emptyTrashNow(for item: ScanItem, store: ScanStore) async -> State {
        guard let listing = trash, states[item.id] != .running else { return .failed("The Trash was not listed first") }
        trash = nil
        states[item.id] = .running
        if Self.demo {
            try? await Task.sleep(for: .seconds(1.2))
            return finish(item.id, .done("Demo run: the Trash was not touched"))
        }
        let outcome = await Task.detached(priority: .userInitiated) { TrashEmptier.system().empty(listing.entries) }.value
        if !outcome.removed.isEmpty {
            Stats.shared.record(.clean, bytes: outcome.bytes, count: outcome.removed.count, module: item.module.rawValue)
        }
        lastTrashBytes = outcome.bytes
        defer { DiskChange.post() }
        if outcome.failed.isEmpty {
            store.markCleaned([item.id])
            return finish(item.id, .done("Trash emptied. \(Formats.size(outcome.bytes)) freed"))
        }
        _ = await store.remeasureAfterTool(item)
        return finish(item.id, .failed("\(outcome.removed.count) removed, \(outcome.failed.count) could not go: \(outcome.failed[0])"))
    }

    /// What the last emptying freed, for Smart Scan's result.
    private(set) var lastTrashBytes: Int64 = 0

    private func finish(_ id: String, _ state: State) -> State {
        states[id] = state
        return state
    }

    // MARK: Maintenance

    func run(_ task: MaintenanceTask) {
        Task { _ = await runNow(task) }
    }

    /// Runs one task and returns how it went.
    @discardableResult
    func runNow(_ task: MaintenanceTask) async -> State {
        guard states[task.id] != .running else { return .failed("Already running") }
        states[task.id] = .running
        if Self.demo {
            try? await Task.sleep(for: .seconds(1.2))
            return finish(task.id, .done("Demo run: nothing ran"))
        }
        do {
            if let script = task.adminScript {
                try AdminPrompt.run(script)
            } else if let command = task.command {
                _ = try await CommandRunner(timeout: .seconds(300)).runCleanup(command.executable, command.arguments)
            }
            return finish(task.id, .done("Done just now"))
        } catch {
            return finish(task.id, .failed(Self.short(error)))
        }
    }

    /// Runs, behind one administrator prompt, every chosen task that needs root and the purge.
    /// The text is fixed (`MaintenanceTask.adminBatch`). Each task gets the batch's result.
    func runAdminBatch(_ tasks: [MaintenanceTask], purge: Bool) async -> State {
        guard let script = MaintenanceTask.adminBatch(tasks, purge: purge) else { return .done("Nothing needed a password") }
        let ids = tasks.filter { $0.adminScript != nil }.map(\.id)
        for id in ids { states[id] = .running }
        let state: State
        if Self.demo {
            try? await Task.sleep(for: .seconds(1.2))
            state = .done("Demo run: nothing ran")
        } else {
            // Let the window draw "working" before macOS's own dialog takes over.
            try? await Task.sleep(for: .milliseconds(150))
            do {
                try AdminPrompt.run(script)
                state = .done("Done just now")
            } catch {
                state = .failed(Self.short(error))
            }
        }
        for id in ids { states[id] = state }
        return state
    }

    private static func short(_ error: Error) -> String {
        let text = String(describing: error).split(whereSeparator: \.isNewline).last.map(String.init) ?? "It did not run"
        return text.count > 140 ? String(text.prefix(140)) + "…" : text
    }
}

/// Runs fixed text as root behind macOS's own administrator prompt. Macnolia never sees or
/// keeps the password, and nothing is installed or left running as root.
@MainActor
enum AdminPrompt {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run(_ script: String) throws {
        // Only plain commands with absolute paths: nothing that could close the quoted text.
        guard !script.contains("\""), !script.contains("\\"), !script.contains("$"), !script.contains("`") else {
            throw Failure(description: "That is not a command Macnolia runs")
        }
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(script)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error else { return }
        if (error[NSAppleScript.errorNumber] as? Int) == -128 { throw Failure(description: "Cancelled. Nothing ran") }
        throw Failure(description: (error[NSAppleScript.errorMessage] as? String) ?? "It did not run")
    }
}
