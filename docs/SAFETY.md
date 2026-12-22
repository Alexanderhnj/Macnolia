# Safety model

Macnolia removes files, so this is the part of the project that matters most. Everything below is enforced in code and guarded by tests.

## What may be suggested

Only data that rebuilds itself: caches, build output, logs, downloaded tool packages, simulators, leftovers of apps that are gone. Never documents, photos, mail, messages, keychains, browser profiles, app databases, git repositories or anything macOS needs.

Your own big or old files appear only in Old & Large Files, Duplicates and Space Map. There, nothing is ticked for you and removal is always your decision.

## Three labels

| Label | Means | Ticked for you |
| --- | --- | --- |
| **Safe** | Rebuilds on its own: caches, build output, old logs. Removing it costs a little time. | Yes |
| **Your call** | Comes back only by downloading or rebuilding, or is your own file. | Never |
| **Protected** | Your data, something macOS or an open app needs, or unsaved work. | Cannot be ticked |

Every item shows its label and a one-line reason.

## Rules are an allowlist

Nothing is suggested because it is big or old. Every suggestion comes from a rule in `Packages/RuleCatalog`: an owner, exact paths or a built-in finder, a tier, why it is safe, what brings it back, and its conditions (the owner app is not running, a minimum age, idle days for projects, git state). No rule, no suggestion.

## The never-touch list wins

`Packages/SafetyGuard` holds the never-touch list: system folders, personal folders, credentials and keys, keychains, browser profiles, app databases, web storage, git repositories, photo and music libraries. If a rule and the never-touch list disagree, the never-touch list wins and the item shows as Protected with the reason.

Narrow, tested exceptions exist where data is known to be cache: databases inside a sandboxed app's own `Caches` folder, package checkouts inside package manager caches and build folders, and the own data folders and preference files of an app that is being uninstalled.

## At removal time

1. **Review.** A confirmation lists every item and its size before anything happens.
2. **Re-check.** Right before each item goes it is checked again: it still exists, is still the same file, still matches its rule, is not protected (links resolved), is on the same volume and holds nothing protected. Anything that changed is left alone.
3. **Running apps.** Items of an open app are left alone. Macnolia can ask an app to quit; it never forces one.
4. **Keep in place.** When a folder holds one protected thing, the rest goes and that thing stays. The summary says what was kept.
5. **Fail closed.** Any error or surprise skips the item and says why.
6. **Receipt.** Every run writes a record of what went where.

## Deleting and the Trash

The setting "When cleaning" (Settings > Cleaning) chooses between **Delete right away**, the default, and **Move to Trash**.

- With Delete right away, items are removed for good after the re-check, so the space comes back at once. They cannot be put back.
- With Move to Trash, Safe items are still removed for good (they rebuild on their own), and everything else goes to the Trash with Put Back. "Free Now" on the summary can then remove what that run put in the Trash, and only that.
- Your own files (Old & Large Files, Duplicates, Space Map picks) always go to the Trash.
- Simulators are removed by Xcode's own `simctl`, never by deleting files, and a booted simulator is left alone.

## When a clean asks first

Home looks through the Mac by itself when the app opens. That only reads: nothing is removed, and nothing goes online. Settings > Scanning turns it off, and Low Power Mode skips it.

- **Clean with only Safe files** starts when you press it. The page has already shown how much, and "See what goes" lists every item with its reason. Turn on "Show the list before every clean" (Settings > Cleaning) to be asked each time.
- **Anything else in the plan** (Your call items, simulators, the Trash, quitting an app, freeing memory, updates) is listed line by line first, and nothing starts until you confirm.
- Whichever way it starts, every item goes through the re-check below and into the receipt.

## Steps that ask first, every time

Four things go beyond removing regenerable files. Each has its own button, shows what it will do before anything happens, and never runs as part of a normal clean.

- **A tool's own cleanup command.** pnpm, Go, Docker and the simulator system cache keep stores that only their own tool can clear safely. "Run…" shows the exact command, and that command is all that runs. The list is fixed in `ToolCleanup.swift` (`pnpm store prune`, `go clean -modcache`, `docker builder prune -f`, `docker image prune -a -f`, `xcrun simctl runtime dyld_shared_cache remove --all`); nothing is built from scan data or typed text, no shell is involved, and the tool is looked up only in its known install folders.
- **Emptying the Trash.** "Empty…" lists what is in your Trash with its size and says it cannot be undone. Only the entries listed at that moment are deleted, each checked again to still sit directly in `~/.Trash`. Trashes on other disks are left alone.
- **Maintenance tasks** (Performance > Maintenance). Rebuilding Quick Look and Launch Services runs as you. Flushing the DNS cache and rebuilding the Spotlight index need root: macOS shows its own administrator dialog, Macnolia never sees or stores the password, and the command text is fixed. No helper is installed and nothing keeps running as root. No file is ever deleted with administrator rights.
- **Cleaning automatically** (Settings > Cleaning, off by default). When switched on it runs daily, weekly or monthly while Macnolia or its menu bar item is open. It takes only Safe items, the ones Home cleans, through the same re-check and receipt as a clean by hand, and tells you what it freed. It never takes Your call items, your own files, simulators, a tool command or the Trash.

## In the background

With the menu bar item on, closing the window leaves Macnolia running in the menu bar without a Dock icon. There it reads free space every five minutes and memory pressure once a minute, and at most once a week runs a read-only scan when the last one is older than that (never in Low Power Mode). It notifies for four things only, each rate-limited: the disk is nearly full, memory has stayed under critical pressure for minutes, several GB of Safe items have built up, or a removed app left files behind. The rules are in `AttentionRules.swift`. Watching never removes anything; only "Cleaning automatically" above does, and only when you switched it on.

## What Macnolia never does

- Delete anything with administrator rights.
- Run a command that is not in the fixed lists above, or one built from what a scan found.
- Follow links out of a folder, cross to another volume, or download iCloud files to measure them.
- Send anything about your files anywhere. The only network calls are update checks in the Updater.

## Tests that guard this

- `CanaryTests`: a catalog-wide scan of a made-up home folder that must never surface a personal file, and a check that no shipping source file calls a file-removal API outside the executor.
- `ExecutorBoundaryTests`: only `Executor.swift` may move or remove files; only `SimulatorRemover.swift` may start a process to remove something.
- A fixture test per rule, and tests for every exception to the never-touch list.

Do not weaken these tests. A change that needs one of them relaxed needs a very good reason and a narrower test in its place.
