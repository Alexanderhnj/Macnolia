import Foundation

/// What one scan shares between its groups: a tool's output that several rules read (asked
/// once per scan), and a cap on how many folders are measured at once.
final class ScanShared: Sendable {
    let outputs = OnceOutputs()
    /// Project build folders, searched once for every rule that sorts them.
    let projects = OnceProjects()
    let gate: AsyncGate

    init(measureLimit: Int) { gate = AsyncGate(limit: measureLimit) }
}

/// Runs each keyed command once and hands every caller the same answer.
actor OnceOutputs {
    private var tasks: [String: Task<String, Error>] = [:]

    func output(_ key: String, _ make: @escaping @Sendable () async throws -> String) async throws -> String {
        if let task = tasks[key] { return try await task.value }
        let task = Task { try await make() }
        tasks[key] = task
        return try await task.value
    }
}

/// Runs the search for project build folders once per scan.
actor OnceProjects {
    private var task: Task<[Providers.BuildFolder], Never>?

    func value(_ make: @escaping @Sendable () async -> [Providers.BuildFolder]) async -> [Providers.BuildFolder] {
        if let task { return await task.value }
        let task = Task { await make() }
        self.task = task
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

/// At most `limit` callers inside at once; the rest wait their turn.
actor AsyncGate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { free = max(1, limit) }

    func enter() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }

    func run<T: Sendable>(_ body: @Sendable () async -> T) async -> T {
        await enter()
        let value = await body()
        leave()
        return value
    }
}
