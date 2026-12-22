import AppKit
import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

struct SettingsView: View {
    /// `--settings-tab=stats` opens a tab directly (used for screenshots too).
    @State private var tab = AppSettings.args.first { $0.hasPrefix("--settings-tab=") }
        .map { String($0.dropFirst("--settings-tab=".count)) } ?? "general"

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: "general") { GeneralSettings() }
            Tab("Stats", systemImage: "chart.bar.xaxis", value: "stats") { StatsSettings() }
            Tab("Scanning", systemImage: "sparkle.magnifyingglass", value: "scanning") { ScanningSettings() }
            Tab("Dev", systemImage: "chevron.left.forwardslash.chevron.right", value: "dev") { DevSettings() }
            Tab("Ignore List", systemImage: "eye.slash", value: "ignore") { IgnoreSettings() }
            Tab("Privacy", systemImage: "hand.raised", value: "privacy") { PrivacySettings() }
            Tab("About", systemImage: "info.circle", value: "about") { AboutSettings() }
        }
        .frame(width: 600, height: tab == "stats" ? 640 : 440)
        .onAppear { AppSettings.applyAppearance() }
    }
}

private struct GeneralSettings: View {
    /// `--show-protected` opens "What stays protected" (screenshots).
    @State private var showProtected = AppSettings.args.contains("--show-protected")
    @AppStorage(Prefs.showMenuBarItem) private var showMenuBar = true
    @AppStorage(Prefs.notifications) private var notifications = true
    @AppStorage(Prefs.lowDiskThreshold) private var threshold = 0.10
    @AppStorage(Prefs.backgroundEffects) private var effects = ParticleDensity.full.rawValue
    @AppStorage(Prefs.generalEffect) private var generalEffect = GeneralEffect.automatic.rawValue
    @AppStorage(Prefs.devEffect) private var devEffect = DevEffect.automatic.rawValue
    @AppStorage(Prefs.whenCleaning) private var whenCleaning = CleanMode.deleteRightAway.rawValue
    @AppStorage(Prefs.autoClean) private var autoClean = CleanSchedule.off.rawValue
    @AppStorage(Prefs.autoCleanNote) private var autoCleanNote = ""
    @State private var launchAtLogin = LaunchAtLogin.isOn
    @AppStorage(Prefs.confirmEveryClean) private var confirmEvery = false
    @State private var loginError: String?

