import AppKit
import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var appState = appState

        NavigationSplitView {
            SidebarView(selection: $appState.selection, isScanning: appState.scan.isScanning)
        } detail: {
            detail(for: appState.selection ?? .dashboard)
        }
        .alert(
            appState.errors.current?.title ?? "Error",
            isPresented: Binding(
                get: { appState.errors.current != nil },
                set: { if !$0 { appState.errors.dismissCurrent() } }
            ),
            presenting: appState.errors.current
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
        .sheet(isPresented: Binding(get: { appState.showsWelcome }, set: { if !$0 { appState.finishWelcome() } })) {
            WelcomeView()
        }
        .task {
            appState.openMainWindowAction = { openWindow(id: AppState.mainWindowID) }
            await appState.bootstrap()
        }
        .onChange(of: appState.settings.preferences.appearance, initial: true) { _, appearance in
            NSApplication.shared.appearance = switch appearance {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    @ViewBuilder
    private func detail(for item: SidebarItem) -> some View {
        switch item {
        case .dashboard:
            DashboardView()
        case .smartCare:
            SmartCareView()
        case .storageAnalyzer:
            StorageAnalyzerView()
        case .fileBrowser:
            FileBrowserView()
        case .largeOldFiles:
            LargeOldFilesView()
        case .downloads:
            DownloadsView()
        case .cloudDownloads:
            CloudDownloadsView()
        case .duplicates:
            DuplicatesView()
        case .similarPhotos:
            SimilarPhotosView()
        case .smartJunk:
            RuleCleanupView(module: .junk)
        case .developerCleanup:
            RuleCleanupView(module: .developer)
        case .applications:
            ApplicationsView()
        case .cleanupHistory:
            CleanupHistoryView()
        case .trash:
            TrashView()
        case .diagnostics:
            DiagnosticsView()
        case .securityCheck:
            SecurityCheckView()
        case .settings:
            SettingsView()
        }
    }
}

private struct SidebarView: View {
    @Binding var selection: SidebarItem?
    let isScanning: Bool

    var body: some View {
        List(selection: $selection) {
            ForEach(SidebarSection.allCases) { section in
                Section(section.title) {
                    ForEach(section.items) { item in
                        row(for: item)
                            .tag(item)
                            .accessibilityIdentifier("sidebar.\(item.rawValue)")
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 300)
    }

    private func row(for item: SidebarItem) -> some View {
        HStack {
            Label(item.title, systemImage: item.systemImage)
            Spacer()
            if item.usesScanResults && isScanning {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Scanning")
            }
        }
    }
}
