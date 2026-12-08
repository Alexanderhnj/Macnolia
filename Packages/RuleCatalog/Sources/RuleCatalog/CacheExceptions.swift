import Foundation

/// Caches that do not come back for free, and macOS's own cache folders without a bundle id.
/// Read from `cache-exceptions.json`, where every entry carries its reason.
public struct CacheExceptions: Sendable, Decodable {
    public struct App: Sendable, Decodable, Hashable {
        /// A bundle id, a sandbox container id or an app data folder name.
        public var match: String
        public var reason: String
    }

    public struct SystemName: Sendable, Decodable, Hashable {
        public var name: String
        public var reason: String
    }

    public var apps: [App]
    public var systemNames: [SystemName]

    public init(apps: [App] = [], systemNames: [SystemName] = []) {
        self.apps = apps
        self.systemNames = systemNames
    }

    /// Why this cache is Your call, or nil when it comes back for free. A bundle id matches
    /// itself and its own helpers (`com.foo.app.helper` matches `com.foo.app`). Case is ignored.
    public func reason(for name: String) -> String? {
        let lower = name.lowercased()
        for app in apps {
            let m = app.match.lowercased()
            if lower == m || lower.hasPrefix(m + ".") { return app.reason }
        }
        return nil
    }

    /// Whether macOS keeps this folder in ~/Library/Caches for itself.
    public func isSystemName(_ name: String) -> Bool {
        systemNames.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    public static func decode(_ data: Data) throws -> CacheExceptions {
        let list = try JSONDecoder().decode(CacheExceptions.self, from: data)
        for app in list.apps where app.match.isEmpty || app.reason.isEmpty {
            throw RuleCatalogError.invalidJSON("cache exception \(app.match) needs a match and a reason")
        }
        for name in list.systemNames where name.name.isEmpty || name.reason.isEmpty {
            throw RuleCatalogError.invalidJSON("system cache name \(name.name) needs a reason")
        }
        return list
    }

    /// The list shipped inside the app.
    public static let bundled: CacheExceptions = {
        guard let url = Bundle.module.url(forResource: "cache-exceptions", withExtension: "json"),
              let data = try? Data(contentsOf: url), let list = try? decode(data) else { return CacheExceptions() }
        return list
    }()
}
