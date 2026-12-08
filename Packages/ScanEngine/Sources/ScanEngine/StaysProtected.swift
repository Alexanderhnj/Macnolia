import Foundation

/// What Macnolia never removes, and why, in plain words. Shown in Settings and in the report.
public enum StaysProtected {
    public struct Entry: Sendable, Hashable {
        public let what: String
        public let why: String
    }

    public static let entries: [Entry] = [
        Entry(what: "Passwords, keys and sign-ins", why: "Keychains, SSH keys, .env files and cookies cannot be made again."),
        Entry(what: "Your documents and photos", why: "Old & Large, Duplicates and Space Map send them to the Trash, so you can change your mind."),
        Entry(what: "Code with unpushed work", why: "Commits that exist only on this Mac would be lost."),
        Entry(what: "Data of apps you still use", why: "Their databases and settings stay until you uninstall the app."),
        Entry(what: "Open apps", why: "Their files are in use. Quit the app and it is included."),
        Entry(what: "macOS and other users' files", why: "Removing them needs admin rights, and Macnolia never removes anything that way."),
        Entry(what: "Links and other disks", why: "A link is removed as a link. What it points to stays."),
        Entry(what: "Your Trash", why: "A clean never touches it. Emptying it is its own button and asks first."),
    ]

    /// The report section.
    public static var markdown: String {
        "## What stays protected\n\n" + entries.map { "- **\($0.what).** \($0.why)\n" }.joined()
    }
}
