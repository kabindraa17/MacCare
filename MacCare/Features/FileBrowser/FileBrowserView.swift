import AppKit
import SwiftUI

struct FileBrowserView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        @Bindable var model = appState.browser
        let operations = appState.browserFiles
        let locations = appState.locations.locations
        let rows = model.rows

        VStack(spacing: 0) {
            if model.currentURL != nil {
                pathBar(rows: rows)
                Divider()
            }
            content(rows: rows)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
        .navigationTitle("File Browser")
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search This Folder")
        .toolbar { toolbar(locations: locations, rows: rows) }
        .task(id: model.selectedLocationID) {
            guard let location = appState.locations.location(id: model.selectedLocationID) else { return }
            if model.openedLocationID != location.id || model.currentURL == nil {
                await model.open(location)
            }
        }
        .onChange(of: locations) { _, newValue in model.ensureSelection(in: newValue) }
        .onChange(of: model.showHiddenFiles) { _, _ in model.reload() }
        .onChange(of: model.folderSizes) { _, _ in
            // Keep checked folders' sizes current once they've been measured.
            operations.selection.refresh(model.rows.filter { $0.item.isContainer }.map(\.selectedItem))
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(rows: [BrowserRow]) -> some View {
        let model = appState.browser
        if appState.locations.isLoaded && appState.locations.locations.isEmpty {
            ContentUnavailableView {
                Label("Choose a Folder to Browse", systemImage: "folder.badge.questionmark")
            } description: {
                Text("MacCare can only show folders you've given it access to. Choosing your Home folder lets you browse most of your files.")
            } actions: {
                Button("Choose Folder…") { addFolders() }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            switch model.state {
            case .idle:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loading where model.items.isEmpty:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Folder Couldn't Be Opened", systemImage: "lock")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { model.reload() }
                    if model.canNavigateUp {
                        Button("Enclosing Folder") { model.navigateUp() }
                    }
                }
            default:
                if rows.isEmpty {
                    if model.isFiltering {
                        ContentUnavailableView.search(text: model.searchText)
                    } else {
                        ContentUnavailableView("Empty Folder", systemImage: "folder",
                                               description: Text(model.showHiddenFiles ? "" : "Hidden items aren't shown."))
                    }
                } else {
                    table(rows: rows)
                }
            }
        }
    }

    private func table(rows: [BrowserRow]) -> some View {
        @Bindable var model = appState.browser
        let operations = appState.browserFiles
        let selection = operations.selection
        let largest = rows.compactMap(\.knownSize).max() ?? 0

        return Table(rows, selection: $model.tableSelection, sortOrder: $model.sortOrder) {
            TableColumn("") { row in
                SelectionCheckbox(isOn: selection.binding(for: row.selectedItem), name: row.name)
            }
            .width(22)

            TableColumn("Name", value: \.name) { row in
                BrowserNameCell(row: row)
            }
            .width(min: 220, ideal: 360)

            TableColumn("Size", value: \.sortSize) { row in
                BrowserSizeCell(row: row, largest: largest)
            }
            .width(min: 130, ideal: 170)

            TableColumn("Kind", value: \.kindDescription) { row in
                Text(row.kindDescription)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 140)

            TableColumn("Modified", value: \.sortDate) { row in
                Group {
                    if let date = row.item.modificationDate {
                        Text(date, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                    } else {
                        Text("—")
                    }
                }
                .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150)
        }
        .contextMenu(forSelectionType: BrowserRow.ID.self) { ids in
            let targets = rows.filter { ids.contains($0.id) }
            if !targets.isEmpty {
                FileContextMenu(items: targets.map(\.selectedItem), operations: operations) {
                    if targets.count == 1, let row = targets.first, row.item.isContainer {
                        Button(row.item.kind == .package ? "Show Package Contents" : "Open in File Browser") {
                            model.navigate(to: row.item.url)
                        }
                    }
                }
            }
        } primaryAction: { ids in
            guard ids.count == 1, let row = rows.first(where: { ids.contains($0.id) }) else { return }
            if row.item.kind == .directory {
                model.navigate(to: row.item.url)
            } else {
                switch doubleClickAction {
                case .open: operations.open(row.item.url)
                case .quickLook: operations.toggleQuickLook(previewableURLs(rows), focus: row.item.url)
                }
            }
        }
        .onKeyPress(.space) {
            let urls = rows.filter { model.tableSelection.contains($0.id) }.map(\.item.url)
            guard !urls.isEmpty || operations.quickLookURL != nil else { return .ignored }
            operations.toggleQuickLook(urls)
            return .handled
        }
    }

    private func previewableURLs(_ rows: [BrowserRow]) -> [URL] {
        rows.filter { $0.item.kind != .directory }.map(\.item.url)
    }

    // MARK: - Path bar

    private func pathBar(rows: [BrowserRow]) -> some View {
        let model = appState.browser
        return HStack(spacing: 8) {
            Button {
                model.navigateUp()
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canNavigateUp)
            .keyboardShortcut(.upArrow, modifiers: .command)
            .help("Enclosing folder (⌘↑)")
            .accessibilityLabel("Enclosing folder")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    let crumbs = model.breadcrumbs
                    ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button(crumb.name) { model.navigate(to: crumb.url) }
                            .buttonStyle(.borderless)
                            .fontWeight(index == crumbs.count - 1 ? .semibold : .regular)
                            .foregroundStyle(index == crumbs.count - 1 ? .primary : .secondary)
                    }
                }
            }

            Text(itemCountText(rows: rows))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func itemCountText(rows: [BrowserRow]) -> String {
        let model = appState.browser
        var text = model.isFiltering
            ? "\(rows.count.formatted()) of \(model.items.count.formatted()) items"
            : "\(model.items.count.formatted()) items"
        if model.unreadableCount > 0 {
            text += " · \(model.unreadableCount.formatted()) unreadable"
        }
        return text
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func toolbar(locations: [ScanLocation], rows: [BrowserRow]) -> some ToolbarContent {
        @Bindable var model = appState.browser
        let operations = appState.browserFiles

        ToolbarItemGroup {
            if !locations.isEmpty {
                Picker("Location", selection: $model.selectedLocationID) {
                    ForEach(locations) { location in
                        Label(location.displayName, systemImage: "folder").tag(location.id as UUID?)
                    }
                }
                .pickerStyle(.menu)
                .frame(minWidth: 140)
                .help("Folder to browse")
            }

            Menu {
                Picker("Show", selection: $model.kindFilter) {
                    ForEach(FileBrowserViewModel.KindFilter.allCases) { Text($0.title).tag($0) }
                }
                Picker("Kind", selection: $model.categoryFilter) {
                    Text("Any Kind").tag(FileCategory?.none)
                    ForEach(FileCategory.allCases) { Text($0.displayName).tag(FileCategory?.some($0)) }
                }
                Divider()
                Toggle("Show Hidden Files", isOn: $model.showHiddenFiles)
            } label: {
                Label("Filter", systemImage: model.isFiltering || model.showHiddenFiles
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .help("Filter items and show hidden files")

            BulkSelectionMenu(candidates: rows.map(\.selectedItem), selection: operations.selection)

            Button("Quick Look", systemImage: "eye") {
                operations.toggleQuickLook(rows.filter { model.tableSelection.contains($0.id) }.map(\.item.url))
            }
            .keyboardShortcut("y", modifiers: .command)
            .disabled(model.tableSelection.isEmpty)
            .help("Quick Look the highlighted items (Space or ⌘Y)")

            Button("Reveal in Finder", systemImage: "folder") {
                let urls = rows.filter { model.tableSelection.contains($0.id) }.map(\.item.url)
                if urls.isEmpty, let current = model.currentURL {
                    operations.revealInFinder([current])
                } else {
                    operations.revealInFinder(urls)
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.currentURL == nil)
            .help("Reveal the highlighted items, or this folder, in Finder (⇧⌘R)")

            Button("Refresh", systemImage: "arrow.clockwise") { model.reload() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.currentURL == nil)
                .help("Reload this folder (⌘R)")
        }
    }

    private func addFolders() {
        Task {
            let added = await appState.locations.addFolders()
            if let first = added.first {
                appState.browser.selectedLocationID = first.id
            }
        }
    }
}

private struct BrowserNameCell: View {
    let row: BrowserRow

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: row.item.url.path))
                .resizable()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(row.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(row.item.isHidden ? .secondary : .primary)
            if row.item.kind == .symlink {
                Image(systemName: "arrow.turn.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Symbolic link")
                    .accessibilityLabel("Symbolic link")
            }
        }
        .help(row.name)
    }
}

private struct BrowserSizeCell: View {
    let row: BrowserRow
    let largest: Int64

    var body: some View {
        switch row.folderSize {
        case .calculating:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Calculating…").foregroundStyle(.secondary)
            }
            .font(.caption)
        case .failed:
            Text("Unavailable")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .measured(let size) where !size.isComplete:
            sizeView(size.allocatedSize)
                .help("\(size.unreadableCount.formatted()) items inside couldn't be read. The size may be low.")
        default:
            if let size = row.knownSize {
                sizeView(size)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }

    private func sizeView(_ bytes: Int64) -> some View {
        HStack(spacing: 8) {
            Text(bytes.formattedBytes)
                .monospacedDigit()
                .frame(width: 72, alignment: .trailing)
            SizeBar(fraction: largest > 0 ? Double(bytes) / Double(largest) : 0)
        }
    }
}
