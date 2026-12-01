import Foundation
import os
import UserNotifications

/// Whether MacCare may show notifications.
enum NotificationPermission: Equatable, Sendable {
    case notDetermined
    case allowed
    case denied
}

/// Shows notifications. Replaced in tests.
@MainActor
protocol UserNotifying: AnyObject {
    /// Called with a notification's destination when you click it.
    var onOpen: ((String?) -> Void)? { get set }
    func permission() async -> NotificationPermission
    /// Asks macOS for permission if it hasn't been asked yet. Returns whether notifications are allowed.
    func requestPermission() async -> Bool
    func post(_ notification: AppNotification) async
}

/// Notifications through the Notification Center. Must be created before the app finishes
/// launching, so clicking a notification that launched MacCare is delivered.
@MainActor
final class SystemNotifier: NSObject, UserNotifying, UNUserNotificationCenterDelegate {
    var onOpen: ((String?) -> Void)?
    /// A click that arrived before anyone was listening, as when the click launched MacCare.
    private var pendingDestination: String??

    private nonisolated static let destinationKey = "destination"
    private var center: UNUserNotificationCenter { .current() }

    override init() {
        super.init()
        center.delegate = self
    }

    func permission() async -> NotificationPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .authorized, .provisional: .allowed
        default: .denied
        }
    }

    func requestPermission() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            Logger.app.error("Notification permission request failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func post(_ notification: AppNotification) async {
        guard await permission() == .allowed else { return }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        if let destination = notification.destination {
            content.userInfo = [Self.destinationKey: destination]
        }
        do {
            try await center.add(UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil))
        } catch {
            Logger.app.error("Posting a notification failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Delivers a click that arrived before `onOpen` was set.
    func deliverPendingOpen() {
        guard let destination = pendingDestination, let onOpen else { return }
        pendingDestination = nil
        onOpen(destination)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let destination = response.notification.request.content.userInfo[Self.destinationKey] as? String
        await MainActor.run {
            if let onOpen {
                onOpen(destination)
            } else {
                pendingDestination = .some(destination)
            }
        }
    }
}

/// Shows nothing. Used for UI tests, which must never show real notifications.
@MainActor
final class SilentNotifier: UserNotifying {
    var onOpen: ((String?) -> Void)?
    private(set) var posted: [AppNotification] = []
    var currentPermission: NotificationPermission = .allowed

    func permission() async -> NotificationPermission { currentPermission }
    func requestPermission() async -> Bool { currentPermission == .allowed }
    func post(_ notification: AppNotification) async { posted.append(notification) }
}
