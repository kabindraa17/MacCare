import SwiftUI

struct ScanResultView: View {
    let location: ScanLocation
    let result: ScanResult
    @Bindable var model: StorageAnalyzerViewModel
    @State private var showingIssues = false

    var body: some View {
        let current = model.currentNode(in: result)

        VStack(spacing: 0) {
            ScanSummaryHeader(result: result) { showingIssues = true }
            Divider()
            BreadcrumbBar(
                crumbs: model.breadcrumbs(in: result),
                onSelect: { model.navigate(toDepth: $0, in: result) },
                onUp: { model.navigateUp(in: result) }
            )
            Divider()

            if current.children.isEmpty {
                emptyFolder(current)
            } else {
                FileNodeTable(
                    nodes: model.sortedChildren(of: current),
                    parentSize: current.allocatedSize,
                    sortOrder: $model.sortOrder,
                    selection: $model.tableSelection,
                    onOpen: { model.open($0, in: result) }
                )
            }
        }
        .sheet(isPresented: $showingIssues) {
            ScanIssuesSheet(result: result)
        }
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
