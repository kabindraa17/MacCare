import SwiftUI

struct DashboardView: View {
    @Environment(AppState.self) private var appState

    private let columns = [GridItem(.adaptive(minimum: 340), spacing: 16, alignment: .top)]

    var body: some View {
        let summary = appState.scan.lastSummary

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DiskOverviewCard(state: appState.dashboard.volume) { appState.selection = .diagnostics }

                if let reminder = appState.trash.reminder {
                    TrashReminderCard(
                        reminder: reminder,
                        onShowInFinder: appState.trash.showInFinder,
                        onShowHistory: { appState.selection = .cleanupHistory }
                    )
                }

                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    LastScanCard(
                        summary: summary,
                        isScanning: appState.scan.isScanning,
                        canRescan: rescanLocation(for: summary) != nil,
                        onOpenAnalyzer: { appState.selection = .storageAnalyzer },
                        onRescan: {
                            if let location = rescanLocation(for: summary) { appState.startScan(of: location) }
                        }
                    )
                    CategoryBreakdownCard(summary: summary)
                    LargestItemsCard(summary: summary)
                    ScanChangesCard(
                        summary: summary,
                        comparison: appState.scan.latestComparison,
                        canShowInAnalyzer: appState.scan.latestComparison.map(appState.canShowInAnalyzer) ?? false,
                        onShowInAnalyzer: { change in
                            if let comparison = appState.scan.latestComparison { appState.showInAnalyzer(change, of: comparison) }
                        },
                        onShowInFinder: { change in
                            if let comparison = appState.scan.latestComparison { appState.showInFinder(change, of: comparison) }
                        }
                    )
                    CleanupInsightsCard(
                        summary: summary,
                        activity: appState.dashboard.cleanupActivity,
                        unusedApps: unusedApps,
                        onNavigate: { appState.selection = $0 },
                        onShowUnusedApps: {
                            appState.applications.showUnusedApps()
                            appState.selection = .applications
                        }
                    )
                }
            }
            .padding(20)
        }
        .navigationTitle("Dashboard")
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { appState.dashboard.refresh() }
                    .help("Refresh disk information")
            }
        }
        .onAppear {
            appState.dashboard.refresh()
            Task { await appState.trash.refreshIfStale() }
        }
    }

    /// Apps not opened in six months, once Applications has listed them and macOS recorded use.
    private var unusedApps: (count: Int, bytes: Int64)? {
        let applications = appState.applications
        guard applications.appsState == .loaded, applications.isUsageRecorded else { return nil }
        let unused = applications.unusedApps(.notOpenedIn6Months)
        return (unused.count, applications.bytes(of: unused))
    }

    private func rescanLocation(for summary: ScanSummary?) -> ScanLocation? {
        appState.locations.location(id: summary?.locationID)
    }
}
