import DesignSystem
import SwiftUI

/// Every area of the app, in sidebar order.
enum AppModule: String, CaseIterable, Identifiable, Hashable {
    case smartScan, developerAI, spaceMap, oldLargeFiles, duplicates, uninstaller, updater, performance, memory
    // Dev mode
    case smartDevClean, projects, worktrees, simulators, devProcesses, models, whatGrew

    /// The mode whose sidebar lists this module.
    var mode: AppMode {
        switch self {
        case .smartScan, .spaceMap, .oldLargeFiles, .duplicates, .uninstaller, .updater, .performance, .memory: .general
        case .developerAI, .smartDevClean, .projects, .worktrees, .simulators, .devProcesses, .models, .whatGrew: .dev
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartScan: "Home"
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
        case .smartScan: "camera.macro"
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

    /// What the module covers, in a few words. Used for hover help and accessibility, not as
    /// on-screen copy (see the copy rules in docs/DESIGN.md).
    var summary: String {
        switch self {
        case .smartScan: "What can go, and one button to clear it"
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

    /// The name on the switch at the top of a sidebar entry that holds more than one screen.
    var tabTitle: String {
        switch self {
        case .oldLargeFiles: "Large & Old"
        case .uninstaller: "Uninstall"
        case .updater: "Updates"
        case .performance: "Health"
        case .smartDevClean: "Everything"
        case .developerAI: "Caches"
        case .devProcesses: "Processes"
        default: title
        }
    }

    /// The sidebar entry this screen lives under.
    var hub: Hub { Hub.allCases.first { $0.modules.contains(self) } ?? .home }

    /// One sidebar entry. Screens that answer the same question share one, with a switch at the
    /// top of the window, so the sidebar stays short enough to take in at a glance.
    enum Hub: String, CaseIterable, Identifiable {
        case home, space, files, apps, performance
        case devClean, code, running, models, grew

        var id: String { rawValue }

        var modules: [AppModule] {
            switch self {
            case .home: [.smartScan]
            case .space: [.spaceMap]
            case .files: [.oldLargeFiles, .duplicates]
            case .apps: [.uninstaller, .updater]
            case .performance: [.performance, .memory]
            case .devClean: [.smartDevClean, .developerAI]
            case .code: [.projects, .worktrees]
            case .running: [.simulators, .devProcesses]
            case .models: [.models]
            case .grew: [.whatGrew]
            }
        }

        var title: String {
            switch self {
            case .home: "Home"
            case .space: "Space Map"
            case .files: "Files"
            case .apps: "Apps"
            case .performance: "Performance"
            case .devClean: "Dev Clean"
            case .code: "Code"
            case .running: "Running"
            case .models: "Models"
            case .grew: "What Grew"
            }
        }

        var symbol: String {
            switch self {
            case .files: "doc.on.doc"
            case .apps: "square.grid.2x2"
            case .code: "chevron.left.forwardslash.chevron.right"
            case .running: "play.rectangle.on.rectangle"
            default: modules[0].symbol
            }
        }

        var accent: AccentHue { modules[0].accent }

        var summary: String { modules.map(\.summary).joined(separator: ". ") }
    }
}

/// The two halves of the app. General is for everyone's Mac; Dev is for the clutter that code,
/// simulators, agents and local models leave behind. Each has its own sidebar and look.
enum AppMode: String, CaseIterable, Identifiable, Hashable {
    case general, dev

    var id: String { rawValue }
    var title: String { self == .general ? "General" : "Dev" }

    var hubs: [AppModule.Hub] {
        switch self {
        case .general: [.home, .space, .files, .apps, .performance]
        case .dev: [.devClean, .code, .running, .models, .grew]
        }
    }

    var firstModule: AppModule { self == .general ? .smartScan : .smartDevClean }
    var accent: AccentHue { self == .general ? .brand : .dev }
}
