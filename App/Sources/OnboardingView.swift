import AppKit
import DesignSystem
import SwiftUI

/// The Full Disk Access guide: two lines, one button to the right Settings pane, and a status
/// that turns green by itself the moment access is on. Shown on first run and from the
/// "Allow Full Disk Access" button.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app

    private var granted: Bool { app.fullDiskAccess == .granted }
    private var hue: AccentHue { granted ? .success : .smartScan }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(alignment: .center, spacing: Spacing.m) {
                Image(systemName: granted ? "lock.open.fill" : "lock.shield.fill")
                    .font(.system(size: 22, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .background(hue.color, in: .circle)
                Text("Full Disk Access")
                    .font(Typography.screenTitle)
            }

            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(Self.whyLine)
                Text(Self.howLine)
            }
            .font(Typography.heroSubtitle)
            .foregroundStyle(Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)

            statusRow
            HStack(spacing: Spacing.m) {
                Spacer(minLength: 0)
                if granted {
                    Button("Done") { app.finishOnboarding() }
                        .buttonStyle(.action(.primary, .large))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Not Now") { app.finishOnboarding() }
                        .buttonStyle(.action(.secondary, .large))
                        .keyboardShortcut(.cancelAction)
                    Button("Open System Settings", systemImage: "gearshape") { FullDiskAccess.openSettings() }
                        .buttonStyle(.action(.primary, .large))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(Spacing.xl)
        .frame(width: 500)
        .moduleAccent(hue)
        .animation(Motion.settle, value: granted)
        // Live: checked every second while the sheet is open, and at once when the user comes back.
        .task {
            while !Task.isCancelled {
                app.refreshAccess()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            app.refreshAccess()
        }
    }

    static let whyLine = "Lets \(AppBrand.displayName) measure caches inside Safari, Mail and sandboxed apps. Only names and sizes are read."
    static let howLine = "Turn on \(AppBrand.displayName) in the list, then come back here."

    private var statusRow: some View {
        HStack(spacing: Spacing.s) {
            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AccentHue.success.color)
                    .transition(.scale.combined(with: .opacity))
                Text("On")
            } else {
                ProgressView().controlSize(.small)
                Text("Waiting for access")
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .font(Typography.capsule)
        .accessibilityElement(children: .combine)
    }
}
