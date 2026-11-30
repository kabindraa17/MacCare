import Foundation

enum MacCareError: LocalizedError, Sendable, Equatable {
    case notADirectory(path: String)
    case locationUnreadable(path: String, reason: String)
    case bookmarkCreationFailed(path: String, reason: String)
    case bookmarkResolutionFailed(name: String, reason: String)
    case volumeInfoUnavailable(path: String)
    case persistenceFailed(reason: String)

    var errorDescription: String? {
        switch self {
        case .notADirectory(let path):
            "“\(path)” is not a folder."
        case .locationUnreadable(let path, let reason):
            "MacCare couldn't read “\(path)”. \(reason)"
        case .bookmarkCreationFailed(let path, let reason):
            "MacCare couldn't save access to “\(path)”. \(reason)"
        case .bookmarkResolutionFailed(let name, let reason):
            "MacCare couldn't find “\(name)”. It may have been moved, renamed, or deleted. \(reason)"
        case .volumeInfoUnavailable(let path):
            "macOS didn't report capacity information for the volume containing “\(path)”."
        case .persistenceFailed(let reason):
            "MacCare couldn't save or load its data. \(reason)"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .bookmarkResolutionFailed:
            "Remove the folder in Settings and add it again."
        case .locationUnreadable:
            "Make sure the folder still exists, then add it again in Settings if necessary."
        default:
            nil
        }
    }
}
