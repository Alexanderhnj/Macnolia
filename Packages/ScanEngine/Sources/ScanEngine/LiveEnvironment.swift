import AppKit
import CleanerCore
import Foundation
import RuleCatalog

extension ScanContext {
    /// The context for this Mac: running apps, installed app names, tool locations
    /// and Xcode's custom DerivedData setting. Reads no file contents.
    public static func live(projectIdleDays: Int? = nil, fullDiskAccess: Bool = false) -> ScanContext {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var running: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier else { continue }
            running[id] = app.localizedName ?? id
        }
        let appName: @Sendable (String) -> String? = { bundleID in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        func tool(_ candidates: [String]) -> String? {
            candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        let custom = UserDefaults(suiteName: "com.apple.dt.Xcode")?.string(forKey: "IDECustomDerivedDataLocation")
        var ctx = ScanContext(
            home: home, runningApps: running, appName: appName, projectIdleDays: projectIdleDays,
            xcrunPath: tool(["/usr/bin/xcrun"]), gitPath: tool(["/usr/bin/git"]),
            dockerPath: tool(["/usr/local/bin/docker", "/opt/homebrew/bin/docker",
                              "/Applications/Docker.app/Contents/Resources/bin/docker"]),
            xcodeCustomDerivedData: custom.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) })
        ctx.fullDiskAccess = fullDiskAccess
        ctx.tempDir = TempUnits.defaultFolder
        ctx.isKnownApp = { RemovedApps.knownOutsideTrash($0) }
        ctx.appForFolder = { appForDataFolder($0, home: home) }
        return ctx
    }

    /// The installed app named like a data folder in Application Support ("Slack" for
    /// Slack.app, "discord" for Discord.app). Looks in the app folders only.
    static func appForDataFolder(_ folder: String, home: URL) -> (id: String, name: String)? {
        let roots = ["/Applications", "/Applications/Utilities", home.appendingPathComponent("Applications").path]
        for root in roots {
            let url = URL(fileURLWithPath: root).appendingPathComponent(folder + ".app")
            guard FileManager.default.fileExists(atPath: url.path), let id = Bundle(url: url)?.bundleIdentifier else { continue }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return (id, name)
        }
        return nil
    }
}
