import SwiftUI

/// What changed between the latest scan and the previous scan of the same folder.
/// Clicking a change opens the folder in the Storage Analyzer while the scan result is in memory,
/// and in Finder after MacCare reopens.
struct ScanChangesCard: View {
    let summary: ScanSummary?
    let comparison: ScanComparison?
    var canShowInAnalyzer = false
    var onShowInAnalyzer: (ScanComparison.Change) -> Void = { _ in }
    var onShowInFinder: (ScanComparison.Change) -> Void = { _ in }
    @State private var showsAll = false

    /// How many changes are listed before "Show All".
    static let collapsedCount = 6

    var body: some View {
        Card(title: "Changes Since Last Scan", systemImage: "arrow.left.arrow.right") {
            if let comparison {
                compared(comparison)
            } else if let summary {
                Text("Scan “\(summary.rootName)” again later to see which folders grew or shrank since \(summary.scannedAt.formatted(date: .abbreviated, time: .shortened)).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Scan a folder, then scan it again later, to see which folders grew or shrank in between.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func compared(_ comparison: ScanComparison) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(headline(comparison))
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("scanChanges.headline")

            if comparison.changes.isEmpty {
                Text("No folder grew or shrank by \(comparison.threshold.formattedBytes) or more.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(showsAll ? comparison.changes : Array(comparison.changes.prefix(Self.collapsedCount))) { change in
                        ChangeRow(
                            change: change,
                            canShowInAnalyzer: canShowInAnalyzer,
                            onShowInAnalyzer: { onShowInAnalyzer(change) },
                            onShowInFinder: { onShowInFinder(change) }
                        )
                    }
                }
                if comparison.changes.count > Self.collapsedCount {
                    let hidden = comparison.changes.count - Self.collapsedCount
                    Button(showsAll ? "Show Fewer" : "Show All \(comparison.changes.count.formatted()) Changes") {
                        showsAll.toggle()
                    }
                    .buttonStyle(.link)
                    .accessibilityHint(showsAll ? "Lists the \(Self.collapsedCount) biggest changes" : "\(hidden.formatted()) more \(hidden == 1 ? "change isn't" : "changes aren't") listed")
                    .accessibilityIdentifier("scanChanges.showAll")
                }
            }

            Group {
                if !comparison.isLikeForLike {
                    Text("Scan settings for hidden files or excluded folders changed between these scans, so some changes may come from the settings.")
                }
                Text("Folders that changed by \(comparison.threshold.formattedBytes) or more. When most of a change is in one subfolder, that subfolder is shown.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func headline(_ comparison: ScanComparison) -> String {
        let since = comparison.since.formatted(date: .abbreviated, time: .shortened)
        let delta = comparison.totalDelta
        if abs(delta) < comparison.threshold {
            return "“\(comparison.rootName)” is about the same size as on \(since)."
        }
        let verb = delta > 0 ? "grew" : "shrank"
        return "“\(comparison.rootName)” \(verb) \(abs(delta).formattedBytes) since \(since)."
    }
}

private struct ChangeRow: View {
    let change: ScanComparison.Change
    let canShowInAnalyzer: Bool
    let onShowInAnalyzer: () -> Void
    let onShowInFinder: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: canShowInAnalyzer ? onShowInAnalyzer : onShowInFinder) {
            label
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Show in Storage Analyzer", action: onShowInAnalyzer)
                .disabled(!canShowInAnalyzer)
            Button("Show in Finder", action: onShowInFinder)
        }
        .help(canShowInAnalyzer ? "Open \(change.path) in the Storage Analyzer" : "Show \(change.path) in Finder")
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(canShowInAnalyzer ? "Opens the folder in the Storage Analyzer" : "Shows the folder in Finder")
        .accessibilityIdentifier("scanChanges.row")
    }

    private var label: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: change.grew ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(change.grew ? .orange : .green)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(change.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            Spacer()
            Text((change.grew ? "+" : "−") + abs(change.delta).formattedBytes)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .font(.callout)
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .background(isHovered ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
    }

    private var detail: String? {
        var parts: [String] = []
        if let parent = change.parentPath { parts.append("In \(parent)") }
        if !change.mainParts.isEmpty { parts.append("Mostly \(change.mainParts.joined(separator: ", "))") }
        if change.readabilityChanged { parts.append("MacCare could read more or less of it in one scan, which may account for the change") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var accessibilityText: String {
        "\(change.name) \(change.grew ? "grew" : "shrank") \(abs(change.delta).formattedBytes)"
            + (change.parentPath.map { ", in \($0)" } ?? "")
            + (change.readabilityChanged ? ". MacCare could read more or less of it in one scan" : "")
    }
}
