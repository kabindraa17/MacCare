import AppKit

/// Speaks short messages through VoiceOver, for work that finishes while the user may be elsewhere,
/// such as a scan or a cleanup. Does nothing when VoiceOver is off.
@MainActor
enum Announcer {
    static func announce(_ message: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}
