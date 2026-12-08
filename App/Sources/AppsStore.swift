import AppKit
import RemovalService
import CleanerCore
import Foundation
import Observation
import ScanEngine

/// The installed apps, shared by the Updater and the Uninstaller. Listing, measuring, checking
/// feeds and listing related files are read-only. Updates are installed only by `installer`, from
/// the person's click on Update.
@MainActor @Observable
final class AppsStore {
    enum Phase: Equatable { case idle, listing, done }

    private(set) var phase: Phase = .idle
    private(set) var apps: [InstalledApp] = []
    private(set) var listDuration: Duration?
    private(set) var sizeDuration: Duration?
    private(set) var measuring = false

    // Updater
    private(set) var updates: [String: UpdateStatus] = [:]
    private(set) var checking = false
    private(set) var checkDuration: Duration?
    private(set) var checkedAt: Date?
    let installer = UpdateInstaller()

    // Uninstaller
    var selectedPath: String?
    private(set) var related: [String: [RelatedFile]] = [:]
    private(set) var loadingRelated: Set<String> = []
    /// The user's ticks in the Uninstaller. Bundle-id matches start ticked with their app;
    /// developer and possible matches never do.
    var ticked: Set<String> = []
    private(set) var leftovers: [LeftoverSet] = []
    private(set) var leftoversPhase: Phase = .idle
    private(set) var leftoversDuration: Duration?
    var leftoverTicks: Set<String> = []
    var quickLookURL: URL?
    /// Set by the removed-app offer: the Uninstaller opens on Leftovers and lists them again.
    var showLeftoversRequest = false

    private var listTask: Task<Void, Never>?

    var userApps: [InstalledApp] { apps.filter { !$0.isSystem } }
    var systemAppCount: Int { apps.filter(\.isSystem).count }
    var selected: InstalledApp? { apps.first { $0.path == selectedPath } }

    var canMeasureContainers: Bool { FullDiskAccess.check() == .granted }

    init() {
        installer.onChange = { [weak self] app in self?.reread(app) }
        #if DEBUG
        if let folder = Self.fixture {
            // Debug fixture run: one test app, a local appcast and archive, a folder as the Trash.
            installer.trasher = FolderTrash(folder: folder.appendingPathComponent("Trash"))
            installer.stager = SparkleStager(download: { from, to, progress in
                let data = try Data(contentsOf: folder.appendingPathComponent(from.lastPathComponent))
                try data.write(to: to)
                progress(1)
            }, requireGatekeeper: false)
        }
        #endif
    }

    #if DEBUG
    /// `--updater-fixture=<folder>`: a folder with Applications/*.app, appcast.xml and its archive.
    static let fixture: URL? = AppSettings.args.first { $0.hasPrefix("--updater-fixture=") }
        .map { URL(fileURLWithPath: String($0.dropFirst("--updater-fixture=".count))) }
    #endif

    private static var roots: [URL] {
        #if DEBUG
        if let fixture { return [fixture.appendingPathComponent("Applications")] }
        #endif
        return AppInventory.defaultRoots
    }

    private static var checker: UpdateChecker {
        #if DEBUG
        if let fixture {
            return UpdateChecker(fetch: { url in try Data(contentsOf: fixture.appendingPathComponent(url.lastPathComponent)) })
        }
        #endif
        return UpdateChecker()
    }

    /// Reads an app's version again after an update or Put Back.
    private func reread(_ app: InstalledApp) {
        guard let i = apps.firstIndex(where: { $0.path == app.path }),
              let info = UpdateChecks.bundleInfo(URL(fileURLWithPath: app.path)) else { return }
        apps[i].version = info.version
        apps[i].build = info.build
    }

    func load() {
        guard phase == .idle else { return }
        reload()
    }

