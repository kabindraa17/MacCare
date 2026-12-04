import SwiftUI

/// Finds files with identical contents in the latest scan, and helps remove extra copies while
/// always keeping at least one.
struct DuplicatesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScanResultGate(
            idleTitle: "Scan to Find Duplicates",
            feature: .duplicates,
            idleDescription: "MacCare compares files from a scan. It first looks for files of the same size, then compares their contents with SHA-256, so only exact copies are listed. Comparing only reads files. It never changes anything."
        ) { _, result in
            DuplicatesContent(
                result: result,
                model: appState.duplicates,
                operations: appState.duplicatesFiles,
                onShowInAnalyzer: { appState.showInAnalyzer(path: $0) }
            )
        }
        .navigationTitle("Duplicate Finder")
        .toolbar {
            ToolbarItemGroup {
                ScanControls(scanHelp: "Scan the selected folder again before finding duplicates")
            }
        }
    }
}

private struct DuplicatesContent: View {
    let result: ScanResult
    @Bindable var model: DuplicatesViewModel
    let operations: FileOperationsModel
    let onShowInAnalyzer: (String) -> Void

    var body: some View {
        switch model.phase(for: result) {
        case .idle:
            SearchSetupView(result: result, model: model, notice: nil)
        case .cancelled:
            SearchSetupView(result: result, model: model, notice: "The search was stopped. No files were changed.")
        case .failed(_, let message):
            SearchSetupView(result: result, model: model, notice: "The search couldn't finish. \(message)")
        case .searching(_, let progress):
            SearchProgressView(progress: progress) { model.cancel() }
        case .finished(let report):
            DuplicateResultsView(result: result, report: report, model: model, operations: operations, onShowInAnalyzer: onShowInAnalyzer)
        }
    }
}

// MARK: - Before and during a search

