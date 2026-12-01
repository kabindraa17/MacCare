import SwiftUI

/// The Smart Junk Cleaner or Developer Cleanup: items from the latest scan that match the module's
/// rules, grouped by rule, each with a reason and a safety rating.
struct RuleCleanupView: View {
    let module: RuleCleanupModule

    @Environment(AppState.self) private var appState

    var body: some View {
        let model = module == .junk ? appState.junk : appState.developer
        let operations = module == .junk ? appState.junkFiles : appState.developerFiles

        ScanResultGate(
            idleTitle: module == .junk ? "Scan to Find Junk" : "Scan to Find Developer Files",
            idleSystemImage: module.sidebarItem.systemImage,
            idleDescription: idleDescription
        ) { _, result in
            RuleCleanupResultsView(
                result: result,
                model: model,
                operations: operations,
                onShowInAnalyzer: { appState.showInAnalyzer(path: $0) }
            )
        }
        .navigationTitle(module.sidebarItem.title)
        .toolbar {
            ToolbarItemGroup {
                ScanControls(scanHelp: module == .junk
                    ? "Scan the selected folder again to find junk"
                    : "Scan the selected folder again to find developer files")
            }
        }
    }

    private var idleDescription: String {
        switch module {
        case .junk:
            "MacCare looks for caches, logs, crash reports and leftover installers in the results of a scan, and explains each one. Scan your Home folder to include the Library folder, where apps keep them. Scanning never changes anything."
        case .developer:
            "MacCare looks for Xcode, Simulator, Swift, CocoaPods, Flutter, Node, Gradle and Homebrew files that can be rebuilt or downloaded again. Scan your Home folder to include tool caches and your projects. Scanning never changes anything."
        }
    }
}

private struct RuleCleanupResultsView: View {
    typealias Item = RuleCleanupReport.Item

