import CleanerCore
import DesignSystem
import ScanEngine
import SwiftUI

/// Updater: only the apps that have a newer version, each with its own Update button, plus
/// Update All. On the right, the selected app's release notes with their pictures. How each
/// update installs is UpdateInstaller's business; the screen shows no sources, just the update.
struct UpdaterScreen: View {
    @Environment(AppsStore.self) private var store
    @Environment(ActionStore.self) private var actionStore
    @Environment(AppModel.self) private var model
    private let module = AppModule.updater
    private var accent: AccentHue { module.accent }
    @State private var selectedPath: String?
    @State private var showOthers = false

    var body: some View {
        ScanStage(scanning: store.phase != .done || store.checking || store.checkedAt == nil) {
            ScanScene(module: module, motif: .refresh,
                      title: store.phase != .done ? "Listing your apps…" : "Checking for updates…",
                      detail: "Each app's own update feed, the App Store and Homebrew. Only version numbers are sent.",
                      counters: [.init(label: "Checked", value: store.updates.count.formatted()),
                                 .init(label: "Apps", value: store.userApps.count.formatted()),
                                 .init(label: "Updates so far", value: store.available.count.formatted())],
                      progress: store.userApps.isEmpty || store.phase != .done ? nil : Double(store.updates.count) / Double(store.userApps.count))
        } results: {
            VStack(alignment: .leading, spacing: Layout.gutter) {
                ModuleHeader(module: module, subtitle: subtitle, info: info, active: store.checking || installer.busy) {
                    countTile("Updates", store.available.count, symbol: "arrow.down.circle.fill", tint: accent.color)
                    byteTile("To download", downloadTotal, symbol: "icloud.and.arrow.down.fill", tint: accent.color)
                    countTile("Updated now", updatedCount, symbol: "checkmark.seal.fill", tint: AccentHue.success.color)
                }
                if store.available.isEmpty {
                    allUpToDate
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .surface(.panel)
                } else {
                    HStack(alignment: .top, spacing: Layout.gutter) {
                        updatesList
                            .frame(width: 372)
                            .frame(maxHeight: .infinity)
                            .surface(.panel)
                        ReleaseNotesPane(app: selected)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .surface(.panel)
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .padding(.horizontal, Layout.page)
            .padding(.top, Spacing.s)
            .padding(.bottom, Layout.page)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if store.phase == .done && !store.checking && store.checkedAt != nil && !store.available.isEmpty { updateBar }
        }
        .moduleAccent(accent)
        .ambience("updater", accent: accent, state: store.checking || store.phase == .listing ? .scanning : (installer.busy ? .scanning : .done))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolbarIcon {
                Button { store.checkUpdates() } label: { Label("Check Again", systemImage: "arrow.clockwise") }
                    .disabled(store.checking || store.phase != .done || installer.busy)
                    .help("Check every app again")
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task {
            store.load()
            while store.phase != .done { try? await Task.sleep(for: .milliseconds(200)) }
            if store.checkedAt == nil { store.checkUpdates() }
            #if DEBUG
            // Fixture runs only (`--updater-fixture=`): click Update, then Put Back, by themselves.
            if AppsStore.fixture != nil, AppSettings.args.contains("--updater-autoinstall") {
                while store.checking { try? await Task.sleep(for: .milliseconds(200)) }
                if let app = store.pending.first, let info = store.info(app) {
                    await installer.update(app, info)
                    if AppSettings.args.contains("--updater-autoputback") {
                        try? await Task.sleep(for: .seconds(2))
                        installer.putBack(app)
                    }
                }
            }
            #endif
        }
        .onChange(of: selected?.path) { if let app = selected { store.loadWebNotes(app) } }
    }

    private var installer: UpdateInstaller { store.installer }

    private var downloadTotal: Int64 {
        store.pending.compactMap { store.info($0)?.size }.filter { $0 > 1 }.reduce(0, +)
    }

    private var updatedCount: Int {
        installer.states.values.filter { if case .installed = $0 { true } else { false } }.count
    }

    // MARK: Action bar

    private var updateBar: some View {
        let apps = store.pending
        return FloatingActionBar {
            if !apps.isEmpty { SelectionCapsule(text: Formats.count(apps.count, "update")) }
        } trailing: {
            Button(apps.isEmpty ? "All Done" : "Update All", systemImage: apps.isEmpty ? "checkmark.seal" : "arrow.down.circle") {
                actionStore.present(updatePlan(apps))
            }
            .buttonStyle(.action(.primary, .large))
            .disabled(apps.isEmpty || installer.busy)
            .help("Update every app in the list, one after another")
        }
    }

    private func updatePlan(_ apps: [InstalledApp]) -> ActionPlan {
        let open = apps.filter { installer.isRunning($0) }.map(\.name)
        return ActionPlan(module: .updater, kind: .live, verb: "Update All", symbol: "arrow.down.circle",
                          title: "Update \(Formats.count(apps.count, "app"))",
                          subtitle: open.isEmpty ? "One after another. Each download is checked before it is installed."
                                                 : "\(ListFormatter.localizedString(byJoining: open)) will be asked to quit first and opened again after.",
                          lines: apps.map { app in
                              ActionLine(id: app.path, title: app.name, detail: versionText(app), bytes: store.info(app)?.size.flatMap { $0 > 1 ? $0 : nil },
                                         path: app.path)
                          },
                          measure: "to download", doneVerb: "Updated",
                          note: "Signed updates are installed here, and each old version stays in the Trash so you can put it back. App Store apps open on their App Store page, since macOS lets only the App Store install those.",
                          perform: { line in
                              guard let app = apps.first(where: { $0.path == line.id }), let info = store.info(app) else {
                                  return .skipped("it is no longer listed")
                              }
                              return await installer.update(app, info)
                          },
                          next: ActionNext(label: "Uninstaller", symbol: "xmark.app") { model.selection = .uninstaller },
                          refresh: nil)
    }

    private func versionText(_ app: InstalledApp) -> String {
        "\(app.displayVersion) → \(store.info(app)?.available ?? "?")"
    }

    /// The selected app, or the first update when nothing has been picked.
    private var selected: InstalledApp? {
        if let selectedPath, let app = store.available.first(where: { $0.path == selectedPath }) { return app }
        return store.available.first
    }

    private var subtitle: String? {
        if store.checking { return "Checking \(store.updates.count) of \(store.userApps.count)" }
        if let at = store.checkedAt { return "Checked \(Formats.relative(at))" }
        return nil
    }

    private let info = """
        Each app is checked with its own update feed (HTTPS only), Homebrew or the App Store. \
        Only the feed address or the app's bundle id is sent.

        Update downloads the new version and installs it only if its signature matches the \
        app's own key, its code signature is valid and from the same developer, and macOS \
        Gatekeeper accepts it. The old version goes to the Trash, so you can put it back. \
        Homebrew apps are updated with Homebrew. App Store apps open on their App Store page: \
        macOS lets only the App Store install those.
        """

    // MARK: List

    private var updatesList: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Layout.rowGap) {
                    SectionHeader("Updates", count: store.available.count)
                    ForEach(store.available) { app in
                        UpdateRow(app: app, info: store.info(app), selected: app.path == selected?.path)
                            .onTapGesture { animate(Motion.settle) { selectedPath = app.path } }
                    }
                }
                .padding(Spacing.s)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            othersFooter
        }
    }

    /// One quiet line under the list: how many apps were fine or could not be checked.
    private var othersFooter: some View {
        Button { showOthers.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal").foregroundStyle(AccentHue.success.color)
                Text("\(store.upToDate.count) up to date")
                if !store.cannotCheck.isEmpty { Text("· \(store.cannotCheck.count) not checkable") }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Palette.secondaryText)
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
        .popover(isPresented: $showOthers, arrowEdge: .top) { OthersList() }
        .help("Apps with no update, and apps whose updates cannot be checked from here")
    }

    private var allUpToDate: some View {
        VStack(spacing: Spacing.m) {
            StateView(.empty, symbol: "checkmark.seal", accent: AccentHue.success, orbit: module.orbit,
                      title: "Everything is up to date",
                      detail: "\(store.upToDate.count) apps checked \(store.checkedAt.map { Formats.relative($0) } ?? "just now").")
                .ambienceFocus()
            if !store.cannotCheck.isEmpty {
                Button("\(store.cannotCheck.count) apps can't be checked from here") { showOthers.toggle() }
                    .buttonStyle(.action(.tertiary, .regular))
                    .popover(isPresented: $showOthers, arrowEdge: .bottom) { OthersList() }
            }
        }
    }
}

/// One app with an update: icon, name, version change and size, and its Update button.
private struct UpdateRow: View {
    @Environment(AppsStore.self) private var store
    let app: InstalledApp
    let info: UpdateInfo?
    let selected: Bool

