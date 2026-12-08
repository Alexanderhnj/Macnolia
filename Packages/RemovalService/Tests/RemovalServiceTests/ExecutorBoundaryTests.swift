import Foundation
import Testing

/// Inside RemovalService, only Executor.swift may move or remove files, and only with the
/// Trash and Put Back calls. (The project-wide no-removal test in ScanEngine still covers the
/// app and every other package.)
@Suite("Executor boundary")
struct ExecutorBoundaryTests {
    static let removalTokens = [
        "removeItem", "trashItem", "unlink(", "unlinkat(", "rmdir(", "removefile(", "moveItem",
        "replaceItem", "\"/bin/rm\"", "\"rm\"", "\"-delete\"", "rename(", "renamex_np", "truncate(", "copyfile(",
        "FileManager.default.createFile", "NSWorkspace.shared.recycle", "performFileOperation", "\"delete\"",
        "Process(", "NSTask",
    ]
    /// `removeItem` only inside `deletePermanently` (checked below).
    static let executorMayUse: Set<String> = ["trashItem", "moveItem", "removeItem"]
    /// The one file that may start a process: SimulatorRemover, which runs only /usr/bin/xcrun simctl.
    static let processFile = "SimulatorRemover.swift"

    static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()  // Tests/RemovalServiceTests
            .deletingLastPathComponent().deletingLastPathComponent()  // RemovalService
            .appendingPathComponent("Sources/RemovalService")
    }

    @Test func onlyTheExecutorMovesFiles() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.contains { $0.lastPathComponent == "Executor.swift" })
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let isExecutor = file.lastPathComponent == "Executor.swift"
            let isProcessFile = file.lastPathComponent == Self.processFile
            for token in Self.removalTokens
            where !(isExecutor && Self.executorMayUse.contains(token)) && !(isProcessFile && token == "Process(") {
                #expect(!text.contains(token), "\(file.lastPathComponent) contains \(token)")
            }
            #expect(text.range(of: #"(?<![.\w])remove\("#, options: .regularExpression) == nil,
                    "\(file.lastPathComponent) calls remove()")
        }
    }

    /// SimulatorRemover starts exactly one process, always /usr/bin/xcrun, never a shell.
    @Test func onlySimulatorRemoverStartsAProcessAndOnlyXcrun() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.contains { $0.lastPathComponent == Self.processFile })
        for file in files where file.lastPathComponent != Self.processFile {
            #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("Process("), "\(file.lastPathComponent) starts a process")
        }
        let text = try String(contentsOf: Self.sources.appendingPathComponent(Self.processFile), encoding: .utf8)
        #expect(text.components(separatedBy: "Process(").count == 2, "one Process( only")
        #expect(text.contains("\"/usr/bin/xcrun\""))
        for token in ["/bin/sh", "/bin/zsh", "/bin/bash", "\"-c\"", "launchPath", "executableURL = URL(fileURLWithPath: args"] {
            #expect(!text.contains(token), "\(Self.processFile) contains \(token)")
        }
    }

    /// Removing for good was agreed on 21 November 2026 for Safe items and for what this app moved
    /// to the Trash itself. It happens in exactly one kind of place: a Trasher's
    /// `deletePermanently`, one `removeItem` each (the system Trash and the folder stand-in). No
    /// other removal call, and the Trash as a whole is never emptied.
    @Test func theExecutorRemovesForGoodOnlyInDeletePermanently() throws {
        let text = try String(contentsOf: Self.sources.appendingPathComponent("Executor.swift"), encoding: .utf8)
        for token in ["unlink", "rmdir", "emptyTrash", "Empty Trash", "removefile"] {
            #expect(!text.contains(token), "Executor.swift contains \(token)")
        }
        // The protocol's default refuses; the system Trash and the folder stand-in each remove one path.
        let bodies = text.components(separatedBy: "func deletePermanently(_ url: URL) throws {").dropFirst().map { body in
            String(body.prefix { $0 != "}" }).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(bodies.sorted() == ["throw PermanentRemovalUnavailable()",
                                    "try FileManager.default.removeItem(at: url)",
                                    "try FileManager.default.removeItem(at: url)"].sorted())
        #expect(text.components(separatedBy: "removeItem").count - 1 == 2, "removeItem outside deletePermanently")
    }
}
