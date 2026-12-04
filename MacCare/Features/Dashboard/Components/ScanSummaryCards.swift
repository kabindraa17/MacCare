import Charts
import SwiftUI

struct LastScanCard: View {
    let summary: ScanSummary?
    let isScanning: Bool
    let canRescan: Bool
    let onOpenAnalyzer: () -> Void
    let onRescan: () -> Void

    var body: some View {
        Card(title: "Last Scan", systemImage: "magnifyingglass") {
            if let summary {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(summary.rootName, systemImage: "folder")
                            .font(.title3.weight(.semibold))
                        Spacer()
                        Text(summary.scannedAt, format: .relative(presentation: .named))
                            .foregroundStyle(.secondary)
                    }
                    Text(summary.rootPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(summary.rootPath)

                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        row("Estimated size on disk", summary.allocatedSize.formattedBytes)
                        row("Files", summary.statistics.fileCount.formatted())
                        row("Folders", summary.statistics.directoryCount.formatted())
                        row("Duration", Duration.seconds(summary.durationSeconds)
                            .formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated, fractionalPart: .show(length: 1))))
                    }
                    .font(.callout)

                    if summary.issueCount > 0 {
                        Label("\(summary.issueCount.formatted()) items couldn't be read, so totals may be low.", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }

                    HStack {
                        Button("Open Storage Analyzer", action: onOpenAnalyzer)
                        Button("Scan Again", action: onRescan)
                            .disabled(isScanning || !canRescan)
                            .accessibilityIdentifier("dashboard.scanAgain")
                    }
                    .padding(.top, 4)
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    AnimationView(animation: .storageAnalyzer, size: 56)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No scans yet. Choose a folder in the Storage Analyzer to see what's using space.")
                            .foregroundStyle(.secondary)
                        Button("Go to Storage Analyzer", action: onOpenAnalyzer)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

struct CategoryBreakdownCard: View {
    let summary: ScanSummary?

    var body: some View {
        Card(title: "File Types", systemImage: "chart.pie") {
            if let summary {
                let slices = DashboardViewModel.categorySlices(from: summary)
                if slices.isEmpty {
                    Text("The last scan found no files.")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 20) {
                            Chart(slices) { slice in
                                SectorMark(
                                    angle: .value("Size", Double(slice.bytes)),
                                    innerRadius: .ratio(0.6),
                                    angularInset: 1.5
                                )
                                .cornerRadius(3)
                                .foregroundStyle(slice.category.color)
                                .accessibilityLabel(slice.category.displayName)
                                .accessibilityValue(slice.bytes.formattedBytes)
                            }
                            .frame(width: 130, height: 130)

                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(slices) { slice in
                                    HStack(spacing: 6) {
                                        Circle().fill(slice.category.color).frame(width: 8, height: 8)
                                        Text(slice.category.displayName)
                                        Spacer(minLength: 8)
                                        Text(slice.bytes.formattedBytes)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.callout)
                                    .accessibilityElement(children: .combine)
                                }
                            }
                        }
                        Text("Files in “\(summary.rootName)” at the last scan. This doesn't cover the whole disk.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Run a scan to see which kinds of files use the most space.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct LargestItemsCard: View {
    let summary: ScanSummary?

    var body: some View {
        Card(title: "Largest Items", systemImage: "arrow.up.right.and.arrow.down.left.rectangle") {
            if let summary, let largest = summary.largestItems.first?.allocatedSize, largest > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(summary.largestItems.prefix(6)) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Label(item.name, systemImage: item.isDirectory ? "folder.fill" : "doc")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(item.allocatedSize.formattedBytes)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            SizeBar(fraction: Double(item.allocatedSize) / Double(largest))
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text("Top-level items in “\(summary.rootName)”.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Run a scan to see the largest folders and files.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Entry points to the cleanup modules. Shows "not analyzed" honestly instead of made-up numbers.
struct CleanupInsightsCard: View {
    let summary: ScanSummary?
    let activity: DashboardViewModel.CleanupActivity?
    /// Apps not opened in six months, once Applications has listed them.
    var unusedApps: (count: Int, bytes: Int64)? = nil
    let onNavigate: (SidebarItem) -> Void
    var onShowUnusedApps: () -> Void = {}

    var body: some View {
        Card(title: "Cleanup Insights", systemImage: "sparkles") {
            VStack(spacing: 0) {
                insightRow(
                    title: "Smart Care",
                    detail: "Junk, developer files and large files from the latest scan, with safe items checked",
                    systemImage: SidebarItem.smartCare.systemImage,
                    destination: .smartCare
                )
                Divider()
                insightRow(
                    title: "Large files",
                    detail: largeFilesDetail,
                    systemImage: "doc.badge.clock",
                    destination: .largeOldFiles
                )
                Divider()
                insightRow(
                    title: "Potentially recoverable",
                    detail: "Not estimated yet. Cleanup modules haven't been run.",
                    systemImage: "arrow.3.trianglepath",
                    destination: .smartJunk
                )
                Divider()
                insightRow(title: "Duplicates", detail: "Not analyzed yet", systemImage: "square.on.square", destination: .duplicates)
                Divider()
                insightRow(title: "Developer storage", detail: "Not analyzed yet", systemImage: "hammer", destination: .developerCleanup)
                Divider()
                insightRow(title: "Unused apps", detail: unusedAppsDetail, systemImage: "app.dashed", action: onShowUnusedApps)
                    .accessibilityIdentifier("dashboard.unusedApps")
                Divider()
                insightRow(title: "Recent cleanups", detail: activityDetail, systemImage: "clock.arrow.circlepath", destination: .cleanupHistory)
            }
        }
    }

    private var activityDetail: String {
        guard let activity, activity.itemCount > 0 else { return "MacCare hasn't moved anything to the Trash in the last 30 days" }
        var text = "\(activity.itemCount.formatted()) item\(activity.itemCount == 1 ? "" : "s") moved to the Trash in 30 days (\(activity.bytes.formattedBytes))"
        if let last = activity.lastDate {
            text += ", last \(last.formatted(.relative(presentation: .named)))"
        }
        return text
    }

    private var unusedAppsDetail: String {
        guard let unusedApps else { return "See apps you haven't opened in 6 months" }
        if unusedApps.count == 0 { return "You've opened every app in the last 6 months" }
        let apps = "\(unusedApps.count.formatted()) \(unusedApps.count == 1 ? "app" : "apps") not opened in 6 months"
        return unusedApps.bytes > 0 ? "\(apps), \(unusedApps.bytes.formattedBytes)" : apps
    }

    private var largeFilesDetail: String {
        guard let summary else { return "Run a scan first" }
        let threshold = summary.largeFileThreshold.formattedBytes
        let count = summary.statistics.largeFileCount
        if count == 0 { return "None of \(threshold) or more in “\(summary.rootName)”" }
        return "\(count.formatted()) of \(threshold) or more, \(summary.statistics.largeFileBytes.formattedBytes) total, in “\(summary.rootName)”"
    }

    private func insightRow(title: String, detail: String, systemImage: String, destination: SidebarItem) -> some View {
        insightRow(title: title, detail: detail, systemImage: systemImage) { onNavigate(destination) }
    }

    private func insightRow(title: String, detail: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .frame(width: 20)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