    var body: some View {
        ListRow(app.name, selected: selected) {
            FileIcon(path: app.path, size: 28)
        } subtitle: {
            subtitle
        } trailing: {
            UpdateButton(app: app, info: info, compact: true)
        }
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var subtitle: some View {
        switch store.installer.states[app.path] {
        case .working(let text, _)?: Text(text)
        case .installed?: Text("Now \(app.displayVersion)").monospacedDigit()
        case .handedOff(let text)?: Text(text)
        case .failed(let text)?: Text(text).foregroundStyle(Palette.tier(.review))
        case nil:
            HStack(spacing: 4) {
                Text(app.version.isEmpty ? app.displayVersion : app.version)
                Image(systemName: "arrow.right").font(.system(size: 8, weight: .bold))
                Text(info?.available ?? "?").fontWeight(.semibold)
                if let size = info?.size, size > 1 { Text("· \(Formats.size(size))") }
            }
            .monospacedDigit()
        }
    }
}

/// The Update button with its states: Update, a progress ring while it runs, Updated, Try Again.
struct UpdateButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppsStore.self) private var store
    let app: InstalledApp
    let info: UpdateInfo?
    var compact = false
    private let accent = AppModule.updater.accent

    var body: some View {
        let installer = store.installer
        switch installer.states[app.path] {
        case .working(_, let fraction)?:
            Group {
                if let fraction {
                    ProgressView(value: fraction).progressViewStyle(.circular)
                } else {
                    ProgressView()
                }
            }
            .controlSize(.small)
            .tint(accent.color)
            .frame(width: compact ? 28 : 120, height: 24)
        case .installed?:
            Label("Updated", systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AccentHue.success.text(dark: colorScheme == .dark))
        case .handedOff?:
            Label("Opened", systemImage: "arrow.up.forward.app")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
        default:
            if let info {
                let failed = installer.states[app.path].map { if case .failed = $0 { true } else { false } } ?? false
                Button(failed ? (compact ? "Retry" : "Try Again") : (compact ? "Update" : installer.verb(app, info))) {
                    Task { await installer.update(app, info) }
                }
                .buttonStyle(.action(.secondary, compact ? .small : .large))
                .fixedSize()
                .help(installer.verb(app, info) == "Quit & Update" ? "\(app.name) is open: it will be asked to quit, then opened again"
                                                                   : installer.verb(app, info))
            }
        }
    }
}

