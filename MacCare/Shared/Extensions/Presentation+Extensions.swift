import SwiftUI

extension Int64 {
    /// File-style byte count, matching Finder (decimal units).
    var formattedBytes: String { formatted(.byteCount(style: .file)) }
}

extension FileCategory {
    var color: Color {
        switch self {
        case .applications: .blue
        case .documents: .orange
        case .images: .pink
        case .video: .purple
        case .audio: .red
        case .archives: .brown
        case .developer: .green
        case .other: .gray
        }
    }

    var systemImage: String {
        switch self {
        case .applications: "app"
        case .documents: "doc.text"
        case .images: "photo"
        case .video: "film"
        case .audio: "music.note"
        case .archives: "archivebox"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .other: "doc"
        }
    }
}

extension FileNode {
    var systemImage: String {
        switch kind {
        case .directory: flags.contains(.otherVolume) ? "externaldrive" : "folder.fill"
        case .package: category == .applications ? "app.dashed" : "shippingbox"
        case .symlink: "arrow.up.right.square"
        case .file: category.systemImage
        }
    }

    var iconColor: Color {
        switch kind {
        case .directory: .accentColor
        case .package: category.color
        case .symlink: .secondary
        case .file: category.color
        }
    }
}
