<p align="center">
  <img src="docs/images/hero.png" alt="Macnolia, the free and open source cleaner for macOS" width="100%">
</p>

<p align="center">
  <a href="#install"><img src="https://img.shields.io/badge/price-free-2ea44f" alt="Free"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-blue" alt="MIT licence"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-black?logo=apple" alt="Apple silicon and Intel">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
</p>

<p align="center">
  <a href="#what-is-macnolia">What it is</a> ·
  <a href="#what-it-does">What it does</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#safety">Safety</a> ·
  <a href="#install">Install</a> ·
  <a href="#contributing">Contribute</a>
</p>

## What is Macnolia?

Macnolia is a free cleaner for the Mac. Open it and it looks for caches, build output, leftovers and other data that rebuilds itself, shows one number, and gives the space back in one click. What goes and why is one more click away.

It never suggests removing your own files or anything macOS needs. There is no account, no subscription, no tracking and no network traffic except checking for app updates when you ask it to. The whole thing is native Swift and SwiftUI, and every line is here to read.

<table>
  <tr>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screens/scanning-dark.webp"><img src="docs/images/screens/scanning-light.webp" alt="Home while it looks: a magnolia opening over a running number"></picture></td>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screens/home-dark.webp"><img src="docs/images/screens/home-light.webp" alt="Home when it is ready: one number, one Clean button"></picture></td>
  </tr>
  <tr>
    <td><img src="docs/images/screens/list-light.webp" alt="The list of what goes, by category, with a size for each"></td>
    <td><img src="docs/images/screens/done-light.webp" alt="After a clean: how much was freed, what went and what was left alone"></td>
  </tr>
</table>

## Why you might like it

- **Free, for good.** MIT licensed. No trial, no paid tier, no upsell.
- **Nothing to figure out.** It checks your Mac when it opens and ticks only what is safe. One button does the rest.
- **It explains itself.** Every item says what it is, which rule found it and what happens if it goes.
- **Careful by design.** Only data that rebuilds itself is ever ticked for you. Your documents, photos and app data cannot be ticked at all.
- **Nothing leaves your Mac.** Scans stay local. Macnolia has no server.
- **Built for developers too.** Developer Tools clear Xcode, SwiftPM, npm, Docker, simulators, idle projects and finished git worktrees.
- **Runs on older Macs.** One universal app for Apple silicon and Intel, from macOS 15.
- **Stays out of the way.** It can sit in the menu bar without a Dock icon and only speaks up when something needs you.

## What it does

**General mode**

| Module | What it does |
| --- | --- |
| Home | Finds everything that is safe to clear and cleans it in one click: app and browser caches, logs, temporary files, build output, leftovers of apps that are gone |
| Space Map | Shows where the space goes, with a safety mark on every folder |
| Files: Large & Old | Big files you have not opened in a long time. Nothing is ticked for you |
| Files: Duplicates | Byte-identical copies, and photos that look alike. One copy always stays |
| Apps: Uninstall | Removes an app together with the files it left around the system |
| Apps: Updates | Updates apps in one click (Sparkle feeds, Homebrew casks, App Store links) |
| Performance | Memory, startup items and background processes, with Free Up Memory |

**Developer Tools** (always dark, at the bottom of the sidebar)

| Module | What it does |
| --- | --- |
| Dev Clean | One plan for all rebuildable developer data |
| Caches & Toolchains | Xcode, SwiftPM, npm, pip, Homebrew and other tool caches |
| Projects | Removes rebuildable folders (`node_modules`, `.build`, `target`) from idle projects |
| Worktrees | Finished git worktrees with nothing unsaved in them |
| Simulators | Old simulator devices and runtimes, removed through Xcode's own `simctl` |
| Dev Processes | Leftover dev servers and watchers |
| Models | Local AI models and their caches |
| What Grew | What took more space since last time |

**In the menu bar**

The Mac at a glance: health, storage, CPU and memory, with Free Up Memory and a clean one click away. Macnolia can keep watch from here without a Dock icon. It notifies only when something needs you, such as memory staying critical or a lot of junk building up, and it can clean the safe part on a schedule if you switch that on.

## How it works

<p align="center">
  <img src="docs/images/how-it-works.png" alt="Scan, label, you choose, re-check, receipt" width="100%">
</p>

Home looks by itself when you open the app. That only reads your disk, and you can turn it off in Settings. Press Clean and the safe part goes, then you see how much space came back, what went, and what was left alone and why.

<details>
<summary>The full path of a clean</summary>

