import SwiftUI

/// Storage health for the startup disk, and problems found in the latest scan: broken links,
/// unfinished downloads, unreadable items and the size of the Trash.
struct DiagnosticsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let model = appState.diagnostics
        let operations = appState.diagnosticsFiles

        Group {
            if case .completed(_, let result) = appState.scan.phase {
                DiagnosticsResultsView(result: result, model: model, operations: operations)
            } else {
                List {
                    StorageHealthSection(model: model)
                    Section("File Checks") {
                        ScanStatusRow()
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("System Diagnostics")
        .toolbar {
            ToolbarItemGroup {
                ScanControls(scanHelp: "Scan the selected folder again to check its files")
            }
        }
        .onAppear { model.refreshVolume() }
    }
}

/// Shown in place of the file checks until a scan completes.
private struct ScanStatusRow: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let selected = appState.locations.location(id: appState.analyzer.selectedLocationID)

        HStack(spacing: 12) {
            switch appState.scan.phase {
            case .scanning(let location, let progress):
                ProgressView()
                    .controlSize(.small)
                Text("Scanning “\(location.displayName)”… \(progress.filesVisited.formatted()) files so far")
                    .monospacedDigit()
                Spacer()
                Button("Stop") { appState.scan.cancel() }
            case .failed(_, let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                scanButton(selected)
            default:
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan a folder to check its files")
                    Text("MacCare looks for broken links, unfinished downloads and items it can't read, and measures the Trash if your Home folder is included. Scanning never changes anything.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                scanButton(selected)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func scanButton(_ location: ScanLocation?) -> some View {
        if let location {
            Button("Scan “\(location.displayName)”") { appState.startScan(of: location, showAnalyzer: false) }
                .buttonStyle(.borderedProminent)
        } else {
            Button("Choose Folder…") {
                Task {
                    if let first = await appState.locations.addFolders().first {
                        appState.analyzer.selectedLocationID = first.id
                    }
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

private struct StorageHealthSection: View {
    let model: DiagnosticsViewModel
    var trash: DiagnosticsReport.TrashUsage?

    var body: some View {
        Section("Startup Disk") {
            switch model.volume {
            case .loading:
                ProgressView()
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            case .loaded(let info):
                let health = StorageHealth.evaluate(info)
                CheckRow(level: health.level, title: health.title, message: health.message) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(health.usableBytes.formattedBytes)
                            .font(.headline)
                            .monospacedDigit()
                        Text("of \(info.totalCapacity.formattedBytes)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            if let trash {
                TrashRow(trash: trash, storageLevel: model.storageHealth?.level ?? .good)
            }
        }
    }
}

private struct TrashRow: View {
    let trash: DiagnosticsReport.TrashUsage
    let storageLevel: HealthLevel

    var body: some View {
        if !trash.isReadable {
            CheckRow(
                level: .notice,
                title: "Trash Couldn't Be Measured",
                message: "macOS protects the Trash. Turn on Full Disk Access for MacCare to include it."
            ) {
                Button("Open Settings…") { SystemSettingsLink.openFullDiskAccess() }
            }
        } else if trash.bytes == 0 {
            CheckRow(level: .good, title: "Trash Is Empty", message: "Nothing is waiting in the Trash.") { EmptyView() }
        } else {
            let large = trash.bytes >= 1_000_000_000 || storageLevel >= .warning
            CheckRow(
                level: large ? .notice : .good,
                title: "Trash Holds \(trash.bytes.formattedBytes)",
                message: "\(trash.itemCount.formatted()) \(trash.itemCount == 1 ? "item is" : "items are") still using space. Items moved to the Trash free space only when you empty it in Finder. Check Cleanup History first if you might want something back."
            ) {
                Text(trash.bytes.formattedBytes)
                    .font(.headline)
                    .monospacedDigit()
            }
        }
    }
}

/// A finding with a colored status icon.
private struct CheckRow<Accessory: View>: View {
    let level: HealthLevel
    let title: String
    let message: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HealthIcon(level: level)
                .font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// A status symbol for a health level.
struct HealthIcon: View {
    let level: HealthLevel

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        switch level {
        case .good: "checkmark.circle.fill"
        case .notice: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch level {
        case .good: .green
        case .notice: .blue
        case .warning: .orange
        case .critical: .red
        }
    }

    private var label: String {
        switch level {
        case .good: "Good"
        case .notice: "Note"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

private struct DiagnosticsResultsView: View {
    typealias Item = DiagnosticsReport.Item

    let result: ScanResult
    @Bindable var model: DiagnosticsViewModel
    let operations: FileOperationsModel

    @Environment(AppState.self) private var appState
    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook
    @State private var collapsed: Set<String> = []
    @State private var showsIssues = false

    var body: some View {
        let report = model.report(for: result)

        List(selection: $model.tableSelection) {
            StorageHealthSection(model: model, trash: report?.trash)

            if let report {
                linksSection(report)
                downloadsSection(report)
                unreadableSection(report)
            } else if let failure = model.failureMessage {
                Section("File Checks") {
                    Label(failure, systemImage: "exclamationmark.triangle")
                }
            } else {
                Section("File Checks") {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Checking the scan of “\(result.root.name)”…")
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
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("File checks use the scan of “\(result.root.name)” from \(result.startedAt.formatted(.relative(presentation: .named))). Nothing is changed until you review it, and everything goes to the Trash.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                Divider()
            }
            .background(.bar)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
        .sheet(isPresented: $showsIssues) { ScanIssuesSheet(result: result) }
        .task(id: model.refreshKey(for: result)) {
            await model.refresh(for: result)
        }
    }

    // MARK: Sections

    @ViewBuilder
    private func linksSection(_ report: DiagnosticsReport) -> some View {
        let level: HealthLevel = report.brokenLinkCount > 0 ? .notice : .good
        Section {
            if report.brokenLinkCount == 0 {
                CheckRow(level: level, title: "No Broken Links", message: linksMessage(report)) { EmptyView() }
            } else if isExpanded("links") {
                ForEach(report.brokenLinks) { item in
                    DiagnosticItemRow(item: item, folder: report.displayPath(item.folderPath), isChecked: operations.selection.binding(for: item.selectedItem))
                }
                truncationNote(shown: report.brokenLinks.count, total: report.brokenLinkCount)
            }
        } header: {
            if report.brokenLinkCount > 0 {
                SectionHeader(
                    id: "links",
                    title: "Broken Links",
                    count: report.brokenLinkCount,
                    explanation: linksMessage(report),
                    collapsed: $collapsed,
                    checkboxes: report.brokenLinks.map { operations.selection.binding(for: $0.selectedItem) }
                )
            } else {
                Text("Broken Links")
            }
        }
    }

    private func linksMessage(_ report: DiagnosticsReport) -> String {
        var text: String
        if report.brokenLinkCount == 0 {
            text = "MacCare checked \(report.checkedLinkCount.formatted()) symbolic \(report.checkedLinkCount == 1 ? "link" : "links") and all of them lead somewhere."
        } else {
            text = "Symbolic links whose destination no longer exists. They take almost no space, but apps and tools that follow them fail. Removing a link never affects other files."
        }
        if report.uncheckedLinkCount > 0 {
            text += " \(report.uncheckedLinkCount.formatted()) \(report.uncheckedLinkCount == 1 ? "link points" : "links point") outside the folders MacCare can read, so \(report.uncheckedLinkCount == 1 ? "it wasn't" : "they weren't") checked."
        }
        return text
    }

    @ViewBuilder
    private func downloadsSection(_ report: DiagnosticsReport) -> some View {
        Section {
            if report.incompleteDownloadCount == 0 {
                CheckRow(level: .good, title: "No Unfinished Downloads", message: "No partly downloaded files were found outside your Library folder.") { EmptyView() }
            } else if isExpanded("downloads") {
                ForEach(report.incompleteDownloads) { item in
                    DiagnosticItemRow(item: item, folder: report.displayPath(item.folderPath), isChecked: operations.selection.binding(for: item.selectedItem))
                }
                truncationNote(shown: report.incompleteDownloads.count, total: report.incompleteDownloadCount)
            }
        } header: {
            if report.incompleteDownloadCount > 0 {
                SectionHeader(
                    id: "downloads",
                    title: "Unfinished Downloads",
                    count: report.incompleteDownloadCount,
                    explanation: "Files left behind when a download stopped before it finished. Browsers can't use them to resume once they're this old, so you'd need to download the file again anyway. Downloads from the last day may still be in progress.",
                    collapsed: $collapsed,
                    checkboxes: report.incompleteDownloads.map { operations.selection.binding(for: $0.selectedItem) }
                )
            } else {
                Text("Unfinished Downloads")
            }
        }
    }

    @ViewBuilder
    private func unreadableSection(_ report: DiagnosticsReport) -> some View {
        Section("Unreadable Items") {
            if report.unreadableCount == 0 {
                CheckRow(level: .good, title: "Everything Was Readable", message: "MacCare could read every item in “\(result.root.name)”, so its sizes are complete.") { EmptyView() }
            } else {
                let permission = report.unreadable.filter { $0.kind == .permissionDenied }.count
                CheckRow(
                    level: .notice,
                    title: "\(report.unreadableCount.formatted()) \(report.unreadableCount == 1 ? "Item" : "Items") Couldn't Be Read",
                    message: "They aren't included in sizes, so totals may be low. \(permission > 0 ? "Most were blocked by macOS privacy protection, which protects data such as Mail, Messages and other apps' containers. Full Disk Access lets MacCare read them." : "They may have changed while MacCare was scanning.") Nothing was changed."
                ) {
                    VStack(alignment: .trailing, spacing: 6) {
                        Button("Show Items…") { showsIssues = true }
                        if permission > 0 {
                            Button("Open Settings…") { SystemSettingsLink.openFullDiskAccess() }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func truncationNote(shown: Int, total: Int) -> some View {
        if total > shown {
            Text("Showing the first \(shown.formatted()) of \(total.formatted()).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func isExpanded(_ id: String) -> Bool {
        !collapsed.contains(id)
    }
}

private struct SectionHeader: View {
    let id: String
    let title: String
    let count: Int
    let explanation: String
    @Binding var collapsed: Set<String>
    let checkboxes: [Binding<Bool>]

    var body: some View {
        let isExpanded = !collapsed.contains(id)

        HStack(alignment: .top, spacing: 8) {
            Button {
                if isExpanded { collapsed.insert(id) } else { collapsed.remove(id) }
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse \(title)" : "Expand \(title)")

            Toggle(sources: checkboxes, isOn: \.self) {
                Text("Select all \(title)")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(count.formatted())
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }
}

private struct DiagnosticItemRow: View {
    let item: DiagnosticsReport.Item
    let folder: String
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
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                if item.isRecent {
                    Label("Changed in the last day. It may still be downloading.", systemImage: "arrow.down.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .help(item.path)

            Spacer(minLength: 12)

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

            Text(item.node.kind == .symlink ? "—" : item.allocatedSize.formattedBytes)
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
