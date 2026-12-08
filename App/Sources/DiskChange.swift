import Foundation
import ScanEngine

/// Tells the free-space source that something was removed, moved or put back, so the figure on
/// screen is read again at once and until it settles.
enum DiskChange {
    @MainActor static func post() {
        NotificationCenter.default.post(name: .macnoliaDiskChanged, object: nil)
    }
}
