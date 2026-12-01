import SwiftUI

struct ScanResultView: View {
    let location: ScanLocation
    let result: ScanResult
    @Bindable var model: StorageAnalyzerViewModel
    let operations: FileOperationsModel
    @State private var showingIssues = false

    var body: some View {
        let current = model.currentNode(in: result)
        let children = model.sortedChildren(of: current)
        let makeItem: (FileNode) -> SelectedItem = { model.selectedItem(for: $0, in: result) }

        VStack(spacing: 0) {
            ScanSummaryHeader(result: result) { showingIssues = true }
            Divider()
            HStack(spacing: 8) {
                BreadcrumbBar(
                    crumbs: model.breadcrumbs(in: result),
                    onSelect: { model.navigate(toDepth: $0, in: result) },
                    onUp: { model.navigateUp(in: result) }
                )
                Picker("View", selection: $model.displayMode) {
                    ForEach(StorageAnalyzerViewModel.DisplayMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("Show this folder as a list or as a treemap")
                BulkSelectionMenu(candidates: children.map(makeItem), selection: operations.selection)
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                Button("Quick Look", systemImage: "eye") {
                    operations.toggleQuickLook(highlightedURLs(in: children, makeItem: makeItem))
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .keyboardShortcut("y", modifiers: .command)
                .disabled(model.tableSelection.isEmpty)
                .help("Quick Look the highlighted items (Space or ⌘Y)")
                Button("Reveal in Finder", systemImage: "folder") {
                    let urls = highlightedURLs(in: children, makeItem: makeItem)
                    operations.revealInFinder(urls.isEmpty ? [model.currentFolderURL(in: result)] : urls)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .help("Reveal the highlighted items, or this folder, in Finder (⇧⌘R)")
            }
            .padding(.trailing, 16)
            Divider()

            if current.children.isEmpty {
                emptyFolder(current)
            } else if model.displayMode == .treemap {
                if current.allocatedSize > 0 {
                    FolderTreemapView(
                        folder: current,
                        highlighted: $model.tableSelection,
                        operations: operations,
                        item: makeItem,
                        onOpenFolder: { model.open($0, in: result) },
                        onShowList: { model.displayMode = .list }
                    )
                } else {
                    ContentUnavailableView(
                        "Nothing to Map",
                        systemImage: "square.grid.3x3.square",
                        description: Text("The items in this folder use no measurable space on disk.")
                    )
                }
            } else {
                FileNodeTable(
                    nodes: children,
                    parentSize: current.allocatedSize,
                    sortOrder: $model.sortOrder,
                    highlighted: $model.tableSelection,
                    operations: operations,
                    item: makeItem,
                    onOpenFolder: { model.open($0, in: result) }
                )
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
        .sheet(isPresented: $showingIssues) {
            ScanIssuesSheet(result: result)
        }
    }

    private func highlightedURLs(in children: [FileNode], makeItem: (FileNode) -> SelectedItem) -> [URL] {
        children.filter { model.tableSelection.contains($0.id) }.map { makeItem($0).url }
    }

    @ViewBuilder
    private func emptyFolder(_ node: FileNode) -> some View {
        if node.flags.contains(.unreadable) {
            ContentUnavailableView(
                "Folder Couldn't Be Read",
                systemImage: "lock",
                description: Text("macOS didn't allow MacCare to list this folder, so its size isn't included. Full Disk Access in System Settings may help.")
            )
        } else if node.flags.contains(.otherVolume) {
            ContentUnavailableView(
                "Different Volume",
                systemImage: "externaldrive",
                description: Text("This is where another disk is mounted. MacCare doesn't scan across volumes.")
            )
        } else {
            ContentUnavailableView("Empty Folder", systemImage: "folder")
        }
    }
}

private struct ScanSummaryHeader: View {
    let result: ScanResult
    let onShowIssues: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            stat("Estimated size on disk", result.root.allocatedSize.formattedBytes)
                .help("Space allocated on disk. APFS clones, snapshots and compression can share space, so moving items to the Trash may free less than this.")
            stat("Logical size", result.root.logicalSize.formattedBytes)
                .help("Total of the file sizes, as Finder shows them.")
            stat("Files", result.statistics.fileCount.formatted())
            stat("Folders", result.statistics.directoryCount.formatted())
            stat("Scanned in", result.duration.formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated, fractionalPart: .show(length: 1))))

            Spacer()

            if result.totalIssueCount > 0 {
                Button(action: onShowIssues) {
                    Label("\(result.totalIssueCount.formatted()) couldn't be read", systemImage: "exclamationmark.triangle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.orange)
                .help("Some items couldn't be read. Totals may be low.")
            } else {
                Label("All items read", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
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

private struct BreadcrumbBar: View {
    let crumbs: [StorageAnalyzerViewModel.Breadcrumb]
    let onSelect: (Int) -> Void
    let onUp: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onUp) {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(crumbs.count <= 1)
            .help("Go to the enclosing folder")
            .accessibilityLabel("Enclosing folder")
            .keyboardShortcut(.upArrow, modifiers: .command)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(crumbs) { crumb in
                        if crumb.id > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button(crumb.name) { onSelect(crumb.id) }
                            .buttonStyle(.borderless)
                            .fontWeight(crumb.id == crumbs.count - 1 ? .semibold : .regular)
                            .foregroundStyle(crumb.id == crumbs.count - 1 ? .primary : .secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}
