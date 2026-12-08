import Foundation

// Update checks. Read-only: nothing is downloaded but feeds and lookups. Installing is in
// AppUpdater.swift and runs only from the user's click. Release notes are kept as plain text
// and as HTML that is sanitized (NotesHTML) before the scriptless notes view shows it.

// MARK: Versions

public enum AppVersion {
    private enum Part: Equatable {
        case number(UInt64)
        case text(String)
        case separator
    }

    private static func parts(_ s: String) -> [Part] {
        var out: [Part] = []
        var current = ""
        var kind = 0  // 1 digits, 2 letters
        func flush() {
            guard !current.isEmpty else { return }
            out.append(kind == 1 ? .number(UInt64(current.prefix(18)) ?? 0) : .text(current.lowercased()))
            current = ""
        }
        for ch in s.trimmingCharacters(in: .whitespaces) {
            let k = ch.isASCII && ch.isNumber ? 1 : (ch.isLetter ? 2 : 0)
            if k == 0 {
                flush()
                out.append(.separator)
                kind = 0
                continue
            }
            if k != kind { flush(); kind = k }
            current.append(ch)
        }
        flush()
        return out
    }

    /// Compares like Sparkle: numbers numerically, "1.0b2" before "1.0", "1.0.1" after "1.0".
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = parts(a), pb = parts(b)
        let n = min(pa.count, pb.count)
        for i in 0..<n {
            switch (pa[i], pb[i]) {
            case let (.number(x), .number(y)):
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
            case let (.text(x), .text(y)):
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
            case (.separator, .separator):
                continue
            case (.number, _): return .orderedDescending   // 1.0.1 > 1.0b
            case (_, .number): return .orderedAscending
            case (.text, .separator): return .orderedAscending  // 1.0b < 1.0.
            case (.separator, .text): return .orderedDescending
            }
        }
        if pa.count == pb.count { return .orderedSame }
        // The longer one is newer, unless what is left starts with text (a pre-release tag).
        let rest = pa.count > pb.count ? pa[n...] : pb[n...]
        let longerIsNewer = !(rest.first { $0 != .separator }.map { if case .text = $0 { true } else { false } } ?? false)
        let aIsLonger = pa.count > pb.count
        if rest.allSatisfy({ $0 == .separator || $0 == .number(0) }) { return .orderedSame }
        return (aIsLonger == longerIsNewer) ? .orderedDescending : .orderedAscending
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }
}

// MARK: Appcast

public struct AppcastItem: Sendable, Hashable {
    public var title: String?
    /// sparkle:version: the build number, compared with CFBundleVersion.
    public var version: String?
    /// sparkle:shortVersionString: the version people see.
    public var shortVersion: String?
    public var releaseNotes: String?
    public var releaseNotesLink: String?
    public var length: Int64?
    public var minimumSystemVersion: String?
    public var channel: String?
    public var os: String?
    /// The full download (never a delta), its EdDSA signature and how Sparkle installs it.
    public var enclosureURL: String?
    public var edSignature: String?
    /// "package" or "interactive-package" for .pkg installers, which need an admin password.
    public var installationType: String?
    /// The release notes as the feed wrote them (HTML), kept for the sanitized rich view.
    public var notesHTML: String?

    public var displayVersion: String { shortVersion ?? version ?? "?" }
}

public enum AppcastError: Error, Equatable {
    case tooLarge, unsafeMarkup, notAnAppcast, malformed
}

public enum AppcastParser {
    public static let maxBytes = 5_000_000

    /// Parses a Sparkle appcast. Refuses documents with a DOCTYPE or entity declarations
    /// (entity-expansion attacks) and anything larger than 5 MB.
    public static func parse(_ data: Data) throws -> [AppcastItem] {
        guard data.count <= maxBytes else { throw AppcastError.tooLarge }
        let head = String(decoding: data.prefix(64_000), as: UTF8.self).lowercased()
        if head.contains("<!doctype") || head.contains("<!entity") { throw AppcastError.unsafeMarkup }
        let delegate = AppcastDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else { throw AppcastError.malformed }
        guard delegate.sawRSS else { throw AppcastError.notAnAppcast }
        return delegate.items
    }

