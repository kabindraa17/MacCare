import AppKit
import SwiftUI

/// Everything in the Trash, with Put Back for items MacCare moved and Delete for good.
struct TrashView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var model = appState.trashBin

        // The alerts sit on a container that stays put while the content switches between the list
        // and the empty state, each on its own view so they never compete. Put Back empties the list
        // at the moment its result is shown.
        ZStack { content(model) }
            .navigationTitle("Trash")
            .toolbar {
                ToolbarItemGroup {
                    let selected = model.selectedItems
                    Button("Put Back", systemImage: "arrow.uturn.backward") {
                        Task { await model.putBack(selected) }
                    }
                    .disabled(!selected.contains(where: model.canPutBack) || model.isWorking)
                    .help("Put the selected items MacCare moved back where they were")

                    Button("Show in Finder", systemImage: "folder") { model.showInFinder(selected) }
                        .disabled(selected.isEmpty)
                        .help("Show the selected items in the Trash in Finder, where you can also put back other items")

                    Button("Delete…", systemImage: "trash.slash", role: .destructive) { model.requestDeletion(of: selected) }
                        .disabled(selected.isEmpty || model.isWorking)
                        .help("Delete the selected items for good")
                        .accessibilityIdentifier("trash.delete")

                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.load() } }
                        .help("Check the Trash again")
                }
            }
            .task { await model.load() }
            .alert(
                model.pendingDeletion.map { "Delete \($0.count == 1 ? "“\($0[0].name)”" : "\($0.count.formatted()) Items") Permanently?" } ?? "",
                isPresented: Binding(get: { model.pendingDeletion != nil }, set: { if !$0 { model.pendingDeletion = nil } }),
                presenting: model.pendingDeletion
            ) { targets in
                Button("Delete Permanently", role: .destructive) { Task { await model.confirmDeletion(targets) } }
                    .accessibilityIdentifier("trash.confirmDelete")
                Button("Cancel", role: .cancel) { model.pendingDeletion = nil }
            } message: { targets in
                Text(model.deletionSummary(targets))
            }
            .background { Color.clear.alert(
                "Some Items Weren't Deleted",
                isPresented: Binding(get: { model.deletionResults != nil }, set: { if !$0 { model.deletionResults = nil } }),
                presenting: model.deletionResults
            ) { _ in
                Button("OK") { model.deletionResults = nil }
            } message: { results in
                Text(results.filter { !$0.isDeleted }.prefix(5).map { result in
                    if case .failed(let reason) = result.outcome { return "“\(result.item.name)”: \(reason)" }
                    return ""
                }.joined(separator: "\n"))
            } }
            .background { Color.clear.alert(
                putBackTitle(model.putBackResults),
                isPresented: Binding(get: { model.putBackResults != nil }, set: { if !$0 { model.putBackResults = nil } }),
                presenting: model.putBackResults
            ) { _ in
                Button("OK") { model.putBackResults = nil }
            } message: { results in
                Text(results.filter { !$0.isRestored }.prefix(5).map { result in
                    if case .failed(let reason) = result.outcome { return "“\(result.record.name)”: \(reason)" }
                    return ""
                }.joined(separator: "\n"))
            } }
    }

    @ViewBuilder
    private func content(_ model: TrashViewModel) -> some View {
        switch model.state {
        case .idle, .loading:
            LoadingView("Looking in the Trash…", animation: .trash)
        case .failed(let message):
            ContentUnavailableView("Couldn't Check the Trash", systemImage: "exclamationmark.triangle", description: Text(message))
        case .loaded where model.items.isEmpty && model.showsOnlyMacCareItems:
            AnimatedStatusView(
                "Nothing From MacCare in the Trash",
                animation: .trash,
                description: "Items MacCare moves to the Trash appear here. macOS protects the Trash, so to see everything else in it, turn on Full Disk Access for MacCare. MacCare also needs access to your Home folder."
            ) {
                accessButtons(model)
            }
        case .loaded where model.items.isEmpty:
            AnimatedStatusView(
                "The Trash Is Empty",
                animation: .trash,
                description: "Items you or MacCare move to the Trash appear here until they're deleted."
            )
        case .loaded:
            VStack(spacing: 0) {
                header(model)
                if model.showsOnlyMacCareItems { limitedNotice(model) }
                Divider()
                table(model)
            }
        }
    }

    @ViewBuilder
    private func accessButtons(_ model: TrashViewModel) -> some View {
        Button("Open Full Disk Access Settings…") { SystemSettingsLink.openFullDiskAccess() }
        Button("Allow Home Folder…") {
            Task {
                await appState.locations.addFolders(startingAt: SystemPaths.realHomeDirectory)
                await model.load()
            }
        }
        Button("Check Again") { Task { await model.load() } }
    }

    private func limitedNotice(_ model: TrashViewModel) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Showing only the items MacCare moved. macOS protects the Trash, so MacCare needs Full Disk Access to see everything in it.")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("trash.limitedNotice")
            Group {
                Button("Open Full Disk Access Settings…") { SystemSettingsLink.openFullDiskAccess() }
                Button("Check Again") { Task { await model.load() } }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5))
    }

    private func header(_ model: TrashViewModel) -> some View {
        // No vertical fixedSize here: it can force a window taller than the screen.
        VStack(alignment: .leading, spacing: 4) {
            Text("\(model.items.count.formatted()) \(model.items.count == 1 ? "item" : "items"), \(model.totalBytes.formattedBytes)\(model.isMeasuring ? " so far" : "")")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .accessibilityIdentifier("trash.summary")
            Text("Items stay in the Trash, taking space, until they're deleted. Put Back works for items MacCare moved; Finder can put back the others. Deleting is permanent.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func table(_ model: TrashViewModel) -> some View {
        @Bindable var model = model
        return Table(model.sortedItems, selection: $model.tableSelection, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                        .resizable()
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(item.path)
            }
            .width(min: 180, ideal: 280)
            TableColumn("Came From") { item in
                if let folder = model.originalFolder(of: item) {
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help("MacCare moved it from \(folder). Put Back returns it there.")
                } else {
                    Text("—")
                        .foregroundStyle(.secondary)
                        .help("Moved to the Trash outside MacCare. Finder knows where it came from: use Show in Finder, then Put Back.")
                }
            }
            .width(min: 120, ideal: 220)
            TableColumn("Trashed", value: \.trashedDate, comparator: OptionalDateComparator()) { item in
                Text(item.trashedDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150)
            TableColumn("Size") { item in
                Text(model.size(of: item)?.formattedBytes ?? "…")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: TrashItem.ID.self) { ids in
            let targets = model.items.filter { ids.contains($0.id) }
            Button("Put Back") { Task { await model.putBack(targets) } }
                .disabled(!targets.contains(where: model.canPutBack))
            Button("Show in Finder") { model.showInFinder(targets) }
            Divider()
            Button("Delete Permanently…", role: .destructive) { model.requestDeletion(of: targets) }
        } primaryAction: { ids in
            model.showInFinder(model.items.filter { ids.contains($0.id) })
        }
    }

    private func putBackTitle(_ results: [RestoreResult]?) -> String {
        guard let results else { return "" }
        let restored = results.filter(\.isRestored).count
        if restored == results.count { return "Put Back \(restored.formatted()) \(restored == 1 ? "Item" : "Items")" }
        return "Put Back \(restored.formatted()) of \(results.count.formatted()) Items"
    }
}

/// Sorts dates with missing ones last.
private struct OptionalDateComparator: SortComparator {
    var order: SortOrder = .forward

    func compare(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        let result: ComparisonResult
        switch (lhs, rhs) {
        case let (l?, r?): result = l < r ? .orderedAscending : (l > r ? .orderedDescending : .orderedSame)
        case (nil, nil): result = .orderedSame
        case (nil, _): result = .orderedDescending
        case (_, nil): result = .orderedAscending
        }
        return order == .forward ? result : result.reversed
    }
}

private extension ComparisonResult {
    var reversed: ComparisonResult {
        switch self {
        case .orderedAscending: .orderedDescending
        case .orderedDescending: .orderedAscending
        case .orderedSame: .orderedSame
        }
    }
}
