import Foundation

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview, cleanup, management, health

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .cleanup: "Cleanup"
        case .management: "Management"
        case .health: "Health"
        }
    }

    var items: [SidebarItem] {
        switch self {
        case .overview: [.dashboard, .storageAnalyzer]
        case .cleanup: [.smartJunk, .duplicates, .largeOldFiles, .developerCleanup]
        case .management: [.fileBrowser, .applications, .cleanupHistory]
        case .health: [.diagnostics, .settings]
        }
    }
}

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case dashboard
    case storageAnalyzer
    case smartJunk
    case duplicates
    case largeOldFiles
    case developerCleanup
    case fileBrowser
    case applications
    case cleanupHistory
    case diagnostics
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .storageAnalyzer: "Storage Analyzer"
        case .smartJunk: "Smart Junk Cleaner"
        case .duplicates: "Duplicate Finder"
        case .largeOldFiles: "Large & Old Files"
        case .developerCleanup: "Developer Cleanup"
        case .fileBrowser: "File Browser"
        case .applications: "Applications"
        case .cleanupHistory: "Cleanup History"
        case .diagnostics: "System Diagnostics"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.33percent"
        case .storageAnalyzer: "chart.pie"
        case .smartJunk: "sparkles"
        case .duplicates: "square.on.square"
        case .largeOldFiles: "doc.badge.clock"
        case .developerCleanup: "hammer"
        case .fileBrowser: "folder"
        case .applications: "square.grid.2x2"
        case .cleanupHistory: "clock.arrow.circlepath"
        case .diagnostics: "stethoscope"
        case .settings: "gearshape"
        }
    }

    /// The development phase in which this module is built, or `nil` if it's available now.
    var plannedPhase: Int? {
        switch self {
        case .dashboard, .storageAnalyzer, .fileBrowser, .largeOldFiles, .settings,
             .smartJunk, .duplicates, .developerCleanup: nil
        case .applications, .cleanupHistory, .diagnostics: 5
        }
    }

    /// Modules that show results from the latest scan, so they show scan progress too.
    var usesScanResults: Bool {
        switch self {
        case .storageAnalyzer, .largeOldFiles, .smartJunk, .duplicates, .developerCleanup: true
        default: false
        }
    }

    var plannedDescription: String {
        switch self {
        case .fileBrowser: "Browse folders with checkboxes, Quick Look, Reveal in Finder, and safe Move to Trash."
        case .applications: "List installed apps, their support files and leftovers, and uninstall them with a preview first."
        case .cleanupHistory: "Review every item MacCare moved to the Trash, and find it there to restore it."
        case .diagnostics: "Check for broken symbolic links, unreadable files, incomplete downloads and low-storage conditions."
        default: ""
        }
    }
}
