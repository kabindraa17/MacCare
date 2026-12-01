import SwiftUI

/// Everything the latest scan found that can be cleaned, on one screen, with Safe items checked.
struct SmartCareView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScanResultGate(
            idleTitle: "Scan for Smart Care",
            idleSystemImage: SidebarItem.smartCare.systemImage,
            idleDescription: "Smart Care looks for junk, developer files and large files in one scan, and checks the items that are safe to remove. You review everything before it moves to the Trash. Scan your Home folder to include the Library folder, where most junk is kept."
        ) { _, result in
            SmartCareResultsView(result: result, model: appState.smartCare, operations: appState.smartCareFiles)
        }
        .navigationTitle(SidebarItem.smartCare.title)
        .toolbar {
            ToolbarItemGroup {
                ScanControls(scanHelp: "Scan the selected folder again for Smart Care")
            }
        }
    }
}

private struct SmartCareResultsView: View {
    let result: ScanResult
    let model: SmartCareViewModel
    let operations: FileOperationsModel

    @Environment(AppState.self) private var appState

    var body: some View {
        Group {
            if let report = model.report(for: result) {
                if report.isEmpty {
                    emptyState(report)
                } else {
                    content(report)
                }
            } else if let failure = model.failureMessage {
                ContentUnavailableView("Couldn't Check This Scan", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                ProgressView("Checking the scan…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
        .task(id: model.refreshKey(for: result)) {
            await model.refresh(for: result)
        }
    }

    private func emptyState(_ report: SmartCareReport) -> some View {
        ContentUnavailableView {
            Label("Nothing to Clean", systemImage: "checkmark.seal")
        } description: {
            if report.unscannedLocations.isEmpty {
                Text("Smart Care found no junk, developer files or large files in “\(result.root.name)”.")
            } else {
                Text("Nothing was found in “\(result.root.name)”. Most junk is kept in your Library folder, which this scan didn't include. Scan your Home folder to check it.")
            }
        }
    }

    private func content(_ report: SmartCareReport) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SmartCareSummary(report: report, result: result, selection: operations.selection, isWorking: model.isWorking) {
                    model.checkRecommended()
                }

                if !report.junk.groups.isEmpty {
                    RuleGroupsCard(
                        title: "Junk",
                        systemImage: SidebarItem.smartJunk.systemImage,
                        groups: report.junk.groups,
                        selection: operations.selection,
                        detailsTitle: "Open Smart Junk Cleaner"
                    ) { appState.selection = .smartJunk }
                }

                if !report.developer.groups.isEmpty {
                    RuleGroupsCard(
                        title: "Developer Files",
                        systemImage: SidebarItem.developerCleanup.systemImage,
                        groups: report.developer.groups,
                        selection: operations.selection,
                        detailsTitle: "Open Developer Cleanup"
                    ) { appState.selection = .developerCleanup }
                }

                if !report.largeFiles.isEmpty {
                    LargeFilesCard(report: report, selection: operations.selection) {
                        appState.largeFiles.criteria = SmartCareReport.largeFileCriteria
                        appState.selection = .largeOldFiles
                    }
                }

                DuplicatesCard { appState.selection = .duplicates }
            }
            .padding(20)
        }
    }
}

// MARK: - Summary

private struct SmartCareSummary: View {
    let report: SmartCareReport
    let result: ScanResult
    let selection: FileSelectionModel
    let isWorking: Bool
    let onCheckRecommended: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 28) {
                stat("Recommended", report.recommendedBytes.formattedBytes, detail: "Rated Safe, checked for you")
                    .accessibilityIdentifier("smartCare.recommended")
                if report.reviewBytes > 0 {
                    stat("Worth Reviewing", report.reviewBytes.formattedBytes, detail: "Unchecked until you choose")
                }
                if report.largeFileBytes > 0 {
                    stat("Large Files", report.largeFileBytes.formattedBytes, detail: "\(report.largeFileCount.formatted()) of 100 MB or more")
                }
                Spacer()
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Updating")
                }
                Button("Check Recommended", action: onCheckRecommended)
                    .disabled(report.recommendedItems.isEmpty)
                    .help("Check every item rated Safe")
            }

            Text("From the scan of “\(result.root.name)” \(result.startedAt.formatted(.relative(presentation: .named))). Nothing is moved until you review it, and everything goes to the Trash, where you can put it back from Cleanup History.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !report.unscannedLocations.isEmpty {
                Label("Some places Smart Care looks, such as your Library folder, aren't part of this scan. Scan your Home folder to include them.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
    }

    private func stat(_ title: String, _ value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Cards

/// Junk or developer files, one row per rule, each with a checkbox for all its items.
private struct RuleGroupsCard: View {
    let title: String
    let systemImage: String
    let groups: [RuleCleanupReport.Group]
    let selection: FileSelectionModel
    let detailsTitle: String
    let onShowDetails: () -> Void

    var body: some View {
        Card(title: title, systemImage: systemImage) {
            Button(detailsTitle, action: onShowDetails)
                .buttonStyle(.link)
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 { Divider() }
                    row(group)
                }
            }
        }
    }

    private func row(_ group: RuleCleanupReport.Group) -> some View {
        HStack(spacing: 10) {
            Toggle(sources: group.items.map { selection.binding(for: $0.selectedItem) }, isOn: \.self) {
                Text("Select all \(group.rule.title)")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(systemName: group.rule.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.rule.title)
                    SafetyBadge(safety: group.rule.safety)
                }
                Text(group.rule.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(group.rule.explanation)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 2) {
                Text(group.totalBytes.formattedBytes)
                    .monospacedDigit()
                Text("\(group.items.count.formatted()) \(group.items.count == 1 ? "item" : "items")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }
}

/// The largest files that no rule explains. Never checked automatically.
private struct LargeFilesCard: View {
    let report: SmartCareReport
    let selection: FileSelectionModel
    let onShowAll: () -> Void

    var body: some View {
        Card(title: "Large Files", systemImage: SidebarItem.largeOldFiles.systemImage) {
            Button("Show All in Large & Old Files", action: onShowAll)
                .buttonStyle(.link)
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                Text("Files of 100 MB or more. Only you know whether you still need them, so none are checked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
                ForEach(Array(report.largeFiles.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider() }
                    HStack(spacing: 10) {
                        SelectionCheckbox(isOn: selection.binding(for: row.selectedItem), name: row.name)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(row.relativeFolder.isEmpty ? "Top level" : row.relativeFolder)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer(minLength: 12)
                        Text(row.allocatedSize.formattedBytes)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 6)
                }
                if report.largeFileCount > report.largeFiles.count {
                    Text("The \(report.largeFiles.count.formatted()) largest of \(report.largeFileCount.formatted()). Show All lists the rest, along with large junk and developer files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
            }
        }
    }
}

/// Duplicates need their contents compared, so Smart Care points to the Duplicate Finder.
private struct DuplicatesCard: View {
    let onOpen: () -> Void

    var body: some View {
        Card(title: "Duplicates", systemImage: SidebarItem.duplicates.systemImage) {
            HStack {
                Text("Finding copies means comparing file contents, which takes longer than a scan. The Duplicate Finder uses this scan and keeps one copy of each file.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Find Duplicates…", action: onOpen)
            }
        }
    }
}
