import AppKit
import SwiftUI

/// The current folder's contents as a treemap: each item is a rectangle whose area is proportional
/// to its estimated size on disk. Folders show their own contents inside them, one level deep.
///
/// Click highlights, ⌘-click adds to the highlight, double-click opens a folder (or previews or
/// opens a file, depending on Settings), and the context menu offers the usual file actions.
struct FolderTreemapView: View {
    let folder: FileNode
    @Binding var highlighted: Set<FileNode.ID>
    let operations: FileOperationsModel
    /// Builds the selectable item (with its absolute path) for a node in this folder.
    let item: (FileNode) -> SelectedItem
    let onOpenFolder: (FileNode) -> Void
    /// Called when the combined "smaller items" tile is double-clicked.
    let onShowList: () -> Void

    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        let items = TreemapItem.items(for: folder)
        let selection = operations.selection

        VStack(spacing: 0) {
            GeometryReader { geometry in
                let bounds = CGRect(origin: .zero, size: geometry.size)
                let frames = TreemapLayout.squarify(items.map { Double($0.bytes) }, in: bounds)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(zip(items, frames)), id: \.0.id) { entry, frame in
                        tile(for: entry, size: frame.size, selection: selection)
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
            .padding(10)
            .contentShape(Rectangle())
            .onTapGesture { highlighted = [] }

            Divider()
            TreemapLegend(items: items)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            let urls = highlightedNodes.map { item($0).url }
            guard !urls.isEmpty || operations.quickLookURL != nil else { return .ignored }
            operations.toggleQuickLook(urls)
            return .handled
        }
    }

    private var highlightedNodes: [FileNode] {
        folder.children.filter { highlighted.contains($0.id) }
    }

    @ViewBuilder
    private func tile(for entry: TreemapItem, size: CGSize, selection: FileSelectionModel) -> some View {
        switch entry.content {
        case .node(let node):
            let selected = item(node)
            TreemapTile(
                node: node,
                size: size,
                parentSize: folder.allocatedSize,
                isHighlighted: highlighted.contains(node.id),
                isChecked: selection.isSelected(selected.path)
            )
            .onTapGesture(count: 2) { activate(node) }
            .onTapGesture { highlight(node) }
            .contextMenu { contextMenu(for: node) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate(node) }

        case .smallerItems(let count):
            SmallerItemsTile(count: count, bytes: entry.bytes, size: size, parentSize: folder.allocatedSize)
                .onTapGesture(count: 2, perform: onShowList)
                .onTapGesture { highlighted = [] }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Show in List", onShowList)
        }
    }

    @ViewBuilder
    private func contextMenu(for node: FileNode) -> some View {
        // Right-clicking a highlighted item acts on everything highlighted, as in a table.
        let targets = highlighted.contains(node.id) && highlighted.count > 1 ? highlightedNodes : [node]
        FileContextMenu(items: targets.map(item), operations: operations) {
            if targets.count == 1, node.isContainer {
                Button(node.kind == .package ? "Show Package Contents" : "Open in Storage Analyzer") {
                    onOpenFolder(node)
                }
            }
        }
    }

    private func highlight(_ node: FileNode) {
        if NSEvent.modifierFlags.contains(.command) {
            if highlighted.contains(node.id) {
                highlighted.remove(node.id)
            } else {
                highlighted.insert(node.id)
            }
        } else {
            highlighted = [node.id]
        }
    }

    private func activate(_ node: FileNode) {
        if node.kind == .directory {
            onOpenFolder(node)
            return
        }
        let url = item(node).url
        switch doubleClickAction {
        case .open: operations.open(url)
        case .quickLook: operations.toggleQuickLook([url])
        }
    }
}

private enum TreemapStyle {
    static let gap: CGFloat = 1.5
    static let cornerRadius: CGFloat = 4
    static let labelHeight: CGFloat = 18

    static func fill(for node: FileNode) -> Color {
        switch node.kind {
        case .directory: Color.accentColor.opacity(0.16)
        case .package, .file: node.category.color.opacity(0.78)
        case .symlink: Color.gray.opacity(0.4)
        }
    }

    static func innerFill(for node: FileNode) -> Color {
        switch node.kind {
        case .directory: Color.accentColor.opacity(0.45)
        case .package, .file: node.category.color.opacity(0.75)
        case .symlink: Color.gray.opacity(0.4)
        }
    }

    static func percent(_ bytes: Int64, of total: Int64) -> String {
        guard total > 0 else { return "" }
        return (Double(bytes) / Double(total)).formatted(.percent.precision(.fractionLength(0...1)))
    }
}