private struct SearchSetupView: View {
    let result: ScanResult
    @Bindable var model: DuplicatesViewModel
    let notice: String?

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "square.on.square")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Find Duplicate Files in “\(result.root.name)”")
                    .font(.title2.weight(.semibold))
                Text("MacCare reads files of the same size and compares their contents with SHA-256, so only exact copies are listed. Reading large folders can take a few minutes. Nothing is changed.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }
            if let notice {
                Label(notice, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                SearchOptions(criteria: $model.criteria)
            }
            .padding(16)
            .frame(width: 380, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            }

            Button("Find Duplicates") { model.start(for: result) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SearchOptions: View {
    @Binding var criteria: DuplicateSearchCriteria

    var body: some View {
        Picker("Compare files", selection: $criteria.minimumSize) {
            ForEach(DuplicateSearchCriteria.sizeChoices, id: \.self) { bytes in
                Text(DuplicatesViewModel.sizeTitle(bytes)).tag(bytes)
            }
        }
        .fixedSize()
        .help("Smaller files rarely free much space, and there can be very many of them")
        Toggle("Include hidden files", isOn: $criteria.includeHidden)
            .help("Hidden files and files in hidden folders are usually used by apps or the system")
        Toggle("Include the Library folder", isOn: $criteria.includeLibrary)
            .help("Apps keep their data in Library. An app may need every copy it made.")
    }
}

private struct SearchProgressView: View {
    let progress: DuplicateSearchProgress
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            AnimationView(animation: .duplicates, size: 100)
            Text(progress.stage == .sampling ? "Comparing the Start and End of Files…" : "Comparing Whole Files with SHA-256…")
                .font(.title3.weight(.semibold))
            ProgressView(value: progress.fraction) {
                Group {
                    switch progress.stage {
                    case .sampling:
                        Text("\(progress.filesDone.formatted()) of \(progress.fileTotal.formatted()) files of the same size")
                    case .hashing:
                        Text("\(progress.bytesDone.formattedBytes) of \(progress.byteTotal.formattedBytes) · \(progress.filesDone.formatted()) of \(progress.fileTotal.formatted()) files")
                    }
                }
                .monospacedDigit()
            } currentValueLabel: {
                Text(progress.currentName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: 460)
            Text(progress.stage == .sampling
                 ? "Files that differ at the start or end can't be copies, so most are ruled out without reading them in full."
                 : "Files whose start and end match are read in full to confirm they're identical.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button("Stop", role: .cancel, action: onStop)
                .keyboardShortcut(.cancelAction)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Results

private struct DuplicateResultsView: View {
    let result: ScanResult
    let report: DuplicateReport
    @Bindable var model: DuplicatesViewModel
    let operations: FileOperationsModel
    let onShowInAnalyzer: (String) -> Void

    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        VStack(spacing: 0) {
            DuplicateSummaryHeader(result: result, report: report, model: model)
            Divider()
            if report.groups.isEmpty {
                AnimatedStatusView(
                    "No Duplicates Found",
                    animation: .success,
                    description: "No files in “\(result.root.name)” have identical contents, using the current options."
                )
            } else {
                list
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
    }

    private var list: some View {
        let rootPath = result.rootURL.path
        let rootName = result.root.name
        func displayFolder(_ file: DuplicateFile) -> String {
            let folder = file.folderPath
            if folder == rootPath { return rootName }
            guard rootPath != "/", PathNormalizer.isDescendant(folder, of: rootPath) else { return folder }
            return rootName + folder.dropFirst(rootPath.count)
        }

        return List(selection: $model.tableSelection) {
            ForEach(report.groups) { group in
                Section {
                    if model.isExpanded(group) {
                        let checked = model.checkedCount(in: group)
                        ForEach(group.files) { file in
                            DuplicateFileRow(
                                file: file,
                                displayFolder: displayFolder(file),
                                isChecked: Binding(
                                    get: { model.isChecked(file) },
                                    set: { model.setChecked(file, in: group, $0) }
                                ),
                                canCheck: model.canCheck(file, in: group),
                                isKept: checked > 0 && !model.isChecked(file)
                            )
                        }
                    }
                } header: {
                    DuplicateGroupHeader(
                        group: group,
                        checkedCount: model.checkedCount(in: group),
                        isExpanded: Binding(get: { model.isExpanded(group) }, set: { model.setExpanded(group, $0) }),
                        model: model
                    )
                }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: DuplicateFile.ID.self) { ids in
            contextMenu(for: ids)
        } primaryAction: { ids in
            guard ids.count == 1, let path = ids.first, let group = model.group(containing: path),
                  let file = group.files.first(where: { $0.path == path }) else { return }
            switch doubleClickAction {
            case .open: operations.open(file.url)
            case .quickLook: operations.toggleQuickLook(group.files.map(\.url), focus: file.url)
            }
        }
        .onKeyPress(.space) {
            let urls = model.tableSelection.compactMap { path in
                model.group(containing: path)?.files.first { $0.path == path }?.url
            }
            guard !urls.isEmpty || operations.quickLookURL != nil else { return .ignored }
            operations.toggleQuickLook(urls)
            return .handled
        }
    }

    @ViewBuilder
    private func contextMenu(for ids: Set<String>) -> some View {
        let files = ids.compactMap { path in model.group(containing: path)?.files.first { $0.path == path } }
        if !files.isEmpty {
            FileContextMenu(items: files.map(\.selectedItem), operations: operations, showsCheckActions: false) {
                if files.count == 1, let file = files.first, let group = model.group(containing: file.path) {
                    Divider()
                    Button("Keep Only This Copy") { model.keepOnly(file, in: group) }
                    Button("Check Copies Outside This Folder") { model.checkCopies(outside: file.folderPath) }
                    Button("Check Copies in This Folder") { model.checkCopies(inside: file.folderPath) }
                    Divider()
                    Button("Show in Storage Analyzer") { onShowInAnalyzer(file.path) }
                }
            }
        }
    }
}

private struct DuplicateSummaryHeader: View {
    let result: ScanResult
    let report: DuplicateReport
    @Bindable var model: DuplicatesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 28) {
                stat("Can be freed", report.reclaimableBytes.formattedBytes)
                stat("Extra copies", report.extraCopyCount.formatted())
                stat("Groups", report.groups.count.formatted())
                Spacer()
                Menu {
                    ForEach(DuplicateKeepRule.allCases) { rule in
                        Button(rule.title) { model.checkExtraCopies(keeping: rule) }
                    }
                    Divider()
                    Button("Uncheck All") { model.selection.clear() }
                } label: {
                    Label("Check Extra Copies", systemImage: "checklist")
                } primaryAction: {
                    model.checkExtraCopies(keeping: model.keepRule)
                }
                .fixedSize()
                .disabled(report.groups.isEmpty)
                .help("Check every copy except one in each group. Click to keep the newest copy, or choose which copy to keep.")
            }

            HStack(spacing: 14) {
                SearchOptionsBar(criteria: $model.criteria)
                Spacer()
                let changed = model.optionsChanged(since: report)
                if changed {
                    Text("Options changed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Search Again") { model.start(for: result) }
                    .buttonStyle(.bordered)
                    .tint(changed ? .accentColor : nil)
                    .help("Compare files again with the current options. Your checks are cleared.")
            }

            Text(detailText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var detailText: String {
        var parts = ["Compared \(report.comparedCount.formatted()) files of the same size from the scan of “\(result.root.name)”, reading \(report.bytesRead.formattedBytes)."]
        if report.unreadableCount > 0 {
            parts.append("\(report.unreadableCount.formatted()) couldn't be read.")
        }
        if report.changedCount > 0 {
            parts.append("\(report.changedCount.formatted()) changed since the scan and \(report.changedCount == 1 ? "was" : "were") left out.")
        }
        parts.append("At least one copy of each file is always kept.")
        return parts.joined(separator: " ")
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

private struct SearchOptionsBar: View {
    @Binding var criteria: DuplicateSearchCriteria

    var body: some View {
        Picker("Size", selection: $criteria.minimumSize) {
            ForEach(DuplicateSearchCriteria.sizeChoices, id: \.self) { bytes in
                Text(DuplicatesViewModel.sizeTitle(bytes)).tag(bytes)
            }
        }
        .fixedSize()
        Toggle("Hidden Files", isOn: $criteria.includeHidden)
            .toggleStyle(.checkbox)
        Toggle("Library Folder", isOn: $criteria.includeLibrary)
            .toggleStyle(.checkbox)
    }
}

private struct DuplicateGroupHeader: View {
    let group: DuplicateGroup
    let checkedCount: Int
    @Binding var isExpanded: Bool
    let model: DuplicatesViewModel

    var body: some View {
        HStack(spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse" : "Expand")

            Image(systemName: group.category.systemImage)
                .foregroundStyle(group.category.color)
                .frame(width: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(group.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(group.files.count) copies · \(group.logicalSize.formattedBytes) each\(checkedCount > 0 ? " · \(checkedCount) checked" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .help("SHA-256: \(group.digest)")

            Spacer(minLength: 12)

            Text("\(group.reclaimableBytes.formattedBytes) extra")
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Menu {
                ForEach(DuplicateKeepRule.allCases) { rule in
                    Button(rule.title) { model.checkExtraCopies(in: group, keeping: rule) }
                }
                Divider()
                Button("Uncheck All") { model.uncheckAll(in: group) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Choose which copy to keep in this group")
            .accessibilityLabel("Copies to keep")
        }
        .padding(.vertical, 4)
    }
}

private struct DuplicateFileRow: View {
    let file: DuplicateFile
    let displayFolder: String
    @Binding var isChecked: Bool
    let canCheck: Bool
    let isKept: Bool

    var body: some View {
        HStack(spacing: 8) {
            SelectionCheckbox(isOn: $isChecked, name: file.name)
                .disabled(!canCheck)
                .help(canCheck ? "" : "Every other copy is checked. MacCare always keeps at least one copy.")
                .padding(.leading, 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(file.isHidden ? .secondary : .primary)
                    if file.mayShareStorage {
                        Image(systemName: "link")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("This file may share storage with other files (an APFS clone), so removing it may free less space.")
                            .accessibilityLabel("May share storage")
                    }
                }
                Text(displayFolder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .help(file.path)

            Spacer(minLength: 12)

            if isKept {
                Text("Kept")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .foregroundStyle(.green)
                    .background(.green.opacity(0.15), in: Capsule())
                    .help("This copy stays where it is.")
            }

            Group {
                if let date = file.modificationDate {
                    Text(date, format: .dateTime.year().month(.abbreviated).day())
                        .help("Modified \(date.formatted(.relative(presentation: .named)))")
                } else {
                    Text("—")
                }
            }
            .foregroundStyle(.secondary)
            .frame(width: 100, alignment: .trailing)

            Text(file.allocatedSize.formattedBytes)
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
        .checkableRow(isChecked: $isChecked, isEnabled: canCheck)
    }
}
