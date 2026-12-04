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
        case .overview: [.dashboard, .smartCare, .storageAnalyzer]
        case .cleanup: [.smartJunk, .duplicates, .similarPhotos, .largeOldFiles, .downloads, .cloudDownloads, .developerCleanup]
        case .management: [.fileBrowser, .applications, .cleanupHistory, .trash]
        case .health: [.diagnostics, .securityCheck, .settings]
        }
    }
}

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case dashboard
    case smartCare
    case storageAnalyzer
    case smartJunk
    case duplicates
    case similarPhotos
    case largeOldFiles
    case downloads
    case cloudDownloads
    case developerCleanup
    case fileBrowser
    case applications
    case cleanupHistory
    case trash
    case diagnostics
    case securityCheck
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .smartCare: "Smart Care"
        case .storageAnalyzer: "Storage Analyzer"
        case .smartJunk: "Smart Junk Cleaner"
        case .duplicates: "Duplicate Finder"
        case .similarPhotos: "Similar Photos"
        case .largeOldFiles: "Large & Old Files"
        case .downloads: "Downloads"
        case .cloudDownloads: "iCloud Downloads"
        case .developerCleanup: "Developer Cleanup"
        case .fileBrowser: "File Browser"
        case .applications: "Applications"
        case .cleanupHistory: "Cleanup History"
        case .trash: "Trash"
        case .diagnostics: "System Diagnostics"
        case .securityCheck: "Security Check"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.33percent"
        case .smartCare: "wand.and.sparkles"
        case .storageAnalyzer: "chart.pie"
        case .smartJunk: "sparkles"
        case .duplicates: "square.on.square"
        case .similarPhotos: "photo.on.rectangle.angled"
        case .largeOldFiles: "doc.badge.clock"
        case .downloads: "arrow.down.circle"
        case .cloudDownloads: "icloud.and.arrow.down"
        case .developerCleanup: "hammer"
        case .fileBrowser: "folder"
        case .applications: "square.grid.2x2"
        case .cleanupHistory: "clock.arrow.circlepath"
        case .trash: "trash"
        case .diagnostics: "stethoscope"
        case .securityCheck: "checkmark.shield"
        case .settings: "gearshape"
        }
    }

    /// Modules that show results from the latest scan, so they show scan progress too.
    var usesScanResults: Bool {
        switch self {
        case .smartCare, .storageAnalyzer, .largeOldFiles, .downloads, .cloudDownloads, .smartJunk, .duplicates, .similarPhotos, .developerCleanup, .diagnostics: true
        default: false
        }
    }
}
