import Charts
import SwiftUI

/// Finds files that are large, haven't been modified in a long time, or both, in the latest scan.
struct LargeOldFilesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScanResultGate(
            idleTitle: "Scan to Find Large and Old Files",
            idleSystemImage: "doc.badge.clock",
            idleDescription: "MacCare lists files by size and by when they were last modified, using the results of a scan. Scanning reads file sizes and dates only. It never changes or deletes anything."
        ) { _, result in
            LargeOldFilesResultsView(
                result: result,
                model: appState.largeFiles,
                operations: appState.largeFilesFiles,
                onShowInAnalyzer: { appState.showInAnalyzer(path: $0) }
            )
        }
        .navigationTitle("Large & Old Files")
        .toolbar {
            ToolbarItemGroup {
                ScanControls(scanHelp: "Scan the selected folder again to find large and old files")
            }
        }
    }
}

private struct LargeOldFilesResultsView: View {
    typealias Row = LargeOldFilesReport.Row

    let result: ScanResult
    @Bindable var model: LargeOldFilesViewModel
    let operations: FileOperationsModel
    let onShowInAnalyzer: (String) -> Void

    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        let report = model.report(for: result)
        let rows = report == nil ? [] : model.sortedRows

        VStack(spacing: 0) {
            FilterBar(
                criteria: $model.criteria,
                defaults: model.defaultCriteria,
                isWorking: model.isWorking,
                candidates: rows.map(\.selectedItem),
                selection: operations.selection,
                onReset: model.resetFilters
            )
            Divider()

            if let report {
                ReportSummaryHeader(report: report, result: result)
                Divider()
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Files", systemImage: "doc.badge.clock")
                    } description: {
                        Text("No files in “\(result.root.name)” match these filters.")
                    } actions: {
                        Button("Reset Filters", action: model.resetFilters)
                    }
                } else {
                    table(rows: rows, report: report)
                    if report.isTruncated {
                        Text("Showing the \(report.rows.count.formatted()) largest of \(report.matchCount.formatted()) matching files. Narrow the filters to see the rest.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(.bar)
                    }
                }
            } else if let failure = model.failureMessage {
                ContentUnavailableView("Couldn't List Files", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                ProgressView("Finding files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
        .searchable(text: $model.criteria.searchText, placement: .toolbar, prompt: "Search File Names")
        .task(id: model.refreshKey(for: result)) {
            await model.refresh(for: result)
        }
    }

    private func table(rows: [Row], report: LargeOldFilesReport) -> some View {
        let selection = operations.selection
        let largest = report.largestSize
        let rootName = result.root.name

        return Table(rows, selection: $model.tableSelection, sortOrder: $model.sortOrder) {
            TableColumn("") { row in
                SelectionCheckbox(isOn: selection.binding(for: row.selectedItem), name: row.name)
            }
            .width(22)

            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 6) {
                    Image(systemName: row.node.systemImage)
                        .foregroundStyle(row.node.iconColor)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(row.isHidden ? .secondary : .primary)
                }
                .help(row.path)
            }
            .width(min: 200, ideal: 320)

            TableColumn("Size", value: \.allocatedSize) { row in
                HStack(spacing: 8) {
                    Text(row.allocatedSize.formattedBytes)
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                    SizeBar(fraction: largest > 0 ? Double(row.allocatedSize) / Double(largest) : 0)
                }
            }
            .width(min: 130, ideal: 170)

            TableColumn("Last Modified", value: \.sortDate) { row in
                Group {
                    if let date = row.modificationDate {
                        Text(date, format: .dateTime.year().month(.abbreviated).day())
                            .help(date.formatted(.relative(presentation: .named)))
                    } else {
                        Text("Unknown")
                    }
                }
                .foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 120)

            TableColumn("Kind", value: \.categoryName) { row in
                Text(row.node.kind == .package ? "\(row.categoryName) (package)" : row.categoryName)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 130)

            TableColumn("Location", value: \.relativeFolder) { row in
                let folder = row.relativeFolder.isEmpty ? rootName : "\(rootName)/\(row.relativeFolder)"
                Text(folder)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(.secondary)
                    .help(folder)
            }
            .width(min: 120, ideal: 240)
        }
        .contextMenu(forSelectionType: Row.ID.self) { ids in
            let targets = rows.filter { ids.contains($0.id) }
            if !targets.isEmpty {
                FileContextMenu(items: targets.map(\.selectedItem), operations: operations) {
                    if targets.count == 1, let row = targets.first {
                        Button("Show in Storage Analyzer") { onShowInAnalyzer(row.path) }
                    }
                }
            }
        } primaryAction: { ids in
            guard ids.count == 1, let row = rows.first(where: { ids.contains($0.id) }) else { return }
            switch doubleClickAction {
            case .open: operations.open(row.url)
            case .quickLook: operations.toggleQuickLook(rows.map(\.url), focus: row.url)
            }
        }
        .onKeyPress(.space) {
            let urls = rows.filter { model.tableSelection.contains($0.id) }.map(\.url)
            guard !urls.isEmpty || operations.quickLookURL != nil else { return .ignored }
            operations.toggleQuickLook(urls)
            return .handled
        }
    }
}

