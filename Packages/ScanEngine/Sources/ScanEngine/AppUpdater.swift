import CryptoKit
import Foundation
import Security

// Installing updates, only from a click on Update. This file downloads and checks; it never
// replaces or removes anything. Swapping the app (old copy to the Trash, new copy in place,
// Put Back) is RemovalService's AppSwap.
//
// A Sparkle update is installed only when every check passes:
//   1. the archive came over HTTPS and its EdDSA signature matches the app's own SUPublicEDKey,
//   2. it unpacks (zip, tar or dmg) to exactly one app with the same bundle id,
//   3. that app is newer than the installed one,
//   4. its code signature is valid and made by the same team as the installed app,
//   5. Gatekeeper accepts it (notarized or otherwise allowed on this Mac).
// Anything else falls back to the app's own updater.

// MARK: Routes

/// How one update is installed.
public enum UpdateRoute: Sendable, Hashable {
    /// Downloaded, checked and swapped in by Macnolia.
    case install(UpdateDownload)
    /// `brew upgrade --cask token`.
    case homebrew(token: String)
    /// `mas upgrade id` when mas is installed, otherwise the App Store page for the app.
    case appStore(id: Int64?, url: String?)
    /// Opened so its own updater installs it (pkg installers, unsigned feeds, no EdDSA key).
    case openApp
}

public enum UpdateRouting {
    public static func route(for app: InstalledApp, info: UpdateInfo, edKey: String?) -> UpdateRoute {
        switch app.source {
        case .homebrew(let token): return .homebrew(token: token)
        case .appStore: return .appStore(id: info.storeID, url: info.storeURL)
        case .sparkle:
            if let download = info.download, edKey != nil { return .install(download) }
            return .openApp
        case .setapp, .other: return .openApp
        }
    }

