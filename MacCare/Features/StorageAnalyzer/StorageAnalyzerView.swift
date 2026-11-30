import SwiftUI

struct StorageAnalyzerView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var model = appState.analyzer
        let locations = appState.locations.locations
        let selected = appState.locations.location(id: model.selectedLocationID)

        content(selected: selected)
            .navigationTitle("Storage Analyzer")
            .toolbar {
                ToolbarItemGroup {
                    if !locations.isEmpty {
                        Picker("Folder", selection: $model.selectedLocationID) {
                            ForEach(locations) { location in
                                Label(location.displayName, systemImage: "folder")
                                    .tag(location.id as UUID?)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(minWidth: 160)
                        .disabled(appState.scan.isScanning)
                        .help("Folder to scan")
                    }

                    Button("Add Folder…", systemImage: "folder.badge.plus") { addFolders() }
                        .disabled(appState.scan.isScanning)
                        .help("Give MacCare access to another folder")

                    if appState.scan.isScanning {
                        Button("Stop", systemImage: "stop.fill") { appState.scan.cancel() }
                            .help("Cancel the scan")
                    } else {
                        Button("Scan", systemImage: "play.fill") {
                            if let selected { appState.startScan(of: selected) }
                        }
                        .disabled(selected == nil)
                        .keyboardShortcut("r", modifiers: .command)
                        .help("Scan the selected folder (⌘R)")
                    }
                }
            }
            .onChange(of: locations) { _, newValue in
                model.ensureSelection(in: newValue)
            }
    }

    @ViewBuilder
    private func content(selected: ScanLocation?) -> some View {
        switch appState.scan.phase {
        case .scanning(let location, let progress):
            ScanProgressView(location: location, progress: progress) { appState.scan.cancel() }

        case .completed(let location, let result):
            ScanResultView(location: location, result: result, model: appState.analyzer, operations: appState.analyzerFiles)

        case .cancelled(let location):
            ContentUnavailableView {
                Label("Scan Cancelled", systemImage: "xmark.circle")
            } description: {
                Text("The scan of “\(location.displayName)” was cancelled. No files were changed.")
            } actions: {
                Button("Scan Again") { appState.startScan(of: location) }
            }

        case .failed(let location, let message):
            ContentUnavailableView {
                Label("Scan Failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { appState.startScan(of: location) }
                Button("Manage Folders…") { appState.selection = .settings }
            }

        case .idle:
            if !appState.locations.isLoaded {
                ProgressView()
            } else if let selected {
                ContentUnavailableView {
                    Label("Ready to Scan", systemImage: "internaldrive")
                } description: {
                    Text("Scan “\(selected.displayName)” to see which folders and files use the most space. Scanning reads file sizes and dates only. It never changes or deletes anything.")
                } actions: {
                    Button("Scan “\(selected.displayName)”") { appState.startScan(of: selected) }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                NoLocationsView { addFolders() }
            }
        }
    }

    private func addFolders() {
        Task {
            let added = await appState.locations.addFolders()
            if let first = added.first {
                appState.analyzer.selectedLocationID = first.id
            }
        }
    }
}

private struct NoLocationsView: View {
    let onChoose: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Choose a Folder to Scan", systemImage: "folder.badge.questionmark")
        } description: {
            Text("MacCare runs in the macOS App Sandbox and can only read folders you choose. Choosing your Home folder lets MacCare analyze most of your personal files. MacCare remembers access securely, and you can remove it any time in Settings.")
        } actions: {
            Button("Choose Folder…", action: onChoose)
                .buttonStyle(.borderedProminent)
        }
    }
}
