import AppKit
import Foundation
import Observation
import RemovalService
import ScanEngine

/// Installs the updates the person clicks, one app at a time, and keeps each app's state for
/// the Updater rows. How each one goes is `UpdateRouting`:
/// - signed Sparkle updates are downloaded, checked (SparkleStager) and swapped in (AppSwap),
///   with the old copy kept in the Trash for Put Back;
/// - Homebrew apps run `brew upgrade --cask`;
/// - App Store apps run `mas upgrade` when mas is installed, otherwise open on their App Store page
///   (macOS has no supported way for another app to install App Store updates);
/// - the rest open, so their own updater installs it.
/// An app that is open is asked to quit first (it can still ask to save) and opened again after.
@MainActor @Observable
final class UpdateInstaller {
    enum State: Equatable {
        case working(String, Double?)
        /// Installed by Macnolia. `oldCopy` is the previous version in the Trash.
        case installed(String, oldCopy: URL?)
        /// Handed to the App Store or the app's own updater.
        case handedOff(String)
        case failed(String)

        var isWorking: Bool { if case .working = self { true } else { false } }
    }

    private(set) var states: [String: State] = [:]
    /// The real Trash and real downloads, except in a Debug fixture run (`--updater-fixture=`).
    var trasher: Trasher = SystemTrash()
    var stager = SparkleStager()
    /// Called after an app's files changed, so the list can read the new version.
    var onChange: (@MainActor (InstalledApp) -> Void)?

    var busy: Bool { states.values.contains { $0.isWorking } }

    func route(_ app: InstalledApp, _ info: UpdateInfo) -> UpdateRoute {
        UpdateRouting.route(for: app, info: info, edKey: UpdateRouting.edKey(appPath: app.path))
    }

    /// The button title for an app's update.
    func verb(_ app: InstalledApp, _ info: UpdateInfo) -> String {
        switch route(app, info) {
        case .install, .homebrew: isRunning(app) ? "Quit & Update" : "Update"
        case .appStore: UpdateRouting.mas != nil && info.storeID != nil ? "Update" : "Update in App Store"
        case .openApp: "Open to Update"
        }
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
            .contains { $0.bundleURL?.standardizedFileURL.path == URL(fileURLWithPath: app.path).standardizedFileURL.path }
    }