    /// The app's SUPublicEDKey (base64 Ed25519 public key), read from its Info.plist.
    public static func edKey(appPath: String) -> String? {
        let plist = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let key = dict["SUPublicEDKey"] as? String,
              let raw = Data(base64Encoded: key.trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 32
        else { return nil }
        return key
    }

    public static var mas: String? {
        ["/opt/homebrew/bin/mas", "/usr/local/bin/mas"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

// MARK: Errors

public struct UpdateFailure: Error, Equatable, CustomStringConvertible, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

// MARK: Checks

public enum UpdateChecks {
    /// Sparkle's EdDSA check: an Ed25519 signature over the whole archive.
    public static func edSignatureIsValid(file: URL, signature: String, publicKey: String) -> Bool {
        guard let keyData = Data(base64Encoded: publicKey.trimmingCharacters(in: .whitespacesAndNewlines)),
              let sigData = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return key.isValidSignature(sigData, for: data)
    }

    public struct CodeSignature: Sendable, Equatable {
        public var valid: Bool
        public var teamID: String?
    }

    /// Validates the bundle's code signature strictly (all architectures, nested code) and reads its team.
    public static func codeSignature(of url: URL) -> CodeSignature {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            return CodeSignature(valid: false, teamID: nil)
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let valid = SecStaticCodeCheckValidityWithErrors(code, flags, nil, nil) == errSecSuccess
        var info: CFDictionary?
        var team: String?
        if SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
           let dict = info as? [String: Any] {
            team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        }
        return CodeSignature(valid: valid, teamID: team)
    }

    /// The new copy must come from the same developer. An installed app with a team needs the
    /// same team; an unsigned or ad-hoc installed app accepts only an equally team-less update
    /// (its EdDSA key is then the only proof, as in Sparkle).
    public static func teamsMatch(installed: String?, new: String?) -> Bool {
        installed == new
    }

    /// Info.plist facts of a bundle.
    public static func bundleInfo(_ url: URL) -> (id: String, version: String, build: String)? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = dict["CFBundleIdentifier"] as? String else { return nil }
        return (id, dict["CFBundleShortVersionString"] as? String ?? "", dict["CFBundleVersion"] as? String ?? "")
    }
}

// MARK: Staging

/// A checked update, unpacked in the staging folder and ready to swap in.
public struct StagedUpdate: Sendable, Equatable {
    public var app: URL
    public var version: String
    public var build: String
}

public enum StageStep: Sendable, Equatable {
    case downloading(Double?)
    case verifying
    case unpacking
    case checking
}

public struct SparkleStager: Sendable {
    public typealias Download = @Sendable (_ from: URL, _ to: URL, _ progress: @escaping @Sendable (Double?) -> Void) async throws -> Void

    public var download: Download
    public var runner: CommandRunner
    /// Asks Gatekeeper too. Off only in tests, whose fixture apps are ad-hoc signed.
    public var requireGatekeeper: Bool
    public var stagingRoot: URL
    public static let maxBytes: Int64 = 4_000_000_000

    public init(download: @escaping Download = FileDownloader.download, runner: CommandRunner = CommandRunner(timeout: .seconds(300)),
                requireGatekeeper: Bool = true,
                stagingRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("Macnolia-Updates", isDirectory: true)) {
        self.download = download
        self.runner = runner
        self.requireGatekeeper = requireGatekeeper
        self.stagingRoot = stagingRoot.standardizedFileURL
    }

    public func stage(_ app: InstalledApp, _ update: UpdateDownload, edKey: String,
                      step: @escaping @Sendable (StageStep) -> Void = { _ in }) async throws -> StagedUpdate {
        guard let url = URL(string: update.url) else { throw UpdateFailure("The download address is not valid.") }
        let folder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Self.archiveName(url)
        let archive = folder.appendingPathComponent(name)

        step(.downloading(nil))
        do { try await download(url, archive) { step(.downloading($0)) } } catch let f as UpdateFailure { throw f } catch {
            throw UpdateFailure("The download did not finish.")
        }

        step(.verifying)
        guard UpdateChecks.edSignatureIsValid(file: archive, signature: update.edSignature, publicKey: edKey) else {
            throw UpdateFailure("The download's signature does not match \(app.name)'s key, so it was not installed.")
        }

        step(.unpacking)
        let out = folder.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await unpack(archive, into: out, folder: folder)

        step(.checking)
        let candidates = Self.apps(in: out).filter { UpdateChecks.bundleInfo($0)?.id == app.bundleID }
        guard candidates.count == 1, let newApp = candidates.first, let info = UpdateChecks.bundleInfo(newApp) else {
            throw UpdateFailure(candidates.isEmpty ? "The download has no copy of \(app.name)." : "The download has more than one copy of \(app.name).")
        }
        let newer = !info.build.isEmpty && !app.build.isEmpty
            ? AppVersion.isNewer(info.build, than: app.build)
            : AppVersion.isNewer(info.version, than: app.version)
        guard newer else { throw UpdateFailure("The download is not newer than the installed \(app.displayVersion).") }
        let installed = UpdateChecks.codeSignature(of: URL(fileURLWithPath: app.path))
        let candidate = UpdateChecks.codeSignature(of: newApp)
        guard candidate.valid else { throw UpdateFailure("The new copy's code signature is broken, so it was not installed.") }
        guard UpdateChecks.teamsMatch(installed: installed.teamID, new: candidate.teamID) else {
            throw UpdateFailure("The new copy is signed by a different developer, so it was not installed.")
        }
        if requireGatekeeper {
            do { _ = try await runner.runUpdate("/usr/sbin/spctl", ["--assess", "--type", "execute", newApp.path], staging: stagingRoot.path) } catch {
                throw UpdateFailure("macOS Gatekeeper does not accept the new copy, so it was not installed.")
            }
        }
        return StagedUpdate(app: newApp, version: info.version, build: info.build)
    }

    static func archiveName(_ url: URL) -> String {
        let last = url.lastPathComponent.replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "_", options: .regularExpression)
        return last.isEmpty || last.hasPrefix(".") ? "update.zip" : last
    }

    private func unpack(_ archive: URL, into out: URL, folder: URL) async throws {
        let lower = archive.lastPathComponent.lowercased()
        let staging = stagingRoot.path
        do {
            if lower.hasSuffix(".zip") {
                _ = try await runner.runUpdate("/usr/bin/ditto", ["-x", "-k", archive.path, out.path], staging: staging)
            } else if [".tar.xz", ".tar.gz", ".tgz", ".tar.bz2", ".tbz", ".tar"].contains(where: lower.hasSuffix) {
                _ = try await runner.runUpdate("/usr/bin/tar", ["-xf", archive.path, "-C", out.path], staging: staging)
            } else if lower.hasSuffix(".dmg") {
                let mount = folder.appendingPathComponent("mount", isDirectory: true)
                _ = try await runner.runUpdate("/usr/bin/hdiutil",
                                               ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, archive.path],
                                               staging: staging)
                var copyError: Error?
                do {
                    for app in Self.apps(in: mount, depth: 1) {
                        _ = try await runner.runUpdate("/usr/bin/ditto", [app.path, out.appendingPathComponent(app.lastPathComponent).path],
                                                       staging: staging)
                    }
                } catch { copyError = error }
                _ = try? await runner.runUpdate("/usr/bin/hdiutil", ["detach", "-force", mount.path], staging: staging)
                if let copyError { throw copyError }
            } else {
                throw UpdateFailure("This kind of download (\(archive.pathExtension)) is installed by the app's own updater.")
            }
        } catch let f as UpdateFailure { throw f } catch {
            throw UpdateFailure("The download could not be unpacked.")
        }
    }

    /// App bundles at most `depth` folders down, never inside another app.
    static func apps(in folder: URL, depth: Int = 2) -> [URL] {
        guard depth >= 0, let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                                                   options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for item in items {
            if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            if item.pathExtension == "app" { out.append(item) } else if depth > 0 { out += apps(in: item, depth: depth - 1) }
        }
        return out
    }
}

// MARK: Downloading

/// Streams an HTTPS download to a file: no cookies, no cache, HTTPS redirects only, at most 4 GB.
public final class FileDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var expected: Int64?
    private var received: Int64 = 0
    private var progress: (@Sendable (Double?) -> Void)?
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?

