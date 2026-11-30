import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        let locations = appState.locations.locations

        Form {
            Section {
                if locations.isEmpty {
                    Text("No folders yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(locations) { location in
                    LocationRow(location: location) {
                        Task { await appState.locations.remove(location) }
                    }
                }
                Button("Add Folder…") {
                    Task { await appState.locations.addFolders() }
                }
            } header: {
                Text("Scan Locations")
            } footer: {
                Text("MacCare can only read folders listed here. Removing a folder only removes MacCare's saved access. The folder itself isn't touched.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Double-clicking a file", selection: $doubleClickAction) {
                    ForEach(DoubleClickAction.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Files")
            } footer: {
                Text("Double-clicking a folder always opens it in MacCare. Quick Look previews without launching other apps. Press Space to preview the highlighted items at any time.")
                    .foregroundStyle(.secondary)
            }

            Section("Privacy & Permissions") {
                LabeledContent("App Sandbox", value: "On")
                LabeledContent("Network access", value: "None. All analysis happens on this Mac.")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Full Disk Access (optional)")
                    Text("macOS protects some data inside your Library folder, such as Mail, Messages, Safari and other apps' containers. Without Full Disk Access, MacCare lists those items as unreadable and doesn't guess their size.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Open Full Disk Access Settings…") { SystemSettingsLink.openFullDiskAccess() }
            }

            Section {
                Text("Appearance, size and age thresholds, exclusions, protected folders and history retention arrive in Phase 5.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }
}

private struct LocationRow: View {
    let location: ScanLocation
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(location.displayName)
                Text(location.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(location.path)
            }
            Spacer()
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove MacCare's access to this folder")
            .accessibilityLabel("Remove \(location.displayName)")
        }
    }
}
