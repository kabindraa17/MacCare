import SwiftUI

/// Children of one folder from a scan result, with checkboxes and file actions.
/// Double-click opens a folder, or previews or opens a file, depending on Settings.
struct FileNodeTable: View {
    let nodes: [FileNode]
    let parentSize: Int64
    @Binding var sortOrder: [KeyPathComparator<FileNode>]
    @Binding var highlighted: Set<FileNode.ID>
    let operations: FileOperationsModel
    /// Builds the selectable item (with its absolute path) for a node.
    let item: (FileNode) -> SelectedItem
    let onOpenFolder: (FileNode) -> Void

    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        let selection = operations.selection

        Table(nodes, selection: $highlighted, sortOrder: $sortOrder) {
            TableColumn("") { node in
                SelectionCheckbox(isOn: selection.binding(for: item(node)), name: node.name)
            }
            .width(22)

            TableColumn("Name", value: \.name) { node in
                FileNodeNameCell(node: node)
            }
            .width(min: 220, ideal: 380)

            TableColumn("Size", value: \.allocatedSize) { node in
                SizeCell(bytes: node.allocatedSize, parentSize: parentSize)
            }
            .width(min: 150, ideal: 200)

            TableColumn("Files", value: \.fileCount) { node in
                Text(node.isContainer ? node.fileCount.formatted() : "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)

            TableColumn("Modified", value: \.sortDate) { node in
                Group {
                    if let date = node.modificationDate {
                        Text(date, format: .dateTime.year().month(.abbreviated).day())
                    } else {
                        Text("—")
                    }
                }
                .foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 120)
        }
        .contextMenu(forSelectionType: FileNode.ID.self) { ids in
            let targets = nodes(for: ids)
            if !targets.isEmpty {
                FileContextMenu(items: targets.map(item), operations: operations) {
                    if targets.count == 1, let node = targets.first, node.isContainer {
                        Button(node.kind == .package ? "Show Package Contents" : "Open in Storage Analyzer") {
                            onOpenFolder(node)
                        }
                    }
                }
            }
        } primaryAction: { ids in
            guard ids.count == 1, let node = nodes(for: ids).first else { return }
            if node.kind == .directory {
                onOpenFolder(node)
            } else {
                activate(item(node).url)
            }
        }
        .onKeyPress(.space) {
            let urls = nodes(for: highlighted).map { item($0).url }
            guard !urls.isEmpty || operations.quickLookURL != nil else { return .ignored }
            operations.toggleQuickLook(urls)
            return .handled
        }
    }

    private func nodes(for ids: Set<FileNode.ID>) -> [FileNode] {
        nodes.filter { ids.contains($0.id) }
    }

    private func activate(_ url: URL) {
        switch doubleClickAction {
        case .open: operations.open(url)
        case .quickLook: operations.toggleQuickLook([url])
        }
    }
}

private struct FileNodeNameCell: View {
    let node: FileNode

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: node.systemImage)
                .foregroundStyle(node.iconColor)
                .frame(width: 18)
            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(node.flags.contains(.hidden) ? .secondary : .primary)
            badges
        }
        .help(node.name)
    }

    @ViewBuilder
    private var badges: some View {
        if node.flags.contains(.unreadable) {
            badge("lock.fill", "MacCare couldn't read this folder. Its size isn't included.")
        }
        if node.flags.contains(.hardLinkDuplicate) {
            badge("link", "A hard link to a file already counted elsewhere. It adds no extra space.")
        }
        if node.flags.contains(.cloudOnly) {
            badge("icloud", "Stored in the cloud, not on this Mac. It takes no space here, so MacCare didn't open it.")
        }
        if node.flags.contains(.otherVolume) {
            badge("externaldrive", "Mount point for another volume. Not scanned.")
        }
        if node.flags.contains(.depthLimited) {
            badge("exclamationmark.triangle", "Nested too deeply. Contents weren't scanned.")
        }
        if node.kind == .symlink {
            badge("arrow.turn.up.right", "Symbolic link. MacCare doesn't follow links.")
        }
    }

    private func badge(_ systemImage: String, _ help: String) -> some View {
        Image(systemName: systemImage)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(help)
            .accessibilityLabel(help)
    }
}

struct SizeCell: View {
    let bytes: Int64
    let parentSize: Int64

    var body: some View {
        let fraction = parentSize > 0 ? Double(bytes) / Double(parentSize) : 0
        HStack(spacing: 8) {
            Text(bytes.formattedBytes)
                .monospacedDigit()
                .frame(width: 72, alignment: .trailing)
            SizeBar(fraction: fraction)
            Text(fraction, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit()
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
    }
}
