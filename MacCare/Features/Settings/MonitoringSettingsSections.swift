import SwiftUI

/// Menu bar, opening at login, and low-storage notifications.
struct MonitoringSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let monitoring = appState.monitoring
        let settings = appState.settings

        Section {
            Toggle("Show MacCare in the menu bar", isOn: SettingsView.binding(\.showInMenuBar, in: settings))
                .accessibilityIdentifier("settings.showInMenuBar")

            Toggle("Open MacCare at login", isOn: Binding(
                get: { monitoring.loginItemStatus != .disabled },
                set: { enabled in
                    do {
                        try monitoring.setOpensAtLogin(enabled)
                    } catch {
                        appState.errors.present(enabled ? "Couldn't Open MacCare at Login" : "Couldn't Stop Opening MacCare at Login", error)
                    }
                }
            ))
            .accessibilityIdentifier("settings.openAtLogin")
            if monitoring.loginItemStatus == .requiresApproval {
                PermissionNote(
                    text: "macOS needs your approval before MacCare can open at login.",
                    buttonTitle: "Open Login Items Settings…",
                    action: monitoring.openLoginItemsSettings
                )
            }

            Picker("Notify me", selection: SettingsView.binding(\.lowStorageAlert, in: settings)) {
                ForEach(LowStorageAlert.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.lowStorageAlert")
            if settings.preferences.needsNotifications && monitoring.notificationPermission == .denied {
                PermissionNote(
                    text: "Notifications are turned off for MacCare in System Settings.",
                    buttonTitle: "Open Notification Settings…",
                    action: SystemSettingsLink.openNotifications
                )
            }
        } header: {
            Text("Menu Bar & Notifications")
        } footer: {
            Text("While MacCare is open, it checks the startup disk every few minutes and notifies you once when free space runs low, again if it gets worse, and once a day while the disk is almost full. Keep it in the menu bar or open it at login to keep watching after you close the window.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Scanning a folder by itself every day or week.
struct AutomaticScanSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let settings = appState.settings
        let preferences = settings.preferences
        let locations = appState.locations.locations
        let isOn = preferences.automaticScanFrequency != .never

        Section {
            Picker("Scan automatically", selection: Binding(
                get: { preferences.automaticScanFrequency },
                set: { frequency in
                    settings.update {
                        $0.automaticScanFrequency = frequency
                        // Start with the folder you scanned last, so turning this on just works.
                        if frequency != .never, appState.locations.location(id: $0.automaticScanLocationID) == nil {
                            $0.automaticScanLocationID = appState.scan.lastSummary?.locationID.flatMap {
                                appState.locations.location(id: $0)?.id
                            } ?? locations.first?.id
                        }
                    }
                }
            )) {
                ForEach(AutomaticScanFrequency.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.automaticScanFrequency")

            if isOn {
                // A folder removed from Scan Locations reads as none, so the picker shows "Choose a
                // Folder" instead of a selection that matches no row.
                Picker("Folder", selection: Binding(
                    get: { appState.locations.location(id: settings.preferences.automaticScanLocationID)?.id },
                    set: { id in settings.update { $0.automaticScanLocationID = id } }
                )) {
                    if appState.locations.location(id: preferences.automaticScanLocationID) == nil {
                        Text("Choose a Folder").tag(UUID?.none)
                    }
                    ForEach(locations) { Text($0.displayName).tag(Optional($0.id)) }
                }
                .accessibilityIdentifier("settings.automaticScanLocation")
                Toggle("Notify me when a scan finishes", isOn: SettingsView.binding(\.notifyAfterAutomaticScan, in: settings))
                    .accessibilityIdentifier("settings.notifyAfterAutomaticScan")
                if let status = appState.monitoring.automaticScanStatus, status != .off {
                    Label(status.explanation, systemImage: "clock")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Automatic Scans")
        } footer: {
            Text("Automatic scans run only while MacCare is open. A new scan clears every checkbox, so a scan that's due waits until you're using another app and nothing is checked. Scans only measure. Nothing is moved to the Trash without you.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct PermissionNote: View {
    let text: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout)
            Spacer()
            Button(buttonTitle, action: action)
        }
    }
}
