import SwiftUI

/// Downloaded files that are safely in iCloud, whose downloads can be removed to free space, and
/// files that aren't in iCloud yet.
struct CloudDownloadsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScanResultGate(
            idleTitle: "Scan to Find iCloud Downloads",
            feature: .cloudDownloads,
            idleDescription: "MacCare finds downloaded files that are safely stored in iCloud, so you can remove their downloads to free space. They stay in iCloud and download again when you open them. Scanning reads file sizes and dates only."
        ) { _, result in
            CloudDownloadsResultsView(result: result, model: appState.cloud)
        }
        .navigationTitle("iCloud Downloads")
        .toolbar {
            ToolbarItemGroup {
                ScanControls(scanHelp: "Scan the selected folder again to find iCloud downloads")
            }
        }
    }
}

private struct CloudDownloadsResultsView: View {
    let result: ScanResult
    @Bindable var model: CloudDownloadsViewModel

    var body: some View {
        let report = model.report(for: result)

        VStack(spacing: 0) {
            controls
            Divider()
            if let report {
                summary(report)
                Divider()
                let files = model.visibleFiles
                if files.isEmpty {
                    emptyState(report)
                } else {
                    table(files)
                }
            } else if let failure = model.failureMessage {
                ContentUnavailableView("Couldn't Check iCloud Files", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                checkingView
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.checkedFiles.isEmpty {
                removalBar
            }
        }
        .sheet(isPresented: Binding(
            get: { model.removalStage != nil },
            set: { if !$0 { model.dismissRemoval() } }
        )) {
            CloudRemovalSheet(model: model)
        }
        .task(id: model.refreshKey(for: result)) {
            await model.refresh(for: result)
        }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Picker("Show", selection: $model.filter) {
                ForEach(CloudDownloadsViewModel.Filter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .accessibilityIdentifier("cloud.filter")
            Picker("At Least", selection: $model.minimumSize) {
                ForEach(CloudDownloadsViewModel.minimumSizes, id: \.self) { Text($0.formattedBytes).tag($0) }
            }
            .fixedSize()
            .help("Only files at least this large are checked. Removing smaller downloads frees little.")
            Spacer()
            if model.progress != nil, model.report(for: result) != nil {
                ProgressView().controlSize(.small).accessibilityLabel("Checking")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var checkingView: some View {
        VStack(spacing: 12) {
            if let progress = model.progress, progress.total > 0 {
                AnimationView(animation: .cloudDownloads, size: 84)
                ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                    Text("Checking which files are in iCloud…")
                } currentValueLabel: {
                    Text("\(progress.done.formatted()) of \(progress.total.formatted())").monospacedDigit()
                }
                .frame(maxWidth: 320)
            } else {
                LoadingView("Checking which files are in iCloud…", animation: .cloudDownloads)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summary(_ report: CloudFilesReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(headline(report))
                .font(.title3.weight(.semibold))
                .accessibilityIdentifier("cloud.summary")
            Text("Removing a download frees its space on this Mac. The file stays in iCloud, and opening it downloads it again, which needs an internet connection. Files with changes still uploading, or not in iCloud at all, keep their downloads.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !report.notUploaded.isEmpty {
                Label {
                    Text(notUploadedWarning(report))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } icon: {
                    Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(.orange)
                }
                .font(.callout)
                .accessibilityIdentifier("cloud.notUploadedWarning")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func headline(_ report: CloudFilesReport) -> String {
        let count = report.removable.count
        if count == 0 { return "No downloads to remove" }
        return "\(count.formatted()) \(count == 1 ? "file is" : "files are") safely in iCloud, using \(report.removableBytes.formattedBytes)"
    }

    private func notUploadedWarning(_ report: CloudFilesReport) -> String {
        let count = report.notUploaded.count
        let reasons = report.notUploadedReasons
        let because = reasons.count == 1 ? " \(reasons[0])." : ""
        return "\(count.formatted()) \(count == 1 ? "file isn't" : "files aren't") in iCloud (\(report.notUploadedBytes.formattedBytes)), so this Mac has the only \(count == 1 ? "copy" : "copies").\(because)"
    }

    @ViewBuilder
    private func emptyState(_ report: CloudFilesReport) -> some View {
        switch model.filter {
        case .inCloud:
            AnimatedStatusView(
                "No Downloads to Remove",
                animation: .cloudDownloads,
                description: "None of the \(report.checkedCount.formatted()) files of \(report.minimumSize.formattedBytes) or more in “\(result.root.name)” are downloaded copies of files safely in iCloud. Files already only in iCloud take no space here."
            )
        case .notInCloud, .all:
            ContentUnavailableView("Nothing to Show", systemImage: "icloud", description: Text("No downloaded iCloud files match."))
        }
    }

    private func table(_ files: [CloudFile]) -> some View {
        let largest = files.map(\.allocatedSize).max() ?? 0
        return Table(files, selection: $model.tableSelection, sortOrder: $model.sortOrder) {
            TableColumn("") { file in
                if file.state.canRemoveDownload {
                    SelectionCheckbox(isOn: Binding(get: { model.isChecked(file) }, set: { model.setChecked(file, $0) }), name: file.name)
                } else {
                    Image(systemName: "exclamationmark.icloud")
                        .foregroundStyle(.orange)
                        .help(file.state.explanation)
                        .accessibilityLabel(file.state.title)
                }
            }
            .width(22)
            TableColumn("Name", value: \.name) { file in
                Text(file.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(file.isHidden ? .secondary : .primary)
                    .help(file.path)
            }
            .width(min: 180, ideal: 300)
            TableColumn("Size", value: \.allocatedSize) { file in
                HStack(spacing: 8) {
                    Text(file.allocatedSize.formattedBytes)
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                    SizeBar(fraction: largest > 0 ? Double(file.allocatedSize) / Double(largest) : 0)
                }
            }
            .width(min: 130, ideal: 160)
            TableColumn("Status") { file in
                Text(file.state.title)
                    .foregroundStyle(file.state.canRemoveDownload ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .help(file.state.explanation)
            }
            .width(min: 110, ideal: 180)
            TableColumn("Folder", value: \.folderPath) { file in
                Text(Self.displayPath(file.folderPath))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(file.folderPath)
            }
            .width(min: 120, ideal: 240)
        }
        .contextMenu(forSelectionType: CloudFile.ID.self) { ids in
            let targets = files.filter { ids.contains($0.id) }
            let removable = targets.filter(\.state.canRemoveDownload)
            Button("Remove Download…") { model.reviewRemoval(removable) }
                .disabled(removable.isEmpty)
            Button("Check") { model.checkAll(removable) }
                .disabled(removable.isEmpty)
            Divider()
            Button("Show in Finder") { model.showInFinder(targets) }
        } primaryAction: { ids in
            model.showInFinder(files.filter { ids.contains($0.id) })
        }
    }

    private var removalBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
            Text("\(model.checkedFiles.count.formatted()) selected").fontWeight(.medium)
            Text(model.checkedBytes.formattedBytes).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Uncheck All") { model.uncheckAll() }
            Button("Remove Downloads…") { model.reviewRemoval(model.checkedFiles) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("cloud.removeDownloads")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cloud.selectionBar")
    }

    /// The path with your Home folder shown as “~”.
    static func displayPath(_ path: String) -> String {
        let home = SystemPaths.realHomeDirectory.path
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

private struct CloudRemovalSheet: View {
    @Bindable var model: CloudDownloadsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.removalStage {
            case .reviewing(let files):
                review(files)
            case .running(let done, let total):
                AnimationView(animation: .cloudDownloads, size: 64)
                    .frame(maxWidth: .infinity)
                Text("Removing Downloads…").font(.headline)
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                HStack {
                    Spacer()
                    Button("Stop") { model.cancelRemoval() }
                }
            case .finished(let results):
                finished(results)
            case nil:
                EmptyView()
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(isRunning)
    }

    private var isRunning: Bool {
        if case .running = model.removalStage { return true }
        return false
    }

    private func review(_ files: [CloudFile]) -> some View {
        let bytes = files.reduce(Int64(0)) { $0 + $1.allocatedSize }
        return Group {
            Text("Remove the Downloads of \(files.count.formatted()) \(files.count == 1 ? "File" : "Files")?")
                .font(.headline)
                .accessibilityIdentifier("cloud.reviewTitle")
            Text("This frees about \(bytes.formattedBytes) on this Mac. The files stay in iCloud and on your other devices. Opening one downloads it again, which needs an internet connection.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Right before each one, MacCare checks again that it's fully uploaded and hasn't changed. Anything that isn't keeps its download.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.dismissRemoval() }
                    .keyboardShortcut(.cancelAction)
                Button("Remove Downloads") { model.confirmRemoval() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("cloud.confirmRemoval")
            }
        }
    }

    private func finished(_ results: [CloudRemovalResult]) -> some View {
        let removed = results.filter(\.isRemoved)
        let notAllowed = results.filter { $0.outcome == .notAllowed }
        let others = results.filter { !$0.isRemoved && $0.outcome != .notAllowed }
        let freed = removed.reduce(Int64(0)) { $0 + $1.file.allocatedSize }
        return Group {
            Text(title(removed: removed.count, total: results.count))
                .font(.headline)
                .accessibilityIdentifier("cloud.resultTitle")
            if !removed.isEmpty {
                Text("About \(freed.formattedBytes) is free again. macOS may take a moment to update free space. Other sections show the old sizes until the next scan.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !notAllowed.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("macOS didn't let MacCare remove \(notAllowed.count.formatted()) \(notAllowed.count == 1 ? "download" : "downloads"). In Finder, Control-click \(notAllowed.count == 1 ? "it" : "them") and choose Remove Download.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Show in Finder") { model.showInFinder(notAllowed.map(\.file)) }
                }
            }
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(others.prefix(5)) { result in
                        Text("“\(result.file.name)”: \(result.message ?? "")")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if others.count > 5 {
                        Text("and \((others.count - 5).formatted()) more").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { model.dismissRemoval() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("cloud.done")
            }
        }
    }

    private func title(removed: Int, total: Int) -> String {
        if removed == total { return "Removed \(removed.formatted()) \(removed == 1 ? "Download" : "Downloads")" }
        return "Removed \(removed.formatted()) of \(total.formatted()) Downloads"
    }
}
