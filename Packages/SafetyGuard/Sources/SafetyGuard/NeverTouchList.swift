import Foundation

/// The never-touch list. Anything matched here can never be suggested or removed,
/// whatever a rule says. Keep it conservative: adding an entry is always safe,
/// removing one needs a test that shows why.
enum NeverTouchList {
    /// Folders that must never be removed themselves, though some of their
    /// children may be (e.g. `~/Library/Caches` itself is protected, `~/Library/Caches/com.foo` is not).
    static let systemContainers: [String] = [
        "/", "/Users", "/Library", "/Applications", "/private", "/private/var", "/private/tmp",
        "/opt", "/opt/homebrew", "/Volumes", "/usr/local",
        "/Library/Caches", "/Library/Developer", "/Library/Developer/CoreSimulator",
        "/Library/Application Support", "/private/var/folders",
    ]

    static let homeContainers: [String] = [
        "", "Library", "Library/Caches", "Library/Application Support", "Library/Containers",
        "Library/Group Containers", "Library/Developer", "Library/Developer/Xcode",
        "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator",
        "Library/Developer/CoreSimulator/Devices", "Library/Logs", "Library/Saved Application State",
        "Applications", ".Trash", ".cache", ".npm", ".nvm", ".local", ".local/share",
        "Developer", "Codex projects", "go", ".cargo", ".gradle",
    ]

    /// System locations protected with everything inside them.
    static let systemTrees: [String] = [
        "/System", "/bin", "/sbin", "/usr", "/dev", "/.vol", "/Network",
        "/private/etc", "/private/var/db", "/private/var/root", "/private/var/protected",
        "/private/var/vm", "/private/var/audit", "/private/var/mobile",
        "/Library/Keychains", "/Library/Security", "/Library/Apple", "/Library/Preferences",
        "/Library/Application Support/com.apple.TCC", "/Library/LaunchDaemons", "/Library/LaunchAgents",
        "/Library/Extensions", "/Library/SystemExtensions", "/Library/Frameworks",
        "/Library/Managed Preferences", "/Library/Receipts",
        "/Applications/Utilities",
    ]

    /// Home locations protected with everything inside them: the user's own files,
    /// credentials, conversations and app databases.
    static let homeTrees: [String] = [
        // The user's own files.
        "Documents", "Desktop", "Pictures", "Movies", "Music", "Downloads", "Public", "Sites",
        "Library/Mobile Documents", "Library/CloudStorage",
        // Credentials and identity.
        "Library/Keychains", "Library/Accounts", "Library/IdentityServices", "Library/Passes",
        ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".config", ".password-store",
        ".1password", ".gem/credentials", ".mcp-auth", ".local/share/keyrings", ".supabase",
        ".railway", ".convex", "Enable banking certificate",
        // Macnolia's own cleaning receipts (what was moved to the Trash, for Put Back).
        "Library/Application Support/Macnolia",
        // Shell and tool configuration.
        ".zshrc", ".zprofile", ".zsh_history", ".zsh_sessions", ".bashrc", ".bash_profile",
        ".bash_history", ".profile", ".gitconfig", ".claude.json", ".claude.json.backup",
        // Apple app data.
        "Library/Mail", "Library/Messages", "Library/Safari", "Library/Cookies", "Library/Calendars",
        "Library/Reminders", "Library/HomeKit", "Library/Sharing", "Library/Shortcuts", "Library/Biome",
        "Library/Suggestions", "Library/PersonalizationPortrait", "Library/Preferences",
        "Library/Autosave Information", "Library/Daemon Containers", "Library/Finance",
        "Library/Group Containers/group.com.apple.notes", "Library/Group Containers/group.com.apple.reminders",
        "Library/Containers/com.apple.Notes", "Library/Containers/com.apple.mail",
        "Library/Containers/com.apple.Safari", "Library/Containers/com.apple.MobileSMS",
        "Library/Containers/com.apple.photolibraryd", "Library/Containers/com.apple.Photos",
        "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
        "Library/Application Support/CallHistoryTransactions", "Library/Application Support/com.apple.TCC",
        "Library/Application Support/MobileSync", "Library/Application Support/Knowledge",
        "Library/Application Support/com.apple.sharedfilelist", "Library/Application Support/FileProvider",
        "Library/Application Support/CloudDocs",
        // Browser profiles (their caches live in ~/Library/Caches and are not covered here).
        "Library/Application Support/Google/Chrome", "Library/Application Support/Google/Chrome Beta",
        "Library/Application Support/Google/Chrome Canary", "Library/Application Support/Chromium",
        "Library/Application Support/BraveSoftware", "Library/Application Support/Microsoft Edge",
        "Library/Application Support/Firefox", "Library/Application Support/Arc",
        "Library/Application Support/Vivaldi", "Library/Application Support/com.operasoftware.Opera",
        "Library/Application Support/Zen", "Library/Application Support/Orion",
        "Library/Application Support/com.kagi.kagimacOS", "Library/Application Support/Dia",
        "Library/Application Support/Swivel", "Library/Application Support/Aside",
        "Library/Application Support/com.openai.atlas", "Library/Application Support/Comet",
        // AI tools: conversations, settings and logins.
        ".claude/projects", ".claude/CLAUDE.md", ".claude/settings.json", ".claude/settings.local.json",
        ".claude/.credentials.json", ".claude/agents", ".claude/commands", ".claude/skills",
        ".claude/plugins", ".claude/todos", ".claude/memory", ".claude/history.jsonl", ".claude/file-history",
        ".claude/sessions", ".claude/plans", ".claude/shell-snapshots", ".claude/session-env", ".claude/uploads",
        ".claude/backups", ".claude-session-sync-backups", ".claude-server-commander",
        ".codex/sessions", ".codex/archived_sessions", ".codex/auth.json", ".codex/config.toml", ".codex/AGENTS.md",
        ".codex/history.jsonl", ".codex/session_index.jsonl", ".codex/memories", ".codex/memories_v2",
        ".codex/generated_images", ".codex/attachments", ".codex/dictation-history", ".codex/automations",
        ".codex/skills", ".codex/chatgpt-meetings", ".codex/visualizations",
        "Library/Application Support/com.openai.chat", "Library/Application Support/ChatGPT",
        ".cursor/projects", ".cursor/chats", ".gemini/tmp", ".copilot/history-session-state",
        ".gemini/settings.json", ".gemini/oauth_creds.json",
    ]

