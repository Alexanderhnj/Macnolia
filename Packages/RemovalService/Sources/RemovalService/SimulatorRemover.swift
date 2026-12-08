import Foundation

/// The one permanent removal in Macnolia: Xcode's own `simctl` removing a simulator device or
/// runtime, or erasing a device. Nothing else runs here: the executable is always
/// /usr/bin/xcrun, the arguments are built from a fixed shape, a UDID or runtime identifier
/// must be a plain UUID, and there is no shell. What was removed cannot be put back; Xcode
/// makes devices again and downloads runtimes again.
///
/// The caller checks first, on a fresh read of simctl, that a device is not booted and that no
/// device or installed Xcode needs a runtime (ScanEngine's `SimulatorPlan.refusal(now:)`).
/// This file is the only one in RemovalService allowed to start a process (the boundary test
/// enforces it).
public struct SimulatorRemover: Sendable {
    public enum Action: Sendable, Hashable {
        /// `simctl delete <UDID>`: the device and its data.
        case removeDevice(udid: String)
        /// `simctl erase <UDID>`: the device's apps and data; the device stays.
        case eraseDevice(udid: String)
        /// `simctl runtime delete <identifier>`: a downloaded runtime.
        case removeRuntime(identifier: String)
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case malformed(String)
        case failed(status: Int32, message: String)
        case timedOut
        case couldNotStart(String)

        public var description: String {
            switch self {
            case .malformed(let id): "\(id) is not a simulator identifier, so nothing was run"
            case .failed(let status, let message): message.isEmpty ? "simctl stopped with status \(status)" : message
            case .timedOut: "simctl took too long and was stopped"
            case .couldNotStart(let why): "simctl could not start: \(why)"
            }
        }
    }

    /// The simctl verbs this file may name, and nothing else.
    enum Verb: String {
        case delete, erase, runtime
    }

    public static let xcrun = "/usr/bin/xcrun"
    /// Upper-case or lower-case hex in the 8-4-4-4-12 shape, nothing around it.
    static let uuidPattern = #"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#

    public var timeout: Duration

    public init(timeout: Duration = .seconds(180)) {
        self.timeout = timeout
    }

    public static func isWellFormed(_ id: String) -> Bool {
        id.utf8.count == 36 && id.range(of: uuidPattern, options: .regularExpression) != nil
    }

    /// The exact arguments for xcrun, or a refusal when the identifier is not a plain UUID.
    public static func arguments(for action: Action) throws(Failure) -> [String] {
        switch action {
        case .removeDevice(let udid):
            guard isWellFormed(udid) else { throw .malformed(udid) }
            return ["simctl", Verb.delete.rawValue, udid]
        case .eraseDevice(let udid):
            guard isWellFormed(udid) else { throw .malformed(udid) }
            return ["simctl", Verb.erase.rawValue, udid]
        case .removeRuntime(let identifier):
            guard isWellFormed(identifier) else { throw .malformed(identifier) }
            return ["simctl", Verb.runtime.rawValue, Verb.delete.rawValue, identifier]
        }
    }

    /// Runs one action and waits for it, up to `timeout`. Off the main thread.
    public func run(_ action: Action) async throws(Failure) {
        let args = try Self.arguments(for: action)
        let timeout = timeout
        let result: Result<Void, Failure> = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: Self.launch(args, timeout: timeout))
            }
        }
        try result.get()
    }

    private static func launch(_ args: [String], timeout: Duration) -> Result<Void, Failure> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: xcrun)
        process.arguments = args
        // The app's own environment (simctl needs HOME and the selected Xcode), never a shell.
        process.environment = ProcessInfo.processInfo.environment
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return .failure(.couldNotStart(error.localizedDescription))
        }
        // Read what it says while it runs, so a long message can never fill the pipe and stall it.
        let output = ErrorOutput()
        let reader = errors.fileHandleForReading
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            output.set(reader.readDataToEndOfFile())
            read.signal()
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        if finished.wait(timeout: .now() + seconds) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 5)
            return .failure(.timedOut)
        }
        _ = read.wait(timeout: .now() + 5)
        let message = String(decoding: output.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            return .failure(.failed(status: process.terminationStatus, message: String(message.prefix(300))))
        }
        return .success(())
    }
}

/// simctl's error text, handed from the reading thread.
private final class ErrorOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = Data()

    func set(_ data: Data) { lock.withLock { stored = data } }
    var data: Data { lock.withLock { stored } }
}