/// The apps that are up to date or cannot be checked, for the footer's popover.
private struct OthersList: View {
    @Environment(AppsStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader("Up to date", count: store.upToDate.count)
                ForEach(store.upToDate) { app in row(app, app.displayVersion) }
                if !store.cannotCheck.isEmpty {
                    SectionHeader("Can't be checked here", count: store.cannotCheck.count).padding(.top, Spacing.s)
                    ForEach(store.cannotCheck) { app in
                        row(app, { if case .cannotCheck(let r) = store.updates[app.path] { r } else { "" } }())
                    }
                }
            }
            .padding(Spacing.m)
        }
        .frame(width: 340, height: 420)
    }

    private func row(_ app: InstalledApp, _ detail: String) -> some View {
        HStack(spacing: Spacing.s) {
            FileIcon(path: app.path, size: 20)
            Text(app.name).font(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: Spacing.s)
            Text(detail).font(.system(size: 11)).foregroundStyle(Palette.secondaryText).lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}

/// The right pane: the selected app, its version change and size, its release notes with their
/// pictures, and its Update button (with Put Back once Macnolia installed it).
private struct ReleaseNotesPane: View {
    @Environment(AppsStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let app: InstalledApp?
    private let accent = AppModule.updater.accent

    var body: some View {
        if let app {
            content(app)
                .id(app.path)
                .transition(.opacity)
        }
    }

    @ViewBuilder private func content(_ app: InstalledApp) -> some View {
        let update = store.info(app)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: Spacing.m) {
                FileIcon(path: app.path, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name)
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(app.displayVersion).foregroundStyle(Palette.secondaryText)
                        if let update, AppVersion.isNewer(update.available, than: app.version) {
                            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.secondaryText)
                            Text(update.available)
                                .fontWeight(.semibold)
                                .foregroundStyle(scheme == .dark ? accent.soft : accent.deep)
                        }
                        if let size = update?.size, size > 1 {
                            Text("· \(Formats.size(size))").foregroundStyle(Palette.secondaryText)
                        }
                    }
                    .font(.system(size: 13).monospacedDigit())
                }
                Spacer(minLength: Spacing.s)
            }
            .padding(Spacing.l)

            Rectangle().fill(Palette.hairline).frame(height: 1).padding(.horizontal, Spacing.l)

            notes(app, update: update)
                .padding(.horizontal, Spacing.l)
                .padding(.top, Spacing.m)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            status(app)
            actions(app, update: update)
                .padding(Spacing.m)
        }
    }

    @ViewBuilder private func notes(_ app: InstalledApp, update: UpdateInfo?) -> some View {
        let base = (update?.releaseNotesLink).flatMap(URL.init(string:)) ?? feedURL(app)
        if let html = update?.notesHTML.map({ NotesHTML.sanitize($0) }), !html.isEmpty {
            NotesWebView(html: html, base: base, accent: accent.color)
        } else if let text = update?.releaseNotes {
            NotesWebView(html: NotesHTML.fromPlainText(text), base: nil, accent: accent.color)
        } else {
            switch store.webNotes[app.path] {
            case .loaded(let html):
                NotesWebView(html: html, base: base, accent: accent.color)
            case .loading:
                HStack(spacing: Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Loading release notes…").foregroundStyle(Palette.secondaryText)
                }
                .font(.system(size: 12.5))
            default:
                VStack(spacing: Spacing.s) {
                    Image(systemName: "text.page.slash")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No release notes").font(.system(size: 14, weight: .semibold))
                    Text("This version came without notes.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, Spacing.xxl)
            }
        }
    }

    private func feedURL(_ app: InstalledApp) -> URL? {
        if case .sparkle(let feed) = app.source { return URL(string: feed) }
        return app.sparkleFeed.flatMap(URL.init(string:))
    }

    @ViewBuilder private func status(_ app: InstalledApp) -> some View {
        switch store.installer.states[app.path] {
        case .working(let text, let f)?:
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(size: 12)).foregroundStyle(Palette.secondaryText)
                if let f { ProgressView(value: f).tint(accent.color) } else { ProgressView().progressViewStyle(.linear).tint(accent.color) }
            }
            .padding(.horizontal, Spacing.l)
        case .installed(let text, _)?, .handedOff(let text)?:
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryText)
                .padding(.horizontal, Spacing.l)
        case .failed(let text)?:
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Palette.tier(.review))
                .padding(.horizontal, Spacing.l)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private func actions(_ app: InstalledApp, update: UpdateInfo?) -> some View {
        HStack(spacing: Spacing.m) {
            if let link = update?.releaseNotesLink, let url = URL(string: link) {
                Link(destination: url) { Label("Notes on the Web", systemImage: "safari") }
                    .buttonStyle(.action(.tertiary, .regular))
            }
            Spacer(minLength: 0)
            if case .installed(_, _?)? = store.installer.states[app.path] {
                Button("Put Back Old Version", systemImage: "arrow.uturn.backward") { store.installer.putBack(app) }
                    .buttonStyle(.action(.secondary, .large))
                    .help("Puts \(app.displayVersion) back and moves the update to the Trash")
            }
            UpdateButton(app: app, info: update)
        }
    }
}

