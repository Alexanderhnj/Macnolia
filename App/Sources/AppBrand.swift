import Foundation

/// The app's name lives here and in `APP_DISPLAY_NAME` in project.yml (the bundle display name).
/// To rename the app, change both and regenerate the project.
enum AppBrand {
    static let name = "Macnolia"

    /// The name macOS shows, falling back to the constant.
    static var displayName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name
    }
}
