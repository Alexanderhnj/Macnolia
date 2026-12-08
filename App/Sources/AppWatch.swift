import AppKit
import CleanerCore
import DesignSystem
import SwiftUI
import CoreServices
import Foundation
import Observation
import ScanEngine
import UserNotifications

/// Notices apps removed outside Macnolia (dragged to the Trash, removed by their installer) and
/// offers to review what they left. Watches the app folders while Macnolia runs, and compares
/// with the list it saw last time when it opens. Only offers; never ticks or moves anything.
@MainActor @Observable
final class AppWatch {
    struct Offer: Identifiable, Equatable {
        var id: String { sets.map(\.bundleID).joined(separator: "|") }
        var sets: [LeftoverSet]
        /// Only what could be removed: protected files are shown in the list but never counted here.
        var bytes: Int64 { sets.reduce(0) { $0 + $1.removableSize } }
        var title: String {
            sets.count == 1 ? "\(sets[0].name) was removed, but left files behind"
                : "\(sets.count) removed apps left files behind"
        }
    }

    private(set) var offer: Offer?

    private static let knownKey = "watch.knownApps"
    private var stream: FSEventStreamRef?
    private var pending: Task<Void, Never>?
    private var started = false

    static var folders: [URL] {
        [URL(fileURLWithPath: "/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--removed-app-preview") {
            offer = Offer(sets: [LeftoverSet(bundleID: "com.example.notespro", name: "Notes Pro",
                                             files: [RelatedFile(path: "~/Library/Application Support/com.example.notespro",
                                                                 category: "Application Support", confidence: .bundleID,
                                                                 evidence: "Named after com.example.notespro", size: 412_000_000)],
                                             evidence: "No installed app uses com.example.notespro")])
            return
        }
        // Test builds share the installed app's settings; they leave its app list alone.
        if !ProcessInfo.processInfo.arguments.contains("--watch-apps") { return }
        #endif
        check(after: .seconds(4))
        watch()
    }

    func dismiss() { offer = nil }

    /// Debounced: an app copy or removal fires many events.
    private func check(after delay: Duration) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.compare()
        }
    }

    private func compare() async {
        let installed = await Task.detached(priority: .utility) { AppInventory.scan() }.value
        let current = RemovedApps.known(installed)
        let defaults = UserDefaults.standard
        let previous = defaults.dictionary(forKey: Self.knownKey) as? RemovedApps.Known
        defaults.set(current, forKey: Self.knownKey)
        // First run: nothing to compare with yet.
        guard let previous else { return }
        let removed = RemovedApps.removed(previous: previous, current: current)
        guard !removed.isEmpty else { return }
        let options = FootprintOptions(measureContainers: false)
        let sets = await Task.detached(priority: .utility) { () -> [LeftoverSet] in
            var sets = RemovedApps.leftovers(of: removed, installed: installed, options: options)
            for i in sets.indices { sets[i].files = await AppFootprint.measure(sets[i].files, options: options) }
            // Only what can be removed: protected files never make an offer on their own.
            return sets.filter { $0.files.contains { $0.protection == nil } }
        }.value
        guard !sets.isEmpty else { return }
        let merged = (offer?.sets ?? []).filter { s in !sets.contains { $0.bundleID == s.bundleID } } + sets
        animate(.smooth) { self.offer = Offer(sets: merged) }
        notify(Offer(sets: sets))
    }

    /// Only when notifications are on in Settings and macOS already allows them: no new prompt.
    private func notify(_ offer: Offer) {
        guard UserDefaults.standard.bool(forKey: Prefs.notifications), !NSApp.isActive else { return }
        let title = offer.title
        let body = "\(ByteCount(offer.bytes).formatted) in your Library. Open \(AppBrand.displayName) to review it; nothing is removed on its own."
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: "removed-app-leftovers", content: content, trigger: nil))
        }
    }

    // MARK: FSEvents

    private func watch() {
        let paths = Self.folders.map(\.path).filter { FileManager.default.fileExists(atPath: $0) } as CFArray
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watch = Unmanaged<AppWatch>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watch.check(after: .seconds(3)) }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }
}

/// The gentle offer after an app was removed elsewhere: what it left and a way to review it.
struct RemovedAppBanner: View {
    @Environment(AppWatch.self) private var watch
    @Environment(AppModel.self) private var model
    @Environment(AppsStore.self) private var apps

    var body: some View {
        if let offer = watch.offer {
            HStack(spacing: Spacing.m) {
                Image(systemName: "shippingbox.and.arrow.backward")
                    .font(.title3)
                    .foregroundStyle(AccentHue.success.color)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(offer.title).font(Typography.cardTitle)
                    Text("\(ByteCount(offer.bytes).formatted) of settings and data, matched by the app's id. Nothing is ticked or removed until you review it.")
                        .font(.caption).foregroundStyle(Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Spacing.m)
                Button("Not Now") { withAnimation(Motion.settle) { watch.dismiss() } }
                    .buttonStyle(.action(.secondary, .small))
                Button("Review Leftovers", systemImage: "arrow.right") {
                    model.started.insert(.uninstaller)
                    apps.showLeftoversRequest = true
                    model.selection = .uninstaller
                    withAnimation(Motion.settle) { watch.dismiss() }
                }
                .buttonStyle(.action(.primary, .small))
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .frame(maxWidth: 720)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.top, Spacing.s)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }
}