/// Release notes as readable text: headings, bullets and paragraphs, from plain text only.
struct ReleaseNotesText: View {
    let text: String

    private enum Block: Hashable {
        case heading(String), bullet(String), paragraph(String)
    }

    private var blocks: [Block] {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.enumerated().map { i, line in
            for marker in ["• ", "- ", "* ", "– "] where line.hasPrefix(marker) {
                return .bullet(String(line.dropFirst(marker.count)))
            }
            let next = i + 1 < lines.count ? lines[i + 1] : ""
            let nextIsBullet = ["• ", "- ", "* ", "– "].contains { next.hasPrefix($0) }
            let looksLikeVersion = line.range(of: #"^(version |v)?\d+(\.\d+)+\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            let short = line.count <= 48 && !line.hasSuffix(".")
            if line.hasSuffix(":") || (looksLikeVersion && line.count <= 60) || (short && nextIsBullet) {
                return .heading(line.hasSuffix(":") ? String(line.dropLast()) : line)
            }
            return .paragraph(line)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                switch block {
                case .heading(let s):
                    Text(s)
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.top, i == 0 ? 0 : Spacing.s)
                case .bullet(let s):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(AppModule.updater.accent.color).frame(width: 4.5, height: 4.5)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3.5 }
                        Text(s)
                    }
                    .font(.system(size: 13))
                    .lineSpacing(2.5)
                case .paragraph(let s):
                    Text(s)
                        .font(.system(size: 13))
                        .lineSpacing(2.5)
                        .foregroundStyle(.primary.opacity(0.88))
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: 620, alignment: .leading)
    }
}