    func reload() {
        listTask?.cancel()
        phase = .listing
        updates = [:]
        listTask = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let casks = await Homebrew.installedCasks()
            let roots = Self.roots
            let apps = await Task.detached(priority: .userInitiated) { AppInventory.scan(roots: roots, casks: casks) }.value
            guard let self, !Task.isCancelled else { return }
            self.listDuration = clock.now - start
            animate(.smooth) {
                self.apps = apps
                self.phase = .done
            }
            await self.measureSizes()
        }
    }

    /// Measures every bundle, a few at a time, biggest-looking first.
    private func measureSizes() async {
        measuring = true
        let clock = ContinuousClock()
        let start = clock.now
        let paths = apps.map(\.path)
        await withTaskGroup(of: (String, Int64).self) { group in
            var it = paths.makeIterator()
            func next() -> Bool {
                guard let p = it.next() else { return false }
                group.addTask { (p, await DirectorySizer().measure(URL(fileURLWithPath: p)).allocated.bytes) }
                return true
            }
            for _ in 0..<6 { _ = next() }
            for await (path, size) in group {
                if let i = apps.firstIndex(where: { $0.path == path }) { apps[i].size = size }
                _ = next()
            }
        }
        sizeDuration = clock.now - start
        measuring = false
    }

    // MARK: Updates

    var available: [InstalledApp] {
        userApps.filter { updates[$0.path]?.isAvailable == true }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Apps with an update that the person has not dealt with yet in this check.
    var pending: [InstalledApp] {
        available.filter { app in
            switch installer.states[app.path] {
            case .installed?, .handedOff?: false
            default: true
            }
        }
    }
    func info(_ app: InstalledApp) -> UpdateInfo? {
        if case .available(let i) = updates[app.path] { return i }
        return nil
    }
    /// Your own apps only, like `available`: macOS's apps update with macOS.
    var upToDate: [InstalledApp] { userApps.filter { updates[$0.path] == .upToDate } }
    var cannotCheck: [InstalledApp] {
        userApps.filter { if case .cannotCheck = updates[$0.path] { true } else { false } }
    }

    func checkUpdates() {
        guard !checking, phase == .done else { return }
        checking = true
        updates = [:]
        webNotes = [:]
        installer.clear()
        let apps = self.userApps  // macOS's own apps update with macOS
        Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let needsBrew = apps.contains { if case .homebrew = $0.source { true } else { false } }
            let outdated = needsBrew ? await Homebrew.outdatedCasks() : [:]
            let checker = Self.checker
            await withTaskGroup(of: (String, UpdateStatus).self) { group in
                var it = apps.makeIterator()
                func next() -> Bool {
                    guard let app = it.next() else { return false }
                    group.addTask { (app.path, await checker.check(app, outdatedCasks: outdated)) }
                    return true
                }
                for _ in 0..<8 { _ = next() }
                for await (path, status) in group {
                    guard let self else { return }
                    animate(.smooth) { self.updates[path] = status }
                    _ = next()
                }
            }
            guard let self else { return }
            self.checkDuration = clock.now - start
            self.checkedAt = Date()
            self.checking = false
        }
    }

    /// Release notes for apps whose feed links to a web page instead of carrying them inline.
    enum WebNotes: Equatable { case loading, loaded(String), unavailable }
    private(set) var webNotes: [String: WebNotes] = [:]

    /// Fetches the linked release notes page (HTTPS only, no cookies, nothing sent but the
    /// request itself) and keeps its sanitized HTML. Only for the app the user selected.
    func loadWebNotes(_ app: InstalledApp) {
        guard webNotes[app.path] == nil, case .available(let info) = updates[app.path], info.notesHTML == nil,
              info.releaseNotes == nil, let link = info.releaseNotesLink, let url = URL(string: link) else { return }
        webNotes[app.path] = .loading
        Task { [weak self] in
            let data = try? await HTTPSFetcher().fetch(url)
            let html = data.flatMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) }
                .map { NotesHTML.sanitize($0) }
                .flatMap { PlainText.from(html: $0) == nil ? nil : $0 }
            guard let self else { return }
            animate(.smooth) { self.webNotes[app.path] = html.map { .loaded($0) } ?? .unavailable }
        }
    }

    func openInStore(_ app: InstalledApp) {
        if case .available(let info) = updates[app.path], let s = info.storeURL,
           let url = URL(string: s.replacingOccurrences(of: "https://", with: "macappstore://")) {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "macappstore://showUpdatesPage") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens the app so its own updater can run. Nothing is installed by this app.
    func openApp(_ app: InstalledApp) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: .init())
    }

    func copyBrewCommand(_ app: InstalledApp) {
        guard case .homebrew(let token) = app.source else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Homebrew.upgradeCommand(token: token), forType: .string)
    }

    // MARK: Uninstaller

    /// Apps the person chose in the list. Only these get their files ticked by default; the
    /// app shown first on opening the screen is not a choice.
    private var pickedByUser: Set<String> = []

    func select(_ app: InstalledApp, byUser: Bool = true) {
        selectedPath = app.path
        if byUser, pickedByUser.insert(app.path).inserted, let files = related[app.path] { tickDefaults(app, files) }
        loadRelated(app)
    }

    /// The app and its Safe files (`RelatedFile.ticksByDefault`). Never shared files, containers,
    /// Application Support (documents and databases) or system places under /Library.
    private func tickDefaults(_ app: InstalledApp, _ files: [RelatedFile]) {
        guard !ticked.contains(where: { $0.hasPrefix(app.path) || files.map(\.path).contains($0) }) else { return }
        ticked.insert(app.path)
        for f in files where f.ticksByDefault || Self.owner(of: f, ids: app.bundleIDs) != nil { ticked.insert(f.path) }
    }

    /// The bundle id an app's own folder is named after, when it goes whole with the app: matched
    /// by bundle id, used by no other installed app, in the home folder, and not protected.
    nonisolated static func owner(of f: RelatedFile, ids: some Collection<String>) -> String? {
        guard f.confidence == .bundleID, f.sharedWith.isEmpty, !f.system, !f.isProtected else { return nil }
        let name = (f.path as NSString).lastPathComponent
        return ids.first { AppFootprint.entry(name, matches: $0) || AppFootprint.entry(name, matches: "group." + $0) }
    }

    func loadRelated(_ app: InstalledApp) {
        guard related[app.path] == nil, !loadingRelated.contains(app.path) else { return }
        loadingRelated.insert(app.path)
        let others = apps
        let options = FootprintOptions(measureContainers: canMeasureContainers)
        Task { [weak self] in
            let files = await Task.detached(priority: .userInitiated) {
                await AppFootprint.measure(AppFootprint.related(to: app, others: others, options: options), options: options)
            }.value
            guard let self else { return }
            animate(.smooth) {
                self.related[app.path] = files
                self.loadingRelated.remove(app.path)
                if self.pickedByUser.contains(app.path) { self.tickDefaults(app, files) }
            }
        }
    }

    func isTicked(_ path: String) -> Bool { ticked.contains(path) }

    func toggle(_ path: String) {
        if ticked.contains(path) { ticked.remove(path) } else if !isProtected(path) { ticked.insert(path) }
    }

    func isProtected(_ path: String) -> Bool {
        related.values.joined().contains { $0.path == path && $0.isProtected }
            || leftovers.flatMap(\.files).contains { $0.path == path && $0.isProtected }
    }

    /// Total of the ticked items for one app (the bundle and its related files).
    func tickedTotal(for app: InstalledApp) -> (count: Int, bytes: Int64, unmeasured: Int) {
        var count = 0, bytes: Int64 = 0, unmeasured = 0
        if ticked.contains(app.path) {
            count += 1
            bytes += app.size ?? 0
        }
        for f in related[app.path] ?? [] where ticked.contains(f.path) {
            count += 1
            if let s = f.size { bytes += s } else { unmeasured += 1 }
        }
        return (count, bytes, unmeasured)
    }

    func loadLeftovers() {
        guard leftoversPhase == .idle, phase == .done else { return }
        leftoversPhase = .listing
        let installed = apps
        let options = FootprintOptions(measureContainers: canMeasureContainers)
        Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let sets = await Task.detached(priority: .userInitiated) { () -> [LeftoverSet] in
                var sets = AppFootprint.leftovers(installed: installed, options: options)
                for i in sets.indices { sets[i].files = await AppFootprint.measure(sets[i].files, options: options) }
                return sets.sorted { $0.size > $1.size }
            }.value
            guard let self else { return }
            self.leftoversDuration = clock.now - start
            animate(.smooth) {
                self.leftovers = sets
                self.leftoversPhase = .done
            }
        }
    }

    func reloadLeftovers() {
        leftoversPhase = .idle
        leftoverTicks = []
        loadLeftovers()
    }

    var leftoverTickedBytes: Int64 {
        leftovers.flatMap(\.files).filter { leftoverTicks.contains($0.path) }.reduce(0) { $0 + ($1.size ?? 0) }
    }

    // MARK: Looking (read-only)

    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    func quickLook(_ path: String) { quickLookURL = URL(fileURLWithPath: path) }

    /// Drops apps and files that are no longer there, after a move to the Trash.
    func forgetGone() {
        apps.removeAll { !Self.exists($0.path) }
        related = related.mapValues { $0.filter { Self.exists($0.path) } }
        leftovers = leftovers.compactMap { s in
            var s = s
            s.files.removeAll { !Self.exists($0.path) }
            return s.files.isEmpty ? nil : s
        }
        ticked = ticked.filter(Self.exists)
        leftoverTicks = leftoverTicks.filter(Self.exists)
        if let p = selectedPath, !Self.exists(p) { selectedPath = userApps.first?.path }
    }

    private static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

}
