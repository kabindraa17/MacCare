import Foundation
import ServiceManagement

/// Whether MacCare opens when you log in. macOS keeps this setting, not MacCare.
enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case disabled
    /// Turned on, but waiting for you to allow it in System Settings > General > Login Items.
    case requiresApproval
}

/// Adds or removes MacCare as a login item. Replaced in tests.
@MainActor
protocol LoginItemManaging: AnyObject {
    var status: LoginItemStatus { get }
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettings()
}

/// The main app as a login item, through `SMAppService`.
@MainActor
final class SystemLoginItem: LoginItemManaging {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        default: .disabled
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Remembers the setting in memory only. Used for UI tests, which must never change login items.
@MainActor
final class InMemoryLoginItem: LoginItemManaging {
    var status: LoginItemStatus = .disabled

    func setEnabled(_ enabled: Bool) throws {
        status = enabled ? .enabled : .disabled
    }

    func openSystemSettings() {}
}