    /// Any path component with one of these names is protected, wherever it sits.
    /// These are where Electron and Chromium apps keep logins and conversations.
    static let protectedComponentNames: Set<String> = [
        ".git", "local storage", "indexeddb", "session storage", "webstorage", "cookies",
        "cookies-journal", "login data", "login data-journal", "web data", "local state",
        "databases", "globalstorage", "keychains",
    ]

    /// File names that are credentials wherever they are.
    static let credentialNames: Set<String> = [
        ".env", ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".pgpass", ".htpasswd",
        "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", "known_hosts", "authorized_keys",
        "credentials", "credentials.json", "auth.json", "token.json", "secrets.json",
        "service-account.json", "wallet.dat",
    ]

    static let credentialPrefixes: [String] = [".env.", "id_rsa", "id_ed25519", "id_ecdsa"]

    static let credentialExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "keychain", "keychain-db", "kdbx", "agilekeychain", "opvault",
        "gpg", "ovpn", "mobileprovision", "provisionprofile", "jks", "keystore",
    ]

    /// Databases are usually someone's data. Protected everywhere except the
    /// cache roots below, where apps keep throwaway databases.
    static let databaseExtensions: Set<String> = [
        "sqlite", "sqlite3", "sqlite-wal", "sqlite-shm", "db", "db-wal", "db-shm", "realm",
        "vscdb", "storedata", "sqlitedb",
    ]

    /// User libraries and project bundles: protected wherever they are, with their contents.
    static let userBundleExtensions: Set<String> = [
        "photoslibrary", "photolibrary", "aplibrary", "fcpbundle", "imovielibrary", "logicx",
        "band", "musiclibrary", "tvlibrary", "lrcat", "rtfd", "pages", "numbers",
        "sketch", "fig",
    ]

    /// Under these roots a database file is cache, not data.
    static let databaseExemptHomeRoots: [String] = [
        "Library/Caches", "Library/Developer/Xcode/DerivedData",
    ]
    static let databaseExemptSystemRoots: [String] = ["/Library/Caches"]

    /// Sandboxed apps keep their caches in their own container:
    /// `~/Library/Containers/<id>/Data/Library/Caches`. A database there is cache too.
    /// Only that folder of each container; the rest of a container is data.
    static let containerCachesParent = "Library/Containers"
    static let containerCachesInside = ["data", "library", "caches"]
}
