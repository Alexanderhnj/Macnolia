import CleanerCore
import DesignSystem
import SwiftUI

/// On a row locked only because its app is open: asks that app to quit (its normal Quit, so it
/// can ask to save), then checks this one item again.
struct QuitAndIncludeButton: View {
    @Environment(ScanStore.self) private var store
    let item: ScanItem

    var body: some View {
        if store.canQuitToInclude(item) {
            if store.quitting.contains(item.id) {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Waiting for the app to quit")
            } else {
                Button("Quit and Include", systemImage: "xmark.app") { store.quitAndInclude(item) }
                    .buttonStyle(.action(.secondary, .small))
                    .help(store.stillOpen[item.id].map { "\($0) is still open. It may be asking to save." }
                          ?? "Quits the app the normal way, then checks this item again")
                    .fixedSize()
            }
        } else if item.blocked == .noAccess {
            Button("Allow Access", systemImage: "lock.open") { FullDiskAccess.openSettings() }
                .buttonStyle(.action(.secondary, .small))
                .help("Opens Full Disk Access in System Settings. Scan again after you turn it on.")
                .fixedSize()
        } else if ScanStore.canCheckAgain(item) {
            if store.quitting.contains(item.id) {
                ProgressView().controlSize(.small).accessibilityLabel("Checking again")
            } else {
                Button("Check Again", systemImage: "arrow.clockwise") { store.checkAgain(item) }
                    .buttonStyle(.action(.secondary, .small))
                    .help("Looks at this item again now")
                    .fixedSize()
            }
        }
    }
}
