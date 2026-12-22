# Contributing to Macnolia

Thanks for helping. Macnolia removes files from people's Macs, so the bar for changes is set by safety first and polish second.

## Getting started

1. Install Xcode 26 or later and XcodeGen (`brew install xcodegen`).
2. Run `xcodegen generate`, open `Macnolia.xcodeproj` and press Run.
3. Run the tests before you open a pull request: `xcodebuild -project Macnolia.xcodeproj -scheme Macnolia test`.

Run `xcodegen generate` again whenever you add or remove a file. The generated project is checked in so the repository opens without extra steps.

## Safety rules for every change

These are not negotiable. A pull request that breaks one is not merged.

- Suggest only data that rebuilds itself. Never suggest documents, photos, mail, messages, keychains, browser profiles, app databases or anything macOS needs.
- Only **Safe** items may be ticked for the user. **Your call** items are never ticked. **Protected** items cannot be ticked.
- Every suggestion comes from a rule in `Packages/RuleCatalog`. Nothing is suggested because it is big or old.
- The never-touch list in `Packages/SafetyGuard` wins over any rule. Do not add exceptions to it without tests that show exactly what the exception lets through and what it still refuses.
- File removal happens in one place: `Packages/RemovalService/Sources/RemovalService/Executor.swift`. Starting a process to remove something happens in one place: `SimulatorRemover.swift`. Tests enforce both. Do not weaken them.
- Each item is checked again right before it goes. New removal paths must use the same re-check and write a receipt.
- Never delete anything with administrator rights, never force an app to quit. Commands the app runs come from fixed lists in the code, never from scan data. Emptying the Trash, tool commands, maintenance and scheduled cleaning ask first (see docs/SAFETY.md).
- Tests must never read or remove real user files. Use the fake home folder and fake Trash helpers in the test targets.

More detail is in [docs/SAFETY.md](docs/SAFETY.md).

## Adding or changing a rule

Rules are JSON files in `Packages/RuleCatalog/Sources/RuleCatalog/Resources/Rules`. Each rule names its owner, its exact paths or a built-in finder, a tier, a plain sentence on why it is safe and what brings it back, and its conditions (owner app not running, minimum age, idle days).

- Add a fixture test for the rule in `Packages/ScanEngine/Tests/ScanEngineTests/RuleFixtureTests.swift`.
- Say in the pull request how you checked that the data rebuilds itself.
- When unsure between Safe and Your call, choose Your call.

## Code style

- Swift 6 with strict concurrency. Debug and Release builds must have no warnings.
- Anything that can make macOS show a permission prompt (other apps' containers, the Trash, Desktop, Documents, Downloads) runs off the main thread with a time limit.
- Comments say why, in plain words.
- User-facing text is short and plain. No jargon, no exclamation marks.

## Design

- Contrast comes first: text is at least 4.5:1 in light and dark. `ContrastTests` guards the tokens.
- Check every screen you touch in light and dark, and in General and Dev mode.
- Every module has the same flow: landing, scan, results, one action, summary. Only Home looks by itself when it opens, and it only reads. No other screen scans until someone asks, and a clean starts with a click or with the schedule someone switched on.
- The design notes are in [docs/DESIGN.md](docs/DESIGN.md). A Debug build has a gallery of every component (`--gallery`).

## Pull requests

- One change per pull request, with a one-line summary and a list of changes.
- Include screenshots for visual changes, in light and dark.
- Say what you tested and on what data.
