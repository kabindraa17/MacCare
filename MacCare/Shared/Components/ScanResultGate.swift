import SwiftUI

/// For features that work from the latest scan: shows the idle, scanning, cancelled and failed
/// states, and the feature's content once a scan has completed.
struct ScanResultGate<Content: View>: View {
    let idleTitle: String
    /// The feature showing the results, for its animation.
    let feature: SidebarItem
    let idleDescription: String
    @ViewBuilder let content: (ScanLocation, ScanResult) -> Content

    @Environment(AppState.self) private var appState

    var body: some View {
        let selected = appState.locations.location(id: appState.analyzer.selectedLocationID)

        switch appState.scan.phase {
        case .completed(let location, let result):
            content(location, result)

        case .scanning(let location, let progress):
            ScanProgressView(location: location, progress: progress) { appState.scan.cancel() }

        case .cancelled(let location):
            ContentUnavailableView {
                Label("Scan Cancelled", systemImage: "xmark.circle")
            } description: {
                Text("The scan of “\(location.displayName)” was cancelled. No files were changed.")
            } actions: {
                Button("Scan Again") { appState.startScan(of: location, showAnalyzer: false) }
            }

        case .failed(let location, let message):
            ContentUnavailableView {
                Label("Scan Failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { appState.startScan(of: location, showAnalyzer: false) }
                Button("Manage Folders…") { appState.selection = .settings }
            }

        case .idle:
            if !appState.locations.isLoaded {
                ProgressView()
            } else if let selected {
                AnimatedStatusView(idleTitle, animation: feature.animation, description: idleDescription) {
                    Button("Scan “\(selected.displayName)”") { appState.startScan(of: selected, showAnalyzer: false) }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ChooseFolderView { addFolders() }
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

/// Asks for a folder, for features that need one and don't have it yet.
struct ChooseFolderView: View {
    let choose: () -> Void

    var body: some View {
        AnimatedStatusView(
            "Choose a Folder to Scan",
            animation: .fileBrowser,
            description: "MacCare can only read folders you choose. Choosing your Home folder lets it look across most of your personal files, including the Library folder where apps keep caches."
        ) {
            Button("Choose Folder…", action: choose)
                .buttonStyle(.borderedProminent)
        }
    }
}

/// Toolbar controls for choosing the folder to scan and starting or stopping the scan.
struct ScanControls: View {
    /// Help for the Scan button, describing what the scan finds in this feature.
    let scanHelp: String

    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var analyzer = appState.analyzer
        let locations = appState.locations.locations
        let selected = appState.locations.location(id: analyzer.selectedLocationID)
        let isScanning = appState.scan.isScanning

        Group {
            if !locations.isEmpty {
                Picker("Folder", selection: $analyzer.selectedLocationID) {
                    ForEach(locations) { location in
                        Label(location.displayName, systemImage: "folder").tag(location.id as UUID?)
                    }
                }
                .pickerStyle(.menu)
                .frame(minWidth: 160)
                .disabled(isScanning)
                .help("Folder to scan")
            }

            if isScanning {
                Button("Stop", systemImage: "stop.fill") { appState.scan.cancel() }
                    .help("Cancel the scan")
            } else {
                Button("Scan", systemImage: "arrow.clockwise") {
                    if let selected { appState.startScan(of: selected, showAnalyzer: false) }
                }
                .disabled(selected == nil)
                .keyboardShortcut("r", modifiers: .command)
                .help("\(scanHelp) (⌘R)")
            }
        }
        .onChange(of: locations) { _, newValue in analyzer.ensureSelection(in: newValue) }
    }
}