private struct FilterBar: View {
    @Binding var criteria: LargeOldFilesCriteria
    let defaults: LargeOldFilesCriteria
    let isWorking: Bool
    let candidates: [SelectedItem]
    let selection: FileSelectionModel
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Picker("Size", selection: $criteria.minimumSize) {
                ForEach(LargeOldFilesCriteria.sizeChoices, id: \.self) { bytes in
                    Text(LargeOldFilesViewModel.sizeTitle(bytes)).tag(bytes)
                }
            }
            .fixedSize()
            .help("Show files that use at least this much space on disk")

            Picker("Last Modified", selection: $criteria.notModifiedForDays) {
                ForEach(LargeOldFilesCriteria.ageChoices, id: \.self) { days in
                    Text(LargeOldFilesViewModel.ageTitle(days)).tag(days)
                }
            }
            .fixedSize()
            .help("Show files that haven't been modified for at least this long")

            Picker("Kind", selection: $criteria.category) {
                Text("Any Kind").tag(FileCategory?.none)
                Divider()
                ForEach(FileCategory.allCases) { Text($0.displayName).tag(FileCategory?.some($0)) }
            }
            .fixedSize()

            Toggle("Include Hidden", isOn: $criteria.includeHidden)
                .toggleStyle(.checkbox)
                .help("Include hidden files and files inside hidden folders")

            Spacer(minLength: 8)

            if isWorking {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Updating")
            }
            if criteria != defaults {
                Button("Reset", action: onReset)
                    .help("Restore the filters chosen in Settings")
            }
            BulkSelectionMenu(candidates: candidates, selection: selection)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct ReportSummaryHeader: View {
    let report: LargeOldFilesReport
    let result: ScanResult

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 28) {
                    stat("Matching files", report.matchCount.formatted())
                    stat("Total size", report.matchBytes.formattedBytes)
                }
                Text(shareText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("From the scan of “\(result.root.name)” \(result.startedAt.formatted(.relative(presentation: .named))). Dates are last-modified dates.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 240, alignment: .leading)

            AgeDistributionChart(buckets: report.ageBuckets)
                .frame(height: 110)
                .frame(maxWidth: 520)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var shareText: String {
        guard report.indexedBytes > 0 else { return "" }
        let fraction = Double(report.matchBytes) / Double(report.indexedBytes)
        return "\(fraction.formatted(.percent.precision(.fractionLength(0)))) of the \(report.indexedBytes.formattedBytes) in files in “\(result.root.name)”"
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Space used by matching files, grouped by how long ago they were modified.
private struct AgeDistributionChart: View {
    let buckets: [LargeOldFilesReport.BucketTotal]

    var body: some View {
        let shown = buckets.filter { $0.bucket != .unknown || $0.count > 0 }
        Chart(shown) { total in
            BarMark(
                x: .value("Last modified", total.bucket.title),
                y: .value("Size", Double(total.bytes))
            )
            .foregroundStyle(color(for: total.bucket).gradient)
            .cornerRadius(3)
            .accessibilityLabel(total.bucket.title)
            .accessibilityValue("\(total.count.formatted()) files, \(total.bytes.formattedBytes)")
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let bytes = value.as(Double.self) {
                        Text(Int64(bytes).formattedBytes)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.caption2)
            }
        }
        .accessibilityLabel("Space used by last-modified age")
        .help("Space used by matching files, grouped by when they were last modified")
    }

    private func color(for bucket: FileAgeBucket) -> Color {
        switch bucket {
        case .underOneMonth: .green
        case .oneToSixMonths: .mint
        case .sixToTwelveMonths: .teal
        case .oneToTwoYears: .yellow
        case .twoToFiveYears: .orange
        case .overFiveYears: .red
        case .unknown: .gray
        }
    }
}