1. **Rules decide where to look.** Suggestions come from an allowlist of rules kept as JSON in `Packages/RuleCatalog`. Nothing is suggested because it is big or old.
2. **The scan is read-only.** `ScanEngine` measures what the rules point at. It cannot remove anything.
3. **The never-touch list wins.** `SafetyGuard` holds the places that are never offered: documents, photos, keychains, browser profiles, app databases, git repositories and system folders. It overrides every rule.
4. **Each item gets a label.** Safe, Your call or Protected, with the reason shown next to it.
5. **You choose.** Only Safe is ticked for you. Your call you add yourself, and those are listed once more before anything starts. Protected cannot be ticked.
6. **A plan is made and checked again.** Right before removal `RemovalService` checks every item once more. Anything that changed, is in use or belongs to an open app is left alone.
7. **One file removes.** Exactly one source file in the project is allowed to remove files, and a test fails the build if that ever changes.
8. **A receipt is written.** The summary lists what went and what stayed. What went to the Trash can be put back from the summary or from Settings.

</details>

## Safety

Macnolia is built around one rule: only data that rebuilds itself is ever suggested.

| Label | Meaning | Ticked for you |
| --- | --- | --- |
| **Safe** | Rebuilds on its own | Yes |
| **Your call** | Needs a download or a rebuild to come back | No, you tick it yourself |
| **Protected** | Your own files, app data and anything macOS needs | Cannot be ticked |

- Emptying the Trash, a tool's own cleanup command (pnpm, Go, Docker), maintenance tasks and cleaning on a schedule each ask first and show exactly what will happen.
- No file is ever deleted with administrator rights. Two maintenance tasks need root. macOS asks for the password itself and Macnolia never sees it.
- The tests never touch real files. Scans run against a made-up home folder and removals against a made-up Trash.

The full model is in [docs/SAFETY.md](docs/SAFETY.md).

## Install

There is no download yet, so you build Macnolia yourself. It takes a few minutes.

Macnolia runs on macOS 15 or later, on Apple silicon and Intel Macs. That covers most Macs from 2018 on. On macOS 26 and later it uses Liquid Glass; older systems get the same layout with a frosted material instead.

To build it you need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Xcode 26 itself needs a recent Mac, so an app built on one Mac can be copied to an older one.

```bash
brew install xcodegen
```

Then get the code, build a Release copy, install it in `/Applications` and open it:

```bash
git clone https://github.com/Alexanderhnj/Macnolia.git
```

```bash
cd Macnolia && Tools/install.sh --open
```

Out of the box the app is signed to run on your Mac only, so no Apple Developer account is needed.

### Full Disk Access

Without Full Disk Access macOS hides other apps' containers, Mail, Safari data and the Trash from Macnolia, so some modules say "Partial". Granting it is optional and always your own action in System Settings > Privacy & Security > Full Disk Access.

macOS ties Full Disk Access to the signature, so with the default signing you are asked again after each rebuild. To keep permissions across rebuilds, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your own team.

## Develop

```bash
xcodegen generate
```

```bash
open Macnolia.xcodeproj
```

Press Run in Xcode, or build and test from the command line:

```bash
xcodebuild -project Macnolia.xcodeproj -scheme Macnolia build
```

```bash
xcodebuild -project Macnolia.xcodeproj -scheme Macnolia test
```

One package at a time also works, for example `cd Packages/ScanEngine && swift test`. `Tools/clean.sh` lists the build leftovers the tooling made, and `Tools/clean.sh --yes` removes them. `Tools/package.sh` makes a disk image to share, in `dist/`.

Two tests guard the safety model and must stay green: the canary test that keeps personal files out of every scan, and the boundary test that allows file removal in exactly one source file.

### Project layout

```
App/                 The SwiftUI app: screens, stores, the shared action flow
Packages/
  CleanerCore/       Shared types: items, tiers, rules, sizes
  RuleCatalog/       The allowlist of rules, as JSON
  SafetyGuard/       The never-touch list
  ScanEngine/        Scanning, measuring and everything read-only
  RemovalService/    Plans, the re-check, receipts and the only code that removes files
  DesignSystem/      Components, colours, type and the animated backdrops
Config/              Signing settings
Tools/               Install and clean scripts, the icon generator
docs/                Safety model, design notes and the images on this page
```

## Contributing

Bug reports, new rules and fixes are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first, above all the part about safety. To report something that could make Macnolia remove the wrong thing, see [SECURITY.md](SECURITY.md).

## Licence

[MIT](LICENSE)
