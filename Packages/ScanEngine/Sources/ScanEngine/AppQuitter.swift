import AppKit
import Foundation

/// An app that can be asked to quit, the way its own Quit menu item does.
@MainActor
public protocol QuittableApp: AnyObject {
    var bundleIdentifier: String? { get }
    var localizedName: String? { get }
    var isTerminated: Bool { get }
    /// Asks the app to quit. It may ask to save first, or refuse; it is never forced.
    func terminate() -> Bool
}

extension NSRunningApplication: QuittableApp {}

/// Quits the app that keeps an item locked, so it can be included. Only ever the normal quit
/// (`terminate`): the app may ask to save, or say no. Never a forced quit, never Finder, never
/// Macnolia itself. Changes no file.
@MainActor
public struct AppQuitter {
    public enum Outcome: Equatable, Sendable {
        /// These apps quit.
        case quit([String])
        /// This app was asked and is still open (it may be asking to save).
        case stillOpen(String)
        /// Nothing by these ids or this name runs.
        case notRunning
    }

    public var running: () -> [any QuittableApp]
    public var pause: (Duration) async -> Void
    public var ownBundleID: String?

    public init(running: @escaping () -> [any QuittableApp], pause: @escaping (Duration) async -> Void,
                ownBundleID: String? = Bundle.main.bundleIdentifier) {
        self.running = running
        self.pause = pause
        self.ownBundleID = ownBundleID
    }

    public static var live: AppQuitter {
        AppQuitter(running: { NSWorkspace.shared.runningApplications }, pause: { try? await Task.sleep(for: $0) })
    }

    static let neverQuit: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.loginwindow"]

    /// Asks the apps with these bundle ids to quit, or, when none runs, the app with this name.
    /// Waits up to `timeout` for them to be gone.
    public func quit(bundleIDs: [String], name: String?, timeout: Duration = .seconds(10)) async -> Outcome {
        let all = running().filter { app in
            guard let id = app.bundleIdentifier else { return false }
            return id != ownBundleID && !Self.neverQuit.contains(id.lowercased()) && !app.isTerminated
        }
        var targets = all.filter { bundleIDs.contains($0.bundleIdentifier ?? "") }
        if targets.isEmpty, let name {
            targets = all.filter { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard !targets.isEmpty else { return .notRunning }
        for app in targets { _ = app.terminate() }
        let step = Duration.milliseconds(250)
        var waited = Duration.zero
        while targets.contains(where: { !$0.isTerminated }), waited < timeout {
            await pause(step)
            waited += step
        }
        if let open = targets.first(where: { !$0.isTerminated }) {
            return .stillOpen(open.localizedName ?? open.bundleIdentifier ?? "The app")
        }
        return .quit(targets.map { $0.localizedName ?? $0.bundleIdentifier ?? "" })
    }
}
