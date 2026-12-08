import DesignSystem
import SwiftUI

/// Every area of the app, in sidebar order.
enum AppModule: String, CaseIterable, Identifiable, Hashable {
    case smartScan, systemJunk, developerAI, spaceMap, oldLargeFiles, duplicates, uninstaller, updater, performance, memory
    // Dev mode
    case smartDevClean, projects, worktrees, simulators, devProcesses, models, whatGrew

    /// The mode whose sidebar lists this module.
    var mode: AppMode {
        switch self {
        case .smartScan, .systemJunk, .spaceMap, .oldLargeFiles, .duplicates, .uninstaller, .updater, .performance, .memory: .general
        case .developerAI, .smartDevClean, .projects, .worktrees, .simulators, .devProcesses, .models, .whatGrew: .dev
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartScan: "Smart Scan"
        case .systemJunk: "System Junk"
        case .developerAI: "Caches & Toolchains"
        case .spaceMap: "Space Map"
        case .oldLargeFiles: "Old & Large Files"
        case .duplicates: "Duplicates"
        case .uninstaller: "Uninstaller"
        case .updater: "Updater"
        case .performance: "Performance"
        case .memory: "Memory"
        case .smartDevClean: "Smart Dev Clean"
        case .projects: "Projects"
        case .worktrees: "Worktrees"
        case .simulators: "Simulators"
        case .devProcesses: "Dev Processes"
        case .models: "Models"
        case .whatGrew: "What Grew"
        }
    }

    var symbol: String {
        switch self {
        case .smartScan: "sparkle.magnifyingglass"
        case .systemJunk: "shippingbox"
        case .developerAI: "hammer"
        case .spaceMap: "chart.pie"
        case .oldLargeFiles: "doc.badge.clock"
        case .duplicates: "square.on.square"
        case .uninstaller: "xmark.app"
        case .updater: "arrow.triangle.2.circlepath"
        case .performance: "gauge.with.dots.needle.67percent"
        case .memory: "memorychip"
        case .smartDevClean: "wand.and.sparkles"
        case .projects: "folder.badge.gearshape"
        case .worktrees: "arrow.triangle.branch"
        case .simulators: "iphone.gen3"
        case .devProcesses: "terminal"
        case .models: "brain"
        case .whatGrew: "chart.line.uptrend.xyaxis"
        }
    }

    var accent: AccentHue {
        switch self {
        case .smartScan: .smartScan
        case .systemJunk: .systemJunk
        case .developerAI: .developer
        case .spaceMap: .spaceMap
        case .oldLargeFiles: .largeFiles
        case .duplicates: .duplicates
        case .uninstaller: .uninstaller
        case .updater: .updater
        case .performance: .performance
        case .memory: .memory
        case .smartDevClean: .dev
        case .projects: .projects
        case .worktrees: .worktrees
        case .simulators: .simulators
        case .devProcesses: .devProcesses
        case .models: .models
        case .whatGrew: .whatGrew
        }
    }

    /// The phase in docs/PLAN.md that builds this module.
    var phase: Int {
        switch self {
        case .smartScan, .systemJunk, .developerAI: 2
        case .spaceMap, .oldLargeFiles: 4
        case .duplicates: 5
        case .uninstaller, .updater: 6
        case .performance, .memory: 7
        case .smartDevClean, .projects, .worktrees, .simulators, .devProcesses, .models, .whatGrew: 8
        }
    }

    /// What the module covers, in a few words. Used for hover help and accessibility, not as
    /// on-screen copy (see the copy rules in docs/DESIGN.md).
    var summary: String {
        switch self {
        case .smartScan: "Every check below, in one scan"
        case .systemJunk: "Caches and logs that rebuild themselves"
        case .developerAI: "Xcode, simulators, package caches, Docker, AI models"
        case .spaceMap: "What is using the disk"
        case .oldLargeFiles: "Big files, by size and last opened"
        case .duplicates: "Identical files, compared by content"
        case .uninstaller: "Apps and what they leave behind"
        case .updater: "Updates for installed apps"
        case .performance: "Login items, background helpers, live load"
        case .memory: "What holds memory, and freeing it"
        case .smartDevClean: "Every Dev module at once, as one plan"
        case .projects: "Your code projects: source versus what rebuilds"
        case .worktrees: "Git worktrees from agents and tools"
        case .simulators: "Simulator devices and runtimes"
        case .devProcesses: "Dev servers and leftover helper processes"
        case .models: "Local AI models across every tool"
        case .whatGrew: "What changed on the disk over time"
        }
    }

    /// Small symbols that circle the module's emblem.
    var orbit: [String] {
        switch self {
        case .smartScan: ["sparkle", "leaf.fill", "sparkle", "drop.fill"]
        case .systemJunk: ["doc.fill", "archivebox.fill", "text.page.fill"]
        case .developerAI: ["chevron.left.forwardslash.chevron.right", "cpu.fill", "brain.fill"]
        case .spaceMap: ["folder.fill", "photo.fill", "film.fill"]
        case .oldLargeFiles: ["clock.fill", "scalemass.fill", "doc.fill"]
        case .duplicates: ["doc.on.doc.fill", "equal", "photo.on.rectangle"]
        case .uninstaller: ["app.fill", "gearshape.fill", "folder.fill"]
        case .updater: ["arrow.down.circle.fill", "sparkle", "checkmark.seal.fill"]
        case .performance: ["cpu.fill", "memorychip.fill", "bolt.fill"]
        case .memory: ["memorychip.fill", "app.fill", "arrow.down.circle.fill"]
        case .smartDevClean: ["sparkle", "hammer.fill", "cube.fill"]
        case .projects: ["folder.fill", "shippingbox.fill", "hammer.fill"]
        case .worktrees: ["arrow.triangle.branch", "checkmark.circle.fill", "arrow.up.circle.fill"]
        case .simulators: ["iphone", "applewatch", "ipad"]
        case .devProcesses: ["terminal.fill", "network", "cpu.fill"]
        case .models: ["brain.fill", "cube.fill", "waveform"]
        case .whatGrew: ["arrow.up.right", "calendar", "chart.bar.fill"]
        }
    }

    enum Section: String, CaseIterable {
        case clean = "Clean"
        case explore = "Explore"
        case apps = "Apps"
        case system = "System"
        case devClean = "Reclaim"
        case code = "Code"
        case runtime = "Running"
        case insight = "Insight"

        var modules: [AppModule] {
            switch self {
            case .clean: [.smartScan, .systemJunk]
            case .explore: [.spaceMap, .oldLargeFiles, .duplicates]
            case .apps: [.uninstaller, .updater]
            case .system: [.performance, .memory]
            case .devClean: [.smartDevClean, .developerAI]
            case .code: [.projects, .worktrees]
            case .runtime: [.simulators, .devProcesses, .models]
            case .insight: [.whatGrew]
            }
        }
    }
}

/// The two halves of the app. General is for everyone's Mac; Dev is for the clutter that code,
/// simulators, agents and local models leave behind. Each has its own sidebar and look.
enum AppMode: String, CaseIterable, Identifiable, Hashable {
    case general, dev

    var id: String { rawValue }
    var title: String { self == .general ? "General" : "Dev" }
    var symbol: String { self == .general ? "sparkles" : "chevron.left.forwardslash.chevron.right" }

    var sections: [AppModule.Section] {
        switch self {
        case .general: [.clean, .explore, .apps, .system]
        case .dev: [.devClean, .code, .runtime, .insight]
        }
    }

    var firstModule: AppModule { self == .general ? .smartScan : .smartDevClean }
    var accent: AccentHue { self == .general ? .brand : .dev }
}