    private var autoCleanCaption: String {
        guard autoClean != CleanSchedule.off.rawValue else {
            return "Off. Nothing is ever cleaned unless you click Clean."
        }
        var text = "Only Safe items, the same ones Home cleans, each checked again before it goes. Runs while \(AppBrand.displayName) or its menu bar item is open."
        if let last = ScheduledCleaner.lastRun, !autoCleanNote.isEmpty {
            text += " Last run \(last.formatted(.relative(presentation: .named))): \(autoCleanNote)."
        }
        return text
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show in the menu bar", isOn: $showMenuBar)
                Text(showMenuBar ? "Closing the window keeps \(AppBrand.displayName) running in the menu bar, without a Dock icon. Quit from the menu bar panel or with ⌘Q."
                     : "Without the menu bar item, \(AppBrand.displayName) quits when its window closes and nothing runs in the background.")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Start at login, in the menu bar", isOn: Binding(get: { launchAtLogin }, set: { on in
                    do {
                        try LaunchAtLogin.set(on)
                        loginError = nil
                    } catch {
                        loginError = error.localizedDescription
                    }
                    launchAtLogin = LaunchAtLogin.isOn
                }))
                if LaunchAtLogin.needsApproval {
                    Text("macOS needs your approval in System Settings › General › Login Items.").font(.caption).foregroundStyle(.orange)
                }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section("Cleaning") {
                Picker("When cleaning", selection: $whenCleaning) {
                    ForEach(CleanMode.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                Text((CleanMode(rawValue: whenCleaning) ?? .deleteRightAway).note)
                    .font(.caption).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Show the list before every clean", isOn: $confirmEvery)
                Text("Off, Safe files go as soon as you press Clean. The Trash, open apps and anything marked Your call always ask first.")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Clean automatically", selection: $autoClean) {
                    ForEach(CleanSchedule.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                Text(autoCleanCaption)
                    .font(.caption).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("What stays protected", isExpanded: $showProtected) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(StaysProtected.entries, id: \.self) { e in
                            Text("\(Text(e.what).fontWeight(.medium)). \(Text(e.why).foregroundStyle(Palette.secondaryText))")
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 2)
                }
                CleanHistory()
            }
            Section("Appearance") {
                LabeledContent("Background effects") {
                    SegmentedControl("Background effects", selection: $effects,
                                     segments: ParticleDensity.allCases.map { Segment($0.rawValue, $0.rawValue) }, size: .small)
                }
                Text(effectsNote).font(.caption).foregroundStyle(Palette.secondaryText)
                if effects != ParticleDensity.off.rawValue {
                    Picker("Style in General", selection: $generalEffect) {
                        ForEach(GeneralEffect.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Text((GeneralEffect(rawValue: generalEffect) ?? .automatic).note).font(.caption).foregroundStyle(Palette.secondaryText)
                    Picker("Style in Dev", selection: $devEffect) {
                        ForEach(DevEffect.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    // The old Glyphs style is gone; anything unknown becomes Flow.
                    .onAppear { if DevEffect(rawValue: devEffect) == nil { devEffect = DevEffect.automatic.rawValue } }
                    Text((DevEffect(rawValue: devEffect) ?? .automatic).note).font(.caption).foregroundStyle(Palette.secondaryText)
                }
            }
            Section("Notifications") {
                Toggle("Tell me when something needs attention", isOn: $notifications)
                Picker("Disk nearly full below", selection: $threshold) {
                    ForEach(Prefs.thresholdChoices, id: \.self) { Text("\(Int($0 * 100))% free").tag($0) }
                }
                .disabled(!notifications)
                Text("Only four things, each at most once a day: the disk is nearly full, memory has been under pressure for minutes, several GB of safe junk have built up (at most weekly), or a removed app left files behind. \(AppBrand.displayName) checks quietly from the menu bar and never removes anything on its own unless Clean automatically is on.")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    private var effectsNote: String {
        switch ParticleDensity(rawValue: effects) ?? .full {
        case .full: "Pauses when the window is hidden, slows down behind other apps, and stands still with Reduce Motion."
        case .subtle: "Fewer, quieter petals and particles."
        case .off: "Only the slow colours. Uses the least energy."
        }
    }
}

private struct ScanningSettings: View {
    @AppStorage(Prefs.projectIdleDays) private var idleDays = 7
    @AppStorage(Prefs.largeFileThreshold) private var largeFile = 100_000_000
    @AppStorage(Prefs.duplicateMinimum) private var duplicateMinimum = 1 << 20
    @AppStorage(Prefs.scanOnOpen) private var scanOnOpen = true
    @State private var skips = CareStore.skipped

    var body: some View {
        Form {
            Section {
                Toggle("Scan when \(AppBrand.displayName) opens", isOn: $scanOnOpen)
                Text("Only looks, never removes, and nothing goes online. Skipped in Low Power Mode.")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
            }
            Section("Home also offers") {
                ForEach(CarePart.allCases.filter { $0 != .cleanup }) { part in
                    Toggle(isOn: Binding(get: { !skips.contains(part) }, set: { on in
                        if on { skips.remove(part) } else { skips.insert(part) }
                        CareStore.skipped = skips
                    })) {
                        Label(part.title, systemImage: part.symbol)
                    }
                }
                Text("Offered under the files, and only done when you add them.")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
            }
            Section {
                Picker("Project build folders count as idle after", selection: $idleDays) {
                    ForEach(Prefs.idleDayChoices, id: \.self) { Text("\($0) days").tag($0) }
                }
                Text("Build folders of projects you have not touched for this long are suggested in Developer & AI. Active projects are left alone.")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
            }
            Section {
                Picker("Large files start at", selection: $largeFile) {
                    ForEach(Prefs.largeFileChoices, id: \.self) { Text(ByteCount($0).formatted).tag(Int($0)) }
                }
                Picker("Duplicates: compare files from", selection: $duplicateMinimum) {
                    ForEach(Prefs.duplicateChoices, id: \.self) { Text(ByteCount($0).formatted).tag(Int($0)) }
                }
                Text("Used the next time Old & Large Files or Duplicates opens.").font(.caption).foregroundStyle(Palette.secondaryText)
            }
        }
        .formStyle(.grouped)
    }
}

/// Where the Dev modules look for code.
private struct DevSettings: View {
    @State private var extra = DevPrefs.extraRoots.map(\.path)
    @AppStorage(DevPrefs.consentKey) private var includeConsent = false
    private let home = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        Form {
            Section {
                ForEach(DevRoots.defaultProjectRoots(home: home).filter { FileManager.default.fileExists(atPath: $0.path) }, id: \.path) { url in
                    LabeledContent(tildePath(url.path)) { Text("Built in").foregroundStyle(Palette.secondaryText) }
                }
                ForEach(extra, id: \.self) { path in
                    LabeledContent(tildePath(path)) {
                        Button("Remove") { DevPrefs.drop(path); extra = DevPrefs.extraRoots.map(\.path) }
                            .controlSize(.small)
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Folder…") { add() }
                }
            } header: {
                Text("Project folders")
            } footer: {
                Text("Projects and repositories are looked for up to five levels down. Agent worktrees in ~/.codex, ~/.claude, Conductor and Cursor are always included.")
            }
            Section {
                Toggle("Include Desktop, Documents and Downloads", isOn: $includeConsent)
                Text("Without Full Disk Access, macOS asks once before Macnolia may look in these folders. Off, they are skipped and the Dev modules say their results are partial.")
                    .font(.caption).foregroundStyle(Palette.secondaryText)
            }
        }
        .formStyle(.grouped)
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(DevPrefs.add)
        extra = DevPrefs.extraRoots.map(\.path)
    }
}

private struct IgnoreSettings: View {
    @Environment(ScanStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Items you chose to ignore are never suggested again, in any scan.")
                .font(.callout).foregroundStyle(Palette.secondaryText)
            List {
                if store.ignored.isEmpty {
                    Text("Nothing ignored.").foregroundStyle(Palette.secondaryText)
                }
                ForEach(store.ignored.sorted(), id: \.self) { id in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            let item = store.items.first { $0.id == id }
                            Text(item?.title ?? displayPath(id)).lineLimit(1)
                            if let item { Text(tildePath(item.url.path)).font(.caption).foregroundStyle(Palette.secondaryText).lineLimit(1) }
                        }
                        Spacer()
                        Button("Stop Ignoring") { store.unignore(id: id) }.controlSize(.small)
                    }
                }
            }
            .listStyle(.inset)
            HStack {
                Spacer()
                Button("Stop Ignoring All") { store.clearIgnored() }.disabled(store.ignored.isEmpty)
            }
        }
        .padding(Spacing.l)
    }

    private func displayPath(_ id: String) -> String {
        if let slash = id.firstIndex(of: "/") { return tildePath(String(id[slash...])) }
        return id
    }
}

private struct PrivacySettings: View {
    var body: some View {
        Form {
            Section {
                Label("No telemetry, analytics or crash reporting. Nothing about you or your files leaves this Mac.", systemImage: "checkmark.shield")
                Label("The network is used only to check for app updates when you open Updater, and to download an update when you click Update.", systemImage: "network")
                Label("Your stats (space freed, updates, scans) are kept only on this Mac.", systemImage: "chart.bar.xaxis")
                Label("Files are read only to measure them and, for Duplicates, to compare them. Cleaning moves only what you tick to the Trash, and keeps a record on this Mac so it can be put back.", systemImage: "doc.text.magnifyingglass")
            }
            Section("Hosts contacted, and what is sent") {
                host("itunes.apple.com", "Apple's App Store lookup: an app's bundle id and your country, nothing else.")
                host("Each app's own update feed", "The feed address the app itself names (HTTPS only), with no cookies or identifiers.")
                host("formulae.brew.sh (by Homebrew)", "Only if Homebrew is installed: brew may refresh its own package list when asked which casks are outdated, and downloads the update when you click Update.")
                host("The update's own download", "When you click Update: the archive the app's feed names, over HTTPS. It is installed only if its signature checks out.")
            }
        }
        .formStyle(.grouped)
    }

    private func host(_ name: String, _ what: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 12.5, weight: .semibold))
            Text(what).font(.caption).foregroundStyle(Palette.secondaryText)
        }
    }
}

private struct AboutSettings: View {
    var body: some View {
        VStack(spacing: Spacing.m) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text(AppBrand.displayName).font(.system(size: 22, weight: .bold, design: .rounded))
            let info = Bundle.main.infoDictionary
            Text("Version \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))")
                .foregroundStyle(Palette.secondaryText)
            Text(CleanStore.movingEnabled ? "A careful cleaner for your Mac. Everything it moves goes to the Trash and can be put back."
                 : "A careful cleaner for your Mac. Cleaning is not switched on in this version: nothing of yours is removed.")
                .font(.callout).foregroundStyle(Palette.secondaryText).multilineTextAlignment(.center)
            Text(info?["NSHumanReadableCopyright"] as? String ?? "").font(.caption).foregroundStyle(Palette.tertiaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Spacing.xl)
    }
}
