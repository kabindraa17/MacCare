import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook
    @State private var isConfirmingClearHistory = false
    @State private var isConfirmingReset = false

    var body: some View {
        let settings = appState.settings
        let preferences = settings.preferences
        let locations = appState.locations.locations

        Form {
            Section {
                if locations.isEmpty {
                    Text("No folders yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(locations) { location in
                    FolderRow(
                        path: location.path,
                        name: location.displayName,
                        systemImage: "folder.fill",
                        removeHelp: "Remove MacCare's access to this folder",
                        problem: appState.locations.unavailable[location.id],
                        onLocate: { Task { await appState.locations.locateAgain(location) } }
                    ) {
                        Task { await appState.locations.remove(location) }
                    }
                }
                Button("Add Folder…") {
                    Task { await appState.locations.addFolders() }
                }
            } header: {
                Text("Scan Locations")
            } footer: {
                footer("MacCare can only read folders listed here. Removing a folder only removes MacCare's saved access. The folder itself isn't touched.")
            }

            MonitoringSection()

            AutomaticScanSection()

            Section("Appearance") {
                Picker("Appearance", selection: binding(\.appearance)) {
                    ForEach(AppearancePreference.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Toggle("Include hidden files", isOn: binding(\.includeHiddenFiles))
                ForEach(preferences.excludedFolders, id: \.self) { path in
                    FolderRow(path: path, name: (path as NSString).lastPathComponent, systemImage: "eye.slash", removeHelp: "Scan this folder again") {
                        settings.removeExcludedFolder(path)
                    }
                }
                Button("Exclude Folder…") {
                    Task {
                        let urls = await appState.locations.chooseFolders(
                            prompt: "Exclude",
                            message: "Choose folders scans should skip. Their contents won't be measured or listed anywhere in MacCare."
                        )
                        settings.addExcludedFolders(urls)
                    }
                }
            } header: {
                Text("Scanning")
            } footer: {
                footer("Hidden files are included by default so totals match real disk usage. Excluded folders are skipped entirely, so they don't count toward sizes. Changes apply to the next scan.")
            }

            Section {
                Picker("Large files are at least", selection: binding(\.largeFileSize)) {
                    ForEach(UserPreferences.largeFileSizeChoices, id: \.self) { Text($0.formattedBytes).tag($0) }
                }
                Picker("Old files haven't changed for", selection: binding(\.oldFileDays)) {
                    ForEach(UserPreferences.oldFileDayChoices, id: \.self) { days in
                        Text(days.map(Self.ageTitle) ?? "Any Time").tag(days)
                    }
                }
            } header: {
                Text("Large & Old Files")
            } footer: {
                footer("Large & Old Files starts with these filters, and the dashboard counts files at least this large. The dashboard figure updates after the next scan.")
            }

            Section {
                Picker("Double-clicking a file", selection: $doubleClickAction) {
                    ForEach(DoubleClickAction.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Files")
            } footer: {
                footer("Double-clicking a folder always opens it in MacCare. Quick Look previews without launching other apps. Press Space to preview the highlighted items at any time.")
            }

            Section {
                if preferences.protectedFolders.isEmpty {
                    Text("No protected folders.")
                        .foregroundStyle(.secondary)
                }
                ForEach(preferences.protectedFolders, id: \.self) { path in
                    FolderRow(path: path, name: (path as NSString).lastPathComponent, systemImage: "lock.fill", removeHelp: "Stop protecting this folder") {
                        settings.removeProtectedFolder(path)
                    }
                }
                Button("Protect Folder…") {
                    Task {
                        let urls = await appState.locations.chooseFolders(
                            prompt: "Protect",
                            message: "Choose folders MacCare must never move to the Trash. Everything inside them is protected too."
                        )
                        settings.addProtectedFolders(urls)
                    }
                }
            } header: {
                Text("Protected Folders")
            } footer: {
                footer("MacCare never moves a protected folder, anything inside it, or a folder that contains it to the Trash, whichever feature selected it. macOS system folders and essential folders such as Documents and Library are always protected.")
            }

            Section {
                Picker("Keep history for", selection: binding(\.historyRetention)) {
                    ForEach(HistoryRetention.allCases) { Text($0.title).tag($0) }
                }
                Button("Clear History…") { isConfirmingClearHistory = true }
                    .disabled(appState.history.isLoaded && appState.history.records.isEmpty)
            } header: {
                Text("Cleanup History")
            } footer: {
                footer("Older records are removed automatically. Removing records never affects the items themselves, which stay in the Trash until you empty it.")
            }

            Section("Privacy & Permissions") {
                LabeledContent("App Sandbox", value: "On")
                LabeledContent("Network access", value: "None. All analysis happens on this Mac.")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Full Disk Access (optional)")
                    Text("macOS protects some data inside your Library folder, such as Mail, Messages, Safari and other apps' containers, and the Trash. Without Full Disk Access, MacCare lists those items as unreadable and doesn't guess their size, and it can't check what's still in the Trash.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Open Full Disk Access Settings…") { SystemSettingsLink.openFullDiskAccess() }
            }

            Section {
                HStack(spacing: 12) {
                    AnimationView(animation: .settings, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Welcome Guide")
                        Text("What MacCare does, how it keeps your files safe, and the access it needs.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show Guide") { appState.showsWelcome = true }
                        .accessibilityIdentifier("settings.showWelcome")
                }
            }

            Section {
                Button("Restore Default Settings…") { isConfirmingReset = true }
            } footer: {
                footer("Restores every setting on this page except your scan locations, opening at login, and the history itself.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .confirmationDialog("Clear the Cleanup History?", isPresented: $isConfirmingClearHistory) {
            Button("Clear History", role: .destructive) {
                Task { await appState.history.clearHistory() }
            }
        } message: {
            Text("MacCare forgets every record. Items in the Trash stay there, and you can still restore them in Finder.")
        }
        .confirmationDialog("Restore Default Settings?", isPresented: $isConfirmingReset) {
            Button("Restore Defaults", role: .destructive) {
                settings.resetToDefaults()
                doubleClickAction = .quickLook
            }
        } message: {
            Text("Excluded and protected folders are removed from the lists, and every other setting returns to its default.")
        }
        .task {
            appState.monitoring.refreshLoginItem()
            await appState.monitoring.refreshPermission()
            _ = await appState.locations.openAllAccess()
            if !appState.history.isLoaded { await appState.history.load() }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<UserPreferences, Value>) -> Binding<Value> {
        Self.binding(keyPath, in: appState.settings)
    }

    static func binding<Value>(_ keyPath: WritableKeyPath<UserPreferences, Value>, in settings: SettingsModel) -> Binding<Value> {
        Binding(
            get: { settings.preferences[keyPath: keyPath] },
            set: { value in settings.update { $0[keyPath: keyPath] = value } }
        )
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
    }

    private static func ageTitle(_ days: Int) -> String {
        switch days {
        case 30: "1 Month"
        case 90: "3 Months"
        case 180: "6 Months"
        case 365: "1 Year"
        case 730: "2 Years"
        default: "\(days) Days"
        }
    }
}

private struct FolderRow: View {
    let path: String
    let name: String
    let systemImage: String
    let removeHelp: String
    /// Why MacCare can't open this folder, if it can't.
    var problem: String?
    var onLocate: (() -> Void)?
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: problem == nil ? systemImage : "exclamationmark.triangle.fill")
                .foregroundStyle(problem == nil ? Color.accentColor : Color.orange)
                .frame(width: 18)
                .accessibilityLabel(problem == nil ? "" : "Unavailable")
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
                if let problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if problem != nil, let onLocate {
                Button("Locate…", action: onLocate)
                    .help("Choose this folder again")
            }
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help(removeHelp)
            .accessibilityLabel("Remove \(name)")
        }
    }
}
