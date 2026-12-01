import SwiftUI

/// The menu bar icon. A warning symbol replaces the disk when storage is running low.
struct MenuBarLabel: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let level = appState.monitoring.health?.level ?? .good
        Image(systemName: level >= .warning ? "exclamationmark.triangle.fill" : "internaldrive")
            .accessibilityLabel(level >= .warning ? "MacCare: storage is low" : "MacCare")
            .onAppear {
                appState.openMainWindowAction = { openWindow(id: AppState.mainWindowID) }
            }
    }
}

/// The window that opens from the menu bar icon: free space, the latest scan, and shortcuts.
struct MenuBarContentView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DiskSection(volume: appState.monitoring.volume, health: appState.monitoring.health)
            if let reminder = appState.trash.reminder {
                TrashRow(reminder: reminder, onShow: appState.trash.showInFinder)
            }
            Divider()
            ScanSection()
            Divider()
            VStack(spacing: 2) {
                MenuRow(title: "Smart Care", systemImage: SidebarItem.smartCare.systemImage) { show(.smartCare) }
                    .accessibilityIdentifier("menuBar.smartCare")
                MenuRow(title: "Dashboard", systemImage: SidebarItem.dashboard.systemImage) { show(.dashboard) }
                    .accessibilityIdentifier("menuBar.dashboard")
                MenuRow(title: "Settings…", systemImage: SidebarItem.settings.systemImage) { show(.settings) }
                    .accessibilityIdentifier("menuBar.settings")
            }
            Divider()
            HStack {
                Button("Open MacCare") { show(nil) }
                    .accessibilityIdentifier("menuBar.open")
                Spacer()
                Button("Quit MacCare") { NSApp.terminate(nil) }
                    .accessibilityIdentifier("menuBar.quit")
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            // This window belongs to MacCare, so it stays hidden while MacCare is hidden (⌘H).
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            appState.openMainWindowAction = { openWindow(id: AppState.mainWindowID) }
            appState.monitoring.refreshVolume()
            Task { await appState.trash.refreshIfStale() }
        }
    }

    private func show(_ item: SidebarItem?) {
        dismiss()
        appState.open(destination: item?.rawValue)
    }
}

private struct DiskSection: View {
    let volume: VolumeInfo?
    let health: StorageHealth?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(volume?.name ?? "Startup Disk", systemImage: "internaldrive")
                    .font(.headline)
                Spacer()
                if let health {
                    Text("\(health.usableBytes.formattedBytes) available")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if let volume {
                let purgeable = volume.estimatedPurgeable ?? 0
                SegmentedCapacityBar(
                    segments: [
                        .init(title: "Used", bytes: volume.usedCapacity - purgeable, color: .accentColor),
                        .init(title: "Purgeable (estimated)", bytes: purgeable, color: .gray),
                    ],
                    total: volume.totalCapacity
                )
            } else {
                Text("MacCare can't read the startup disk's capacity.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let health, health.level >= .notice {
                HStack(alignment: .top, spacing: 6) {
                    HealthIcon(level: health.level)
                    Text(health.title)
                        .font(.callout)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Space from MacCare's cleanups that's freed only when you empty the Trash.
private struct TrashRow: View {
    let reminder: TrashReminder
    let onShow: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(reminder.shortMessage)
                .font(.callout)
                .accessibilityIdentifier("menuBar.trashReminder")
                .help(reminder.message)
            Spacer()
            if !reminder.trashURLs.isEmpty {
                Button("Show", action: onShow)
                    .controlSize(.small)
                    .help("Show these items in Finder, where you can empty the Trash.")
                    .accessibilityIdentifier("menuBar.showTrash")
            }
        }
    }
}

private struct ScanSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch appState.scan.phase {
            case .scanning(let location, let progress):
                HStack {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Scanning \(location.displayName)…")
                        Text("\(progress.filesVisited.formatted()) files, \(progress.allocatedBytes.formattedBytes)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Button("Stop") { appState.scan.cancel() }
                        .controlSize(.small)
                }
            default:
                lastScan
            }
            if appState.settings.preferences.automaticScanFrequency != .never,
               let status = appState.monitoring.automaticScanStatus {
                Text(status.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var lastScan: some View {
        if let summary = appState.scan.lastSummary {
            let location = appState.locations.location(id: summary.locationID)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(summary.rootName)
                    Text("\(summary.allocatedSize.formattedBytes), scanned \(summary.scannedAt.formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let location {
                    Button("Scan Again") { appState.startScan(of: location, showAnalyzer: false) }
                        .controlSize(.small)
                        .accessibilityIdentifier("menuBar.scanAgain")
                        .disabled(appState.locations.unavailable[location.id] != nil)
                }
            }
        } else {
            Text("No scans yet. Open MacCare to choose a folder to scan.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private struct MenuRow: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .background(isHovered ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