    public static let download: SparkleStager.Download = { from, to, progress in
        try await FileDownloader().run(from, to: to, progress: progress)
    }

    func run(_ url: URL, to file: URL, progress: @escaping @Sendable (Double?) -> Void) async throws {
        guard url.scheme?.lowercased() == "https" else { throw UpdateFailure("Updates are only downloaded over HTTPS.") }
        try Data().write(to: file)
        handle = try FileHandle(forWritingTo: file)
        self.progress = progress
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        config.httpAdditionalHeaders = ["User-Agent": "Macnolia updater"]
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.withLock { continuation = c }
                session.dataTask(with: url).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async
        -> URLSession.ResponseDisposition {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.withLock { failure = UpdateFailure("The download server answered \(http.statusCode).") }
            return .cancel
        }
        lock.withLock { expected = response.expectedContentLength > 0 ? response.expectedContentLength : nil }
        return .allow
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let (fraction, tooBig): (Double?, Bool) = lock.withLock {
            received += Int64(data.count)
            try? handle?.write(contentsOf: data)
            return (expected.map { min(1, Double(received) / Double($0)) }, received > SparkleStager.maxBytes)
        }
        if tooBig {
            lock.withLock { failure = UpdateFailure("The download is larger than 4 GB.") }
            dataTask.cancel()
            return
        }
        progress?(fraction)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme?.lowercased() == "https" ? request : nil
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (c, f): (CheckedContinuation<Void, Error>?, Error?) = lock.withLock {
            try? handle?.close()
            handle = nil
            let c = continuation
            continuation = nil
            return (c, failure ?? error)
        }
        if let f { c?.resume(throwing: f) } else { c?.resume() }
    }
}