    /// The newest item this Mac can run, skipping beta channels and other platforms.
    public static func best(_ items: [AppcastItem], systemVersion: String = currentSystemVersion) -> AppcastItem? {
        items
            .filter { $0.channel == nil && ($0.os == nil || $0.os == "macos") }
            .filter { item in item.minimumSystemVersion.map { AppVersion.compare($0, systemVersion) != .orderedDescending } ?? true }
            .filter { $0.version != nil || $0.shortVersion != nil }
            .max { a, b in AppVersion.compare(a.version ?? a.shortVersion ?? "", b.version ?? b.shortVersion ?? "") == .orderedAscending }
    }

    public static var currentSystemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}

private final class AppcastDelegate: NSObject, XMLParserDelegate {
    var items: [AppcastItem] = []
    var sawRSS = false
    private var current: AppcastItem?
    private var text = ""
    private var depth = 0
    private var inDeltas = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        depth += 1
        if depth > 64 { parser.abortParsing(); return }
        text = ""
        switch name {
        case "rss": sawRSS = true
        case "item": current = AppcastItem()
        case "sparkle:deltas": inDeltas = true
        case "enclosure":
            // Deltas patch one exact older build; only the full enclosure is ever used.
            guard var item = current, !inDeltas else { return }
            item.version = item.version ?? attributes["sparkle:version"]
            item.shortVersion = item.shortVersion ?? attributes["sparkle:shortVersionString"]
            item.length = attributes["length"].flatMap { Int64($0) }
            item.os = attributes["sparkle:os"]?.lowercased()
            item.enclosureURL = attributes["url"].flatMap { $0.lowercased().hasPrefix("https://") ? $0 : nil }
            item.edSignature = attributes["sparkle:edSignature"]
            item.installationType = attributes["sparkle:installationType"]
            current = item
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if text.count < 200_000 { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if text.count < 200_000 { text += String(decoding: data, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { text = "" }
        if name == "sparkle:deltas" { inDeltas = false }
        guard current != nil else { return }
        switch name {
        case "item":
            if let item = current, items.count < 2_000 { items.append(item) }
            current = nil
        case "title": current?.title = value
        case "sparkle:version": current?.version = value
        case "sparkle:shortVersionString": current?.shortVersion = value
        case "description":
            current?.releaseNotes = PlainText.from(html: value)
            current?.notesHTML = value.isEmpty ? nil : value
        case "sparkle:releaseNotesLink": current?.releaseNotesLink = value.hasPrefix("https://") ? value : nil
        case "sparkle:minimumSystemVersion": current?.minimumSystemVersion = value
        case "sparkle:channel": current?.channel = value
        default: break
        }
    }
}

/// Turns release-note HTML into short plain text. Nothing is rendered.
/// Turns release notes HTML into plain text: scripts, styles and every tag removed, entities
/// decoded, list items kept as "• " lines. The result is only ever shown as text, never rendered.
public enum PlainText {
    public static func from(html: String, limit: Int = 6_000) -> String? {
        var s = html
        for (pattern, replacement) in [(#"(?is)<(script|style|head|iframe|object|noscript)[^>]*>.*?</\1>"#, ""),
                                       (#"(?is)<!--.*?-->"#, ""),
                                       (#"(?i)<br\s*/?>|</p>|</li>|</h\d>|</div>|</tr>"#, "\n"),
                                       (#"(?i)<li[^>]*>"#, "• "), (#"<[^>]+>"#, "")] {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: #"[ \t\u{00A0}]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" *\n *"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{2,}"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        return s.count > limit ? String(s.prefix(limit)) + "…" : s
    }

    static func decodeEntities(_ input: String) -> String {
        let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
                                       "rsquo": "\u{2019}", "lsquo": "\u{2018}", "rdquo": "\u{201D}", "ldquo": "\u{201C}",
                                       "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}", "bull": "\u{2022}",
                                       "middot": "\u{00B7}", "copy": "\u{00A9}", "reg": "\u{00AE}", "trade": "\u{2122}"]
        guard let regex = try? NSRegularExpression(pattern: #"&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);"#) else { return input }
        let ns = input as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let body = ns.substring(with: m.range(at: 1))
            var replacement: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                replacement = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if body.hasPrefix("#") {
                replacement = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = named[body.lowercased()]
            }
            out += replacement ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}

// MARK: Results

public struct UpdateInfo: Sendable, Hashable {
    public var available: String
    public var releaseNotes: String?
    public var releaseNotesLink: String?
    public var size: Int64?
    public var storeURL: String?
    /// Release notes HTML from the feed, shown only after `NotesHTML.sanitize`.
    public var notesHTML: String?
    /// The App Store item id (for `mas upgrade`).
    public var storeID: Int64?
    /// The Sparkle download that can be installed in place, when the feed signs it.
    public var download: UpdateDownload?

    public init(available: String, releaseNotes: String? = nil, releaseNotesLink: String? = nil, size: Int64? = nil,
                storeURL: String? = nil, notesHTML: String? = nil, storeID: Int64? = nil, download: UpdateDownload? = nil) {
        self.available = available
        self.releaseNotes = releaseNotes
        self.releaseNotesLink = releaseNotesLink
        self.size = size
        self.storeURL = storeURL
        self.notesHTML = notesHTML
        self.storeID = storeID
        self.download = download
    }
}

/// One signed Sparkle archive: HTTPS address, EdDSA signature and the build it holds.
public struct UpdateDownload: Sendable, Hashable {
    public var url: String
    public var edSignature: String
    public var length: Int64?
    public var build: String?

    public init(url: String, edSignature: String, length: Int64? = nil, build: String? = nil) {
        self.url = url
        self.edSignature = edSignature
        self.length = length
        self.build = build
    }
}

public enum UpdateStatus: Sendable, Hashable {
    case upToDate
    case available(UpdateInfo)
    case cannotCheck(String)

    public var isAvailable: Bool { if case .available = self { true } else { false } }
}

// MARK: Checking

/// Fetches a URL over HTTPS only: no cookies, no cache, no credentials, redirects only to HTTPS,
/// and at most 5 MB.
public final class HTTPSFetcher: NSObject, URLSessionTaskDelegate, Sendable {
    public enum FetchError: Error, Equatable { case notHTTPS, badStatus(Int), tooLarge }

    private let session: URLSession

    public override init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpAdditionalHeaders = ["User-Agent": "Macnolia update check"]
        session = URLSession(configuration: config)
        super.init()
    }

    public func fetch(_ url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else { throw FetchError.notHTTPS }
        let (data, response) = try await session.data(from: url, delegate: self)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FetchError.badStatus(http.statusCode)
        }
        guard data.count <= AppcastParser.maxBytes else { throw FetchError.tooLarge }
        return data
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme?.lowercased() == "https" ? request : nil
    }
}

public struct UpdateChecker: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> Data
    public var fetch: Fetch
    /// The App Store country to ask (prices and availability differ per store).
    public var country: String

    public init(fetch: @escaping Fetch = { try await HTTPSFetcher().fetch($0) },
                country: String = Locale.current.region?.identifier.lowercased() ?? "us") {
        self.fetch = fetch
        self.country = country
    }

    /// Checks one app by its source. `outdatedCasks` comes from `brew outdated` (token →
    /// newest version); a Homebrew app missing from it is up to date.
    public func check(_ app: InstalledApp, outdatedCasks: [String: String]?) async -> UpdateStatus {
        switch app.source {
        case .sparkle(let feed): return await checkSparkle(app, feed: feed)
        case .appStore: return await checkAppStore(app)
        case .homebrew(let token):
            guard let outdated = outdatedCasks else { return .cannotCheck("Homebrew could not be asked") }
            guard let newest = outdated[token] else { return .upToDate }
            return .available(UpdateInfo(available: newest))
        case .setapp: return .cannotCheck("Updated by Setapp")
        case .other:
            return .cannotCheck(app.isSystem ? "Updated with macOS" : "No update feed this app shares")
        }
    }

    public func checkSparkle(_ app: InstalledApp, feed: String) async -> UpdateStatus {
        guard let url = URL(string: feed), url.scheme?.lowercased() == "https" else {
            return .cannotCheck("Its update feed is not HTTPS")
        }
        let data: Data
        do { data = try await fetch(url) } catch { return .cannotCheck("Its update feed did not answer") }
        let items: [AppcastItem]
        do { items = try AppcastParser.parse(data) } catch { return .cannotCheck("Its update feed could not be read") }
        guard let best = AppcastParser.best(items) else { return .cannotCheck("Its update feed lists no version for this Mac") }
        let newer: Bool
        if let v = best.version, !app.build.isEmpty {
            newer = AppVersion.isNewer(v, than: app.build)
        } else if let s = best.shortVersion {
            newer = AppVersion.isNewer(s, than: app.version)
        } else {
            return .cannotCheck("Its update feed has no versions")
        }
        guard newer else { return .upToDate }
        var download: UpdateDownload?
        let package = best.installationType?.contains("package") == true
        if let url = best.enclosureURL, let sig = best.edSignature, !package {
            download = UpdateDownload(url: url, edSignature: sig, length: best.length, build: best.version)
        }
        return .available(UpdateInfo(available: best.displayVersion, releaseNotes: best.releaseNotes,
                                     releaseNotesLink: best.releaseNotesLink, size: best.length,
                                     notesHTML: best.notesHTML, download: download))
    }

    public func checkAppStore(_ app: InstalledApp) async -> UpdateStatus {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [URLQueryItem(name: "bundleId", value: app.bundleID), URLQueryItem(name: "country", value: country),
                        URLQueryItem(name: "entity", value: "macSoftware")]
        guard let url = c.url else { return .cannotCheck("Bad bundle id") }
        let data: Data
        do { data = try await fetch(url) } catch { return .cannotCheck("The App Store did not answer") }
        guard let r = Self.parseLookup(data) else { return .cannotCheck("Not found in this country's App Store") }
        guard AppVersion.isNewer(r.available, than: app.version) else { return .upToDate }
        if let needs = Self.minimumOS(data), AppVersion.isNewer(needs, than: Self.systemVersion) {
            return .cannotCheck("Version \(r.available) needs macOS \(needs)")
        }
        return .available(r)
    }

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func minimumOS(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (root["results"] as? [[String: Any]])?.first else { return nil }
        return first["minimumOsVersion"] as? String
    }

    static func parseLookup(_ data: Data) -> UpdateInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (root["results"] as? [[String: Any]])?.first,
              let version = first["version"] as? String else { return nil }
        let size = (first["fileSizeBytes"] as? String).flatMap { Int64($0) } ?? (first["fileSizeBytes"] as? NSNumber)?.int64Value
        return UpdateInfo(available: version, releaseNotes: (first["releaseNotes"] as? String).flatMap { PlainText.from(html: $0) },
                          size: size, storeURL: first["trackViewUrl"] as? String,
                          storeID: (first["trackId"] as? NSNumber)?.int64Value)
    }

    /// Parses `brew outdated --cask --greedy-auto-updates --json` into token → newest version.
    public static func parseOutdated(_ json: String) -> [String: String]? {
        guard let start = json.firstIndex(of: "{"),
              let data = String(json[start...]).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = root["casks"] as? [[String: Any]] else { return nil }
        var out: [String: String] = [:]
        for c in casks {
            // "latest" casks have no version to compare, so they are never reported as outdated.
            guard let name = c["name"] as? String, let v = c["current_version"] as? String, v != "latest" else { continue }
            out[name] = String(v.split(separator: ",").first ?? Substring(v))
        }
        return out
    }
}

// MARK: Homebrew (read-only)

public enum Homebrew {
    public static var executable: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Environment that keeps brew from updating itself or sending analytics.
    static let quiet = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1",
                        "HOMEBREW_NO_INSTALL_CLEANUP": "1"]

    /// App bundle name → cask token, from `brew info --cask --json=v2 --installed`.
    public static func installedCasks(runner: CommandRunner = CommandRunner()) async -> [String: String] {
        guard let brew = executable,
              let out = try? await runner.run(brew, ["info", "--cask", "--json=v2", "--installed"], environment: quiet)
        else { return [:] }
        return AppInventory.parseCasks(out)
    }

    /// Token → newest version, from `brew outdated --cask --greedy-auto-updates --json`. Nil when brew is
    /// missing or failed.
    public static func outdatedCasks(runner: CommandRunner = CommandRunner(timeout: .seconds(60))) async -> [String: String]? {
        guard let brew = executable,
              let out = try? await runner.run(brew, ["outdated", "--cask", "--greedy-auto-updates", "--json"], environment: quiet)
        else { return nil }
        return UpdateChecker.parseOutdated(out)
    }

    /// The command a person can paste to upgrade a cask themselves.
    public static func upgradeCommand(token: String) -> String { "brew upgrade --cask \(token)" }
}