    let result: ScanResult
    @Bindable var model: RuleCleanupViewModel
    let operations: FileOperationsModel
    let onShowInAnalyzer: (String) -> Void

    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        VStack(spacing: 0) {
            if let report = model.report(for: result) {
                RuleReportHeader(report: report, result: result, module: model.module, isWorking: model.isWorking, model: model, selection: operations.selection)
                Divider()
                if report.groups.isEmpty {
                    emptyState(report)
                } else {
                    list(report)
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

    private func emptyState(_ report: RuleCleanupReport) -> some View {
        ContentUnavailableView {
            Label("Nothing Found", systemImage: "checkmark.circle")
        } description: {
            if report.unscannedLocations.isEmpty {
                Text("No \(model.module == .junk ? "junk" : "developer files") was found in “\(result.root.name)”.")
            } else {
                Text("Nothing was found in “\(result.root.name)”. Most of the places MacCare looks are in your Library folder, which this scan didn't include. Scan your Home folder to check them.")
            }
        }
    }

    private func list(_ report: RuleCleanupReport) -> some View {
        let rows = report.items
        let selection = operations.selection

        return List(selection: $model.tableSelection) {
            ForEach(report.groups) { group in
                Section {
                    if model.isExpanded(group) {
                        ForEach(group.items) { item in
                            RuleItemRow(
                                item: item,
                                rule: group.rule,
                                displayFolder: report.displayPath(item.folderPath),
                                runningApp: model.runningAppName(for: item),
                                isChecked: selection.binding(for: item.selectedItem)
                            )
                        }
                    }
                } header: {
                    RuleGroupHeader(
                        group: group,
                        isExpanded: Binding(get: { model.isExpanded(group) }, set: { model.setExpanded(group, $0) }),
                        checkboxes: group.items.map { selection.binding(for: $0.selectedItem) }
                    )
                }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: Item.ID.self) { ids in
            let targets = ids.compactMap(model.item(atPath:))
            if !targets.isEmpty {
                FileContextMenu(items: targets.map(\.selectedItem), operations: operations) {
                    if targets.count == 1, let item = targets.first {
                        Button("Show in Storage Analyzer") { onShowInAnalyzer(item.path) }
                    }
                }
            }
        } primaryAction: { ids in
            guard ids.count == 1, let path = ids.first, let item = model.item(atPath: path) else { return }
            switch doubleClickAction {
            case .open: operations.open(item.url)
            case .quickLook: operations.toggleQuickLook(rows.map(\.url), focus: item.url)
            }
        }
        .onKeyPress(.space) {
            let urls = model.tableSelection.compactMap(model.item(atPath:)).map(\.url)
            guard !urls.isEmpty || operations.quickLookURL != nil else { return .ignored }
            operations.toggleQuickLook(urls)
            return .handled
        }
    }
}

private struct RuleReportHeader: View {
    let report: RuleCleanupReport
    let result: ScanResult
    let module: RuleCleanupModule
    let isWorking: Bool
    let model: RuleCleanupViewModel
    let selection: FileSelectionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 28) {
                stat("Found", report.totalBytes.formattedBytes)
                stat("Items", report.itemCount.formatted())
                ForEach(CleanupSafety.allCases) { safety in
                    let bytes = report.bytes(rated: safety)
                    if bytes > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            SafetyBadge(safety: safety)
                            Text(bytes.formattedBytes)
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                        .help(safety.summary)
                    }
                }
                Spacer()
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Updating")
                }
                checkMenu
            }

            Text("From the scan of “\(result.root.name)” \(result.startedAt.formatted(.relative(presentation: .named))). Ratings are advice: nothing is moved until you review it, and everything goes to the Trash, where you can restore it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !report.unscannedLocations.isEmpty {
                let examples = report.unscannedLocations.prefix(3).map { "~/\($0)" }
                Label {
                    Text("\(report.unscannedLocations.count) of the places MacCare looks \(report.unscannedLocations.count == 1 ? "isn't" : "aren't") part of this scan, such as \(ListFormatter.localizedString(byJoining: examples)). Scan your Home folder to include them.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.blue)
                }
                .font(.callout)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var checkMenu: some View {
        let items = report.items
        return Menu {
            Button("Check Safe Items") { selection.select(model.items(rated: .safe).map(\.selectedItem)) }
            Button("Check Safe and Review Items") {
                selection.select(items.filter { $0.safety <= .review }.map(\.selectedItem))
            }
            Button("Check All") { selection.select(items.map(\.selectedItem)) }
            Divider()
            Button("Uncheck All") { selection.deselect(paths: items.map(\.path)) }
        } label: {
            Label("Check", systemImage: "checklist")
        } primaryAction: {
            selection.select(model.items(rated: .safe).map(\.selectedItem))
        }
        .fixedSize()
        .disabled(items.isEmpty)
        .help("Click to check every item rated Safe, or choose another option")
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

private struct RuleGroupHeader: View {
    let group: RuleCleanupReport.Group
    @Binding var isExpanded: Bool
    let checkboxes: [Binding<Bool>]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse \(group.rule.title)" : "Expand \(group.rule.title)")

            Toggle(sources: checkboxes, isOn: \.self) {
                Text("Select all \(group.rule.title)")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(systemName: group.rule.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(group.rule.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if let tool = group.rule.tool {
                        Text(tool)
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                    SafetyBadge(safety: group.rule.safety)
                }
                Text(group.rule.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 3) {
                Text(group.totalBytes.formattedBytes)
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Text("\(group.items.count.formatted()) \(group.items.count == 1 ? "item" : "items")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct RuleItemRow: View {
    let item: RuleCleanupReport.Item
    let rule: CleanupRule
    let displayFolder: String
    let runningApp: String?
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
                    .foregroundStyle(item.isHidden ? .secondary : .primary)
                Text(displayFolder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                if let runningApp {
                    Label("“\(runningApp)” is running. Quit it first.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let note = item.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .help(item.path)

            Spacer(minLength: 12)

            if item.safety != rule.safety {
                SafetyBadge(safety: item.safety)
                    .help(item.note ?? item.safety.summary)
            }

            Group {
                if let date = item.modificationDate {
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
        .accessibilityElement(children: .combine)
    }
}

/// A small colored label for a safety rating.
struct SafetyBadge: View {
    let safety: CleanupSafety

    var body: some View {
        Text(safety.title)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
            .help(safety.summary)
            .accessibilityLabel("Rated \(safety.title)")
    }

    private var color: Color {
        switch safety {
        case .safe: .green
        case .review: .orange
        case .caution: .red
        }
    }
}
