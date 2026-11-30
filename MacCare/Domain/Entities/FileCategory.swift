import Foundation
import UniformTypeIdentifiers

/// Broad storage categories used for breakdowns.
///
/// Classification uses the item's Uniform Type (`URLResourceKey.contentTypeKey`), which macOS
/// derives from the extension and other metadata, plus context: files inside an application
/// bundle count as Applications regardless of their individual types.
enum FileCategory: String, Codable, Sendable, CaseIterable, Identifiable, CodingKeyRepresentable {
    case applications
    case documents
    case images
    case video
    case audio
    case archives
    case developer
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .applications: "Applications"
        case .documents: "Documents"
        case .images: "Images"
        case .video: "Video"
        case .audio: "Audio"
        case .archives: "Archives & Disk Images"
        case .developer: "Source & Scripts"
        case .other: "Other"
        }
    }

    static func classify(_ type: UTType?) -> FileCategory {
        guard let type else { return .other }
        if type.conforms(to: .application) || type.conforms(to: .applicationBundle) { return .applications }
        if type.conforms(to: .image) { return .images }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archives }
        // Check source code before documents: source files also conform to plain text.
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) { return .developer }
        if type.conforms(to: .pdf) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet)
            || type.conforms(to: .rtf) || type.conforms(to: .text) || type.conforms(to: .epub)
            || type.conforms(to: .compositeContent) {
            return .documents
        }
        return .other
    }
}