private struct TreemapTile: View {
    let node: FileNode
    let size: CGSize
    let parentSize: Int64
    let isHighlighted: Bool
    let isChecked: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TreemapStyle.cornerRadius, style: .continuous)
        let showsLabel = size.width >= 54 && size.height >= 22
        let isFolder = node.kind == .directory

        ZStack(alignment: .topLeading) {
            shape.fill(TreemapStyle.fill(for: node).gradient)

            if isFolder, !node.children.isEmpty, size.width > 24, size.height > 24 {
                FolderContentsCanvas(folder: node, topInset: showsLabel ? TreemapStyle.labelHeight : 3)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }

            if showsLabel {
                label(onColor: !isFolder)
            }

            if isChecked {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .font(.system(size: 13))
                    .padding(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if isHighlighted {
                shape.strokeBorder(Color.primary, lineWidth: 2.5)
            } else if isChecked {
                shape.strokeBorder(Color.accentColor, lineWidth: 2)
            } else {
                shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            }
        }
        .padding(TreemapStyle.gap / 2)
        .contentShape(Rectangle())
        .help("\(node.name)\n\(node.allocatedSize.formattedBytes) (\(TreemapStyle.percent(node.allocatedSize, of: parentSize)))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.name)
        .accessibilityValue("\(node.allocatedSize.formattedBytes), \(TreemapStyle.percent(node.allocatedSize, of: parentSize))\(isChecked ? ", checked" : "")")
    }

    private func label(onColor: Bool) -> some View {
        HStack(spacing: 4) {
            Text(node.name)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.middle)
            if size.width >= 120 {
                Text(node.allocatedSize.formattedBytes)
                    .monospacedDigit()
                    .opacity(0.8)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .font(.caption)
        .foregroundStyle(onColor ? Color.white : Color.primary)
        .shadow(color: onColor ? .black.opacity(0.35) : .clear, radius: 1)
        .padding(.horizontal, 5)
        .frame(height: TreemapStyle.labelHeight)
        .frame(maxWidth: size.width - (isChecked ? 18 : 0), alignment: .leading)
    }
}

/// Draws a folder's own children inside its tile. Drawing only, so it's cheap even with many tiles.
private struct FolderContentsCanvas: View {
    let folder: FileNode
    let topInset: CGFloat

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 3
            let area = CGRect(x: inset, y: topInset, width: size.width - inset * 2, height: size.height - topInset - inset)
            guard area.width > 4, area.height > 4 else { return }
            let items = TreemapItem.items(for: folder, maximumCount: 60, minimumFraction: 0.004)
            let frames = TreemapLayout.squarify(items.map { Double($0.bytes) }, in: area)
            for (entry, frame) in zip(items, frames) where frame.width >= 2 && frame.height >= 2 {
                let rect = frame.insetBy(dx: 0.5, dy: 0.5)
                let color = entry.node.map(TreemapStyle.innerFill(for:)) ?? Color.gray.opacity(0.3)
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
            }
        }
    }
}

private struct SmallerItemsTile: View {
    let count: Int
    let bytes: Int64
    let size: CGSize
    let parentSize: Int64

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TreemapStyle.cornerRadius, style: .continuous)
        ZStack {
            shape.fill(Color.gray.opacity(0.18))
            shape.strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(.tertiary)
            if size.width >= 60 && size.height >= 30 {
                VStack(spacing: 1) {
                    Text("\(count.formatted()) smaller items")
                        .lineLimit(1)
                    if size.height >= 44 {
                        Text(bytes.formattedBytes)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .padding(4)
                .minimumScaleFactor(0.8)
            }
        }
        .padding(TreemapStyle.gap / 2)
        .contentShape(Rectangle())
        .help("\(count.formatted()) items too small to show individually, \(bytes.formattedBytes) (\(TreemapStyle.percent(bytes, of: parentSize))) in total. Double-click to see them in the list.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count.formatted()) smaller items")
        .accessibilityValue(bytes.formattedBytes)
    }
}

private struct TreemapLegend: View {
    let items: [TreemapItem]

    var body: some View {
        let nodes = items.compactMap(\.node)
        let categories = Set(nodes.filter { $0.kind != .directory }.map(\.category))
        let hasFolders = nodes.contains { $0.kind == .directory }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                if hasFolders {
                    swatch("Folder", Color.accentColor.opacity(0.45))
                }
                ForEach(FileCategory.allCases.filter { categories.contains($0) }) { category in
                    swatch(category.displayName, category.color.opacity(0.78))
                }
                Text("Area shows estimated size on disk.")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .accessibilityElement(children: .combine)
    }

    private func swatch(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(title)
        }
    }
}
