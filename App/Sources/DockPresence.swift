import AppKit
import UserNotifications

/// Keeps Macnolia out of the Dock while it only lives in the menu bar. The Dock icon is there
/// while a real window (the main window, Settings) is open or minimised, and goes when the last
/// one closes; the app keeps running behind the menu bar item. With the menu bar item switched
/// off there would be no way back in, so then the app stays in the Dock and quits with its
/// last window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Opens the main window; set by the menu bar item, which always exists while this matters.
    static var openMain: (() -> Void)?

    private var observers: [NSObjectProtocol] = []

    private static var menuBarItemOn: Bool { UserDefaults.standard.bool(forKey: Prefs.showMenuBarItem) }

    /// Started by macOS at login, or with `--background`: no window, menu bar only.
    static let launchedInBackground: Bool = {
        if ProcessInfo.processInfo.arguments.contains("--background") { return true }
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                // A closing window still counts as visible at this moment: look again right after.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { Self.update() } }
            })
        }
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.update() }
        })
        if Self.launchedInBackground, Self.menuBarItemOn {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated {
                    for window in NSApp.windows where Self.isRealWindow(window) { window.close() }
                    Self.update()
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Self.menuBarItemOn }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Self.showMain() }
        return true
    }

    /// Shows the Dock icon and the main window, from the menu bar panel or a notification.
    static func showMain() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        openMain?()
        NSApp.activate()
    }

    private static func isRealWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && window.level == .normal && !(window is NSPanel)
            && !String(describing: type(of: window)).contains("MenuBarExtra")
    }

    private static func update() {
        let open = NSApp.windows.contains { isRealWindow($0) && ($0.isVisible || $0.isMiniaturized) }
        let wanted: NSApplication.ActivationPolicy = open || !menuBarItemOn ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        if wanted == .regular { NSApp.activate() }
    }

    // A click on a notification opens the app where the answer is.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { Self.showMain() }
    }
}

/// One place that posts notifications, so every kind obeys the same switch.
enum Notifier {
    @MainActor static var enabled: Bool {
        UserDefaults.standard.bool(forKey: Prefs.notifications) && !Prefs.alertsSuppressed
    }

    @MainActor static func post(id: String, title: String, body: String) {
        guard enabled else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }
}
