import SwiftUI

/// The Downloads folder from the latest scan, sorted into downloads that can probably go.
struct DownloadsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScanResultGate(
            idleTitle: "Scan to Tidy Your Downloads",
            feature: .downloads,
            idleDescription: "MacCare looks through your Downloads folder for installers of apps you've installed, archives you've unpacked, files downloaded twice, unfinished downloads and downloads you haven't opened in a while. Scan your Home folder or your Downloads folder. Scanning never changes anything."
        ) { _, result in
            DownloadsResultsView(result: result, model: appState.downloads, operations: appState.downloadsFiles)
        }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItemGroup {
                ScanControls(scanHelp: "Scan the selected folder again to check your Downloads folder")
            }
        }
    }
}

private struct DownloadsResultsView: View {
    typealias Item = DownloadItem

    let result: ScanResult
    @Bindable var model: DownloadsViewModel
    let operations: FileOperationsModel

    @Environment(AppState.self) private var appState
    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook
    @State private var collapsed: Set<String> = []

    var body: some View {
        let report = model.report(for: result)

        Group {
            if let report {
                switch report.coverage {
                case .scanned:
                    VStack(spacing: 0) {
                        summary(report)
                        Divider()
                        if report.items.isEmpty {
                            AnimatedStatusView(
                                "Your Downloads Folder Looks Tidy",
                                animation: .success,
                                description: "No installers for installed apps, unpacked archives, copies or unfinished downloads, and nothing you haven't opened in \(report.oldAfter.title.lowercased())."
                            )
                        } else {
                            list(report)
                        }
                    }
                case .notInScan:
                    AnimatedStatusView(
                        "Downloads Isn't in This Scan",
                        animation: .downloads,
                        description: "The scan of “\(result.root.name)” doesn't include your Downloads folder. Scan your Home folder, or add your Downloads folder in Settings and scan it."
                    ) {
                        Button("Manage Folders…") { appState.selection = .settings }
                    }
                case .unreadable:
                    AnimatedStatusView(
                        "Downloads Couldn't Be Read",
                        animation: .downloads,
                        description: "macOS didn't let MacCare list your Downloads folder. Choose your Home or Downloads folder again in Settings to give MacCare access."
                    ) {
                        Button("Manage Folders…") { appState.selection = .settings }
                    }
                }
            } else if let failure = model.failureMessage {
                ContentUnavailableView("Couldn't Check Downloads", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                LoadingView("Checking your Downloads folder…", animation: .downloads)
            }
        }
        .task(id: model.refreshKey(for: result)) {
            await model.refresh(for: result)
        }
    }

    // MARK: Summary

    private func summary(_ report: DownloadsReport) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summaryTitle(report))
                    .font(.headline)
                    .accessibilityIdentifier("downloads.summary")
                Text("Downloads uses \(report.totalSize.formattedBytes) for \(report.itemCount.formatted()) \(report.itemCount == 1 ? "item" : "items"), from the scan of “\(result.root.name)” \(result.startedAt.formatted(.relative(presentation: .named))). Nothing is changed until you review it, and everything goes to the Trash.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Picker("Not Opened In", selection: $model.oldAfter) {
                ForEach(DownloadAge.allCases) { age in
                    Text(age.title).tag(age)
                }
            }
            .fixedSize()
            .help("How long a download must have gone unopened to be listed under Not Opened in a While")
            .accessibilityIdentifier("downloads.age")
            if model.isWorking {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func summaryTitle(_ report: DownloadsReport) -> String {
        guard !report.items.isEmpty else { return "Nothing to Tidy" }
        let count = report.items.count
        return "\(count.formatted()) \(count == 1 ? "Download" : "Downloads") Can Probably Go · \(report.listedSize.formattedBytes)"
    }

    // MARK: List

    private func list(_ report: DownloadsReport) -> some View {
        List(selection: $model.tableSelection) {
            ForEach(DownloadFinding.allCases) { finding in
                let items = report.items(finding)
                if !items.isEmpty {
                    Section {
                        if !collapsed.contains(finding.rawValue) {
                            ForEach(items) { item in
                                DownloadRow(item: item, isChecked: operations.selection.binding(for: item.selectedItem))
                            }
                        }
                    } header: {
                        CheckableSectionHeader(
                            id: finding.rawValue,
                            title: finding.title,
                            count: items.count,
                            explanation: finding == .old
                                ? "Downloads you haven't added or opened in \(report.oldAfter.title.lowercased()), largest first. MacCare can't know whether you still need them, so check each one."
                                : finding.explanation,
                            collapsed: $collapsed,
                            checkboxes: items.map { operations.selection.binding(for: $0.selectedItem) }
                        )
                        .accessibilityIdentifier("downloads.section.\(finding.rawValue)")
                    }
                }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: Item.ID.self) { ids in
            let targets = ids.compactMap(model.item(atPath:))
            if !targets.isEmpty {
                FileContextMenu(items: targets.map(\.selectedItem), operations: operations) {
                    if targets.count == 1, let item = targets.first {
                        Button("Show in Storage Analyzer") { appState.showInAnalyzer(path: item.path) }
                    }
                }
            }
        } primaryAction: { ids in
            guard ids.count == 1, let path = ids.first, let item = model.item(atPath: path) else { return }
            switch doubleClickAction {
            case .open: operations.open(item.url)
            case .quickLook: operations.toggleQuickLook([item.url])
            }
        }
        .onKeyPress(.space) {
            let urls = model.tableSelection.compactMap(model.item(atPath:)).map(\.url)
            guard !urls.isEmpty || operations.quickLookURL != nil else { return .ignored }
            operations.toggleQuickLook(urls)
            return .handled
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
    }
}

private struct DownloadRow: View {
    let item: DownloadItem
    @Binding var isChecked: Bool

    var body: some View {
        HStack(spacing: 8) {
            SelectionCheckbox(isOn: $isChecked, name: item.name)
                .padding(.leading, 22)

            Image(systemName: item.node.systemImage)
                .foregroundStyle(item.node.iconColor)
                .frame(width: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let caution = item.caution {
                    Label(caution, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            .help(item.path)

            Spacer(minLength: 12)

            Group {
                if let date = item.node.modificationDate {
                    Text(date, format: .dateTime.year().month(.abbreviated).day())
                        .help("Modified \(date.formatted(.relative(presentation: .named)))")
                } else {
                    Text("—")
                }
            }
            .foregroundStyle(.secondary)
            .frame(width: 100, alignment: .trailing)

            Text(item.allocatedSize.formattedBytes)
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
        .checkableRow(isChecked: $isChecked)
    }
}