    /// Runs one update. Returns how it ended, for the Update All result screen.
    @discardableResult
    func update(_ app: InstalledApp, _ info: UpdateInfo) async -> ActionOutcome {
        if states[app.path]?.isWorking == true { return .skipped("already updating") }
        let outcome: ActionOutcome
        switch route(app, info) {
        case .install(let download): outcome = await installSparkle(app, info, download)
        case .homebrew(let token): outcome = await brewUpgrade(app, token)
        case .appStore(let id, let url): outcome = await appStore(app, id: id, url: url)
        case .openApp:
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: .init(), completionHandler: nil)
            set(app, .handedOff("Opened. \(app.name)'s own updater takes it from here."))
            outcome = .done("Opened, its own updater takes over")
        }
        return outcome
    }

    // MARK: Sparkle

    private func installSparkle(_ app: InstalledApp, _ info: UpdateInfo, _ download: UpdateDownload) async -> ActionOutcome {
        guard let key = UpdateRouting.edKey(appPath: app.path) else { return fail(app, "\(app.name) has no signing key to check against.") }
        set(app, .working("Downloading…", 0))
        let path = app.path
        let stager = self.stager
        let staged: StagedUpdate
        do {
            staged = try await stager.stage(app, download, edKey: key) { [weak self] step in
                Task { @MainActor in self?.show(step, path: path) }
            }
        } catch {
            return fail(app, (error as? UpdateFailure)?.message ?? "The update could not be prepared.")
        }
        let wasRunning = isRunning(app)
        if wasRunning {
            set(app, .working("Asking \(app.name) to quit…", nil))
            guard await quit(app) else { return fail(app, "\(app.name) is still open. Quit it, then click Update again.") }
        }
        set(app, .working("Installing…", nil))
        let installed = URL(fileURLWithPath: app.path)
        let oldCopy: URL
        let trasher = self.trasher
        do {
            oldCopy = try await Task.detached { try AppSwap.install(staged.app, replacing: installed, trasher: trasher) }.value
        } catch {
            if wasRunning { relaunch(app) }
            return fail(app, (error as? AppSwap.Failure)?.description ?? "The update could not be installed.")
        }
        if wasRunning { relaunch(app) }
        Stats.shared.record(.appUpdated, module: "updater")
        set(app, .installed("Updated to \(staged.version). The old version is in the Trash.", oldCopy: oldCopy))
        onChange?(app)
        return .done("Updated to \(staged.version)")
    }

    private func show(_ step: StageStep, path: String) {
        guard states[path]?.isWorking == true else { return }
        switch step {
        case .downloading(let f): states[path] = .working("Downloading…", f)
        case .verifying: states[path] = .working("Checking the signature…", nil)
        case .unpacking: states[path] = .working("Unpacking…", nil)
        case .checking: states[path] = .working("Checking the new copy…", nil)
        }
    }

    /// Puts the version from before the update back, and the updated copy in the Trash.
    func putBack(_ app: InstalledApp) {
        guard case .installed(_, let old?) = states[app.path] else { return }
        let installed = URL(fileURLWithPath: app.path)
        let trasher = self.trasher
        Task {
            if isRunning(app) {
                guard await quit(app) else { set(app, .failed("Quit \(app.name), then put the old version back.")); return }
            }
            do {
                try await Task.detached { try AppSwap.putBack(trashedOld: old, installed: installed, trasher: trasher) }.value
                Stats.shared.record(.putBack, count: 1, module: "updater")
                set(app, .handedOff("The previous version is back. The update is in the Trash."))
                onChange?(app)
            } catch {
                set(app, .failed((error as? AppSwap.Failure)?.description ?? "The old version could not be put back."))
            }
        }
    }

    // MARK: Homebrew

    private func brewUpgrade(_ app: InstalledApp, _ token: String) async -> ActionOutcome {
        guard let brew = Homebrew.executable else { return fail(app, "Homebrew is not installed any more.") }
        let wasRunning = isRunning(app)
        if wasRunning {
            set(app, .working("Asking \(app.name) to quit…", nil))
            guard await quit(app) else { return fail(app, "\(app.name) is still open. Quit it, then click Update again.") }
        }
        set(app, .working("Homebrew is updating…", nil))
        let path = app.path
        let env = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"]
        do {
            _ = try await CommandRunner(timeout: .seconds(900)).runUpdate(brew, ["upgrade", "--cask", token], staging: "/", environment: env) { [weak self] line in
                let short = Self.brewLine(line)
                guard let short else { return }
                Task { @MainActor in
                    if self?.states[path]?.isWorking == true { self?.states[path] = .working(short, nil) }
                }
            }
        } catch {
            if wasRunning { relaunch(app) }
            let text = "\(error)"
            if text.contains("sudo") || text.lowercased().contains("password") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Homebrew.upgradeCommand(token: token), forType: .string)
                return fail(app, "Homebrew needs your password for this one. The command is on your clipboard: paste it in Terminal.")
            }
            return fail(app, "Homebrew could not update \(app.name).")
        }
        if wasRunning { relaunch(app) }
        Stats.shared.record(.appUpdated, module: "updater")
        set(app, .installed("Updated by Homebrew.", oldCopy: nil))
        onChange?(app)
        return .done("Updated by Homebrew")
    }

    /// A short, readable status from one brew output line.
    nonisolated static func brewLine(_ line: String) -> String? {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("==> Downloading") { return "Downloading…" }
        if l.hasPrefix("==> Upgrading") { return "Upgrading…" }
        if l.hasPrefix("==> Moving") || l.hasPrefix("==> Installing") { return "Installing…" }
        if l.hasPrefix("==> Purging") || l.hasPrefix("==> Backing") || l.hasPrefix("==> Removing") { return "Finishing…" }
        return nil
    }

    // MARK: App Store

    private func appStore(_ app: InstalledApp, id: Int64?, url: String?) async -> ActionOutcome {
        if let mas = UpdateRouting.mas, let id {
            set(app, .working("The App Store is updating…", nil))
            do {
                _ = try await CommandRunner(timeout: .seconds(900)).runUpdate(mas, ["upgrade", String(id)], staging: "/")
                Stats.shared.record(.appUpdated, module: "updater")
                set(app, .installed("Updated through the App Store.", oldCopy: nil))
                onChange?(app)
                return .done("Updated through the App Store")
            } catch {
                // mas can need an administrator or a signed-in App Store; the page always works.
            }
        }
        let target = url.flatMap { URL(string: $0.replacingOccurrences(of: "https://", with: "macappstore://")) }
            ?? URL(string: "macappstore://showUpdatesPage")
        if let target { NSWorkspace.shared.open(target) }
        set(app, .handedOff("Opened on its App Store page: click Update there."))
        return .done("Waiting in the App Store")
    }

    // MARK: Helpers

    private func quit(_ app: InstalledApp) async -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
        running.forEach { $0.terminate() }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            if !isRunning(app) { return true }
        }
        return false
    }

    private func relaunch(_ app: InstalledApp) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: config, completionHandler: nil)
    }

    private func set(_ app: InstalledApp, _ state: State) {
        animate(.smooth) { states[app.path] = state }
        // An update swaps app copies (the old one to the Trash, or back): read free space again.
        if !state.isWorking { DiskChange.post() }
    }

    private func fail(_ app: InstalledApp, _ message: String) -> ActionOutcome {
        set(app, .failed(message))
        return .skipped(message)
    }

    func clear() { states = states.filter { $0.value.isWorking } }
}
