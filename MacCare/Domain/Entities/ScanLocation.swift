import Foundation

/// A folder the user explicitly granted MacCare access to, persisted as a security-scoped bookmark.
struct ScanLocation: Identifiable, Codable, Sendable, Hashable {
    let id: UUID
    var displayName: String
    /// Last known absolute path. Used for display and de-duplication. Access goes through `bookmarkData`.
    var path: String
    var bookmarkData: Data
    let addedAt: Date
}
