import SwiftUI

/// Every item MacCare moved to the Trash, or tried to, with where it is now.
struct CleanupHistoryView: View {
    @Environment(AppState.self) private var appState
    @State private var isConfirmingClear = false

    var body: some View {
        @Bindable var model = appState.history

        content(model)
            .navigationTitle("Cleanup History")
            .searchable(text: $model.filter.searchText, placement: .toolbar, prompt: "Search names and paths")
            .toolbar {
                ToolbarItemGroup {
                    filterMenu(model)
                    Button("Check Trash Again", systemImage: "arrow.clockwise") {
                        Task { await model.load() }
                    }
                    .disabled(model.isCheckingTrash)
                    .help("Check again which items are still in the Trash")
                    Button("Clear History…", systemImage: "trash.slash") { isConfirmingClear = true }
                        .disabled(model.records.isEmpty)
                        .help("Forget every record. Items in the Trash aren't affected.")
                }
            }
            .confirmationDialog("Clear the Cleanup History?", isPresented: $isConfirmingClear) {
                Button("Clear History", role: .destructive) {
                    Task { await model.clearHistory() }
                }
            } message: {
                Text("MacCare forgets every record. Items in the Trash stay there, and you can still restore them in Finder.")
            }
            .sheet(isPresented: Binding(
                get: { model.restoreResults != nil },
                set: { if !$0 { model.restoreResults = nil } }
            )) {
                RestoreResultsSheet(results: model.restoreResults ?? []) { model.restoreResults = nil }
            }
            .task { await model.load() }
    }

    @ViewBuilder
    private func content(_ model: CleanupHistoryViewModel) -> some View {
        if !model.isLoaded {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.loadError, model.records.isEmpty {
            ContentUnavailableView("Couldn't Load the History", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if model.records.isEmpty {
            ContentUnavailableView {
                Label("No Cleanups Yet", systemImage: "clock.arrow.circlepath")
            } description: {
                Text("Whenever MacCare moves items to the Trash, each one is recorded here, along with anything it skipped and why. You can put items back from here until the Trash is emptied.")
            }
        } else {
            VStack(spacing: 0) {
                HistoryHeader(model: model)
                Divider()
                if model.visibleRecords.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Records", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("No records match the current filters.")
                    } actions: {
                        Button("Show All Records") { model.filter = CleanupHistoryFilter() }
                    }
                } else {
                    HistoryTable(model: model)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !model.tableSelection.isEmpty {
                    HistorySelectionBar(model: model)
                }
            }
        }
    }

    private func filterMenu(_ model: CleanupHistoryViewModel) -> some View {
        @Bindable var model = model
        return Menu {
            Picker("Result", selection: $model.filter.status) {
                ForEach(CleanupHistoryFilter.StatusFilter.allCases) { Text($0.title).tag($0) }
            }
            Picker("Period", selection: $model.filter.period) {
                ForEach(CleanupHistoryFilter.Period.allCases) { Text($0.title).tag($0) }
            }
            Picker("Feature", selection: $model.filter.source) {
                Text("All Features").tag(CleanupSource?.none)
                ForEach(model.sources, id: \.self) { Text($0.displayName).tag(CleanupSource?.some($0)) }
            }
            if model.filter.isActive {
                Divider()
                Button("Reset Filters") { model.filter = CleanupHistoryFilter() }
            }
        } label: {
            Label("Filter", systemImage: model.filter.isActive
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle")
        }
        .help("Filter by result, period or feature")
    }
}

private struct HistoryHeader: View {
    let model: CleanupHistoryViewModel

    var body: some View {
        let summary = model.summary

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 28) {
                stat("Moved to Trash", "\(summary.movedCount.formatted())", detail: summary.movedBytes.formattedBytes)
                stat("Still in Trash", "\(summary.inTrashCount.formatted())", detail: summary.inTrashBytes.formattedBytes)
                if summary.restoredCount > 0 {
                    stat("Restored by MacCare", summary.restoredCount.formatted(), detail: nil)
                }
                stat("Skipped or Failed", summary.notMovedCount.formatted(), detail: nil)
                Spacer()
                if model.isCheckingTrash {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Checking the Trash")
                }
            }

            // No vertical fixedSize here: when SwiftUI measures the window's minimum size it offers
            // a very narrow width, and a fixed-height footnote then wraps word by word and forces a
            // window taller than the screen, pushing the top of the history under the toolbar.
            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footnote: String {
        let unknown = !model.isCheckingTrash && model.summary.uncheckedCount > 0
        var text = "Space is freed only when the Trash is emptied. Select items to put them back where they came from, or show them in the Trash."
        if unknown {
            text += " macOS protects the Trash, so MacCare can't see inside it without Full Disk Access."
        }
        return text
    }

    private func stat(_ title: String, _ value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                if let detail {
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct HistoryTable: View {
    @Bindable var model: CleanupHistoryViewModel

    var body: some View {
        Table(model.visibleRecords, selection: $model.tableSelection, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name) { record in
                HStack(spacing: 6) {
                    Image(systemName: icon(for: record))
                        .foregroundStyle(record.kind == .directory ? Color.accentColor : .secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(record.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(record.originalPath)
            }
            .width(min: 160, ideal: 220)

            TableColumn("Original Location", value: \.originalPath) { record in
                Text(record.folderPath)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(.secondary)
                    .help(record.folderPath)
            }
            .width(min: 140, ideal: 240)

            TableColumn("Size", value: \.allocatedSize) { record in
                Text(record.allocatedSize > 0 ? record.allocatedSize.formattedBytes : "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 80)

            TableColumn("Date", value: \.date) { record in
                Text(record.date, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                    .foregroundStyle(.secondary)
                    .help(record.date.formatted(.relative(presentation: .named)))
            }
            .width(min: 120, ideal: 150)

            TableColumn("From", value: \.sourceName) { record in
                Text(record.sourceName)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 130)

            TableColumn("Result", value: \.statusRank) { record in
                ResultCell(record: record, state: model.state(of: record), isChecking: model.isCheckingTrash)
            }
            .width(min: 130, ideal: 170)
        }
        .contextMenu(forSelectionType: CleanupRecord.ID.self) { ids in
            if !ids.isEmpty {
                HistoryActions(model: model, ids: ids)
            }
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first, let record = model.record(id: id) else { return }
            if model.state(of: record) == .inTrash {
                model.showInTrash([id])
            } else {
                model.revealOriginal(record)
            }
        }
    }

    private func icon(for record: CleanupRecord) -> String {
        switch record.kind {
        case .directory: "folder.fill"
        case .package: record.category == .applications ? "app.dashed" : "shippingbox"
        case .symlink: "arrow.up.right.square"
        case .file: record.category.systemImage
        }
    }
}

private struct ResultCell: View {
    let record: CleanupRecord
    let state: TrashState
    let isChecking: Bool

    var body: some View {
        Group {
            switch record.status {
            case .trashed:
                if let restored = record.restoredDate {
                    Label("Restored", systemImage: "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(.green)
                        .help("Put back by MacCare \(restored.formatted(.relative(presentation: .named))).")
                } else if isChecking && state == .unknown {
                    Label("Checking…", systemImage: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                } else {
                    Label(state.title, systemImage: stateImage)
                        .foregroundStyle(stateColor)
                        .help(state.explanation)
                }
            case .skipped:
                Label("Skipped", systemImage: "minus.circle.fill")
                    .foregroundStyle(.orange)
                    .help(record.message ?? "MacCare didn't move this item.")
            case .failed:
                Label("Failed", systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
                    .help(record.message ?? "Moving this item to the Trash failed.")
            }
        }
        .lineLimit(1)
    }

    private var stateImage: String {
        switch state {
        case .inTrash: "trash.fill"
        case .backInPlace: "arrow.uturn.backward.circle"
        case .gone: "trash.slash"
        case .unknown: "questionmark.circle"
        case .notTrashed: "minus"
        }
    }

    private var stateColor: Color {
        switch state {
        case .inTrash: .primary
        case .backInPlace: .green
        case .gone, .unknown, .notTrashed: .secondary
        }
    }
}

private struct HistoryActions: View {
    let model: CleanupHistoryViewModel
    let ids: Set<CleanupRecord.ID>

    var body: some View {
        let restorable = model.restorable(ids)
        let single = ids.count == 1 ? ids.first.flatMap(model.record(id:)) : nil

        Button(restorable.count > 1 ? "Put Back \(restorable.count) Items" : "Put Back") {
            Task { await model.restore(ids) }
        }
        .disabled(restorable.isEmpty || model.isRestoring)
        Button("Show in Trash") { model.showInTrash(ids) }
        if let single {
            Button("Show Original Location") { model.revealOriginal(single) }
            if let message = single.message {
                Divider()
                Text(message)
            }
        }
        Divider()
        Button(ids.count == 1 ? "Copy Original Path" : "Copy Original Paths") { model.copyPaths(ids) }
    }
}

private struct HistorySelectionBar: View {
    let model: CleanupHistoryViewModel

    var body: some View {
        let ids = model.tableSelection
        let restorable = model.restorable(ids)

        HStack(spacing: 12) {
            Text("\(ids.count.formatted()) selected")
                .fontWeight(.medium)
            if restorable.count != ids.count {
                Text(restorable.isEmpty ? "None can be put back" : "\(restorable.count.formatted()) can be put back")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Show in Trash") { model.showInTrash(ids) }
            Button {
                Task { await model.restore(ids) }
            } label: {
                if model.isRestoring {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Put Back")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(restorable.isEmpty || model.isRestoring)
            .help("Move the selected items from the Trash back to where they came from. Nothing is replaced.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

private struct RestoreResultsSheet: View {
    let results: [RestoreResult]
    let onDone: () -> Void

    var body: some View {
        let restored = results.filter(\.isRestored)
        let failed = results.filter { !$0.isRestored }

        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(restored.isEmpty ? "Nothing Was Put Back" : "Put Back \(restored.count.formatted()) \(restored.count == 1 ? "Item" : "Items")")
                    .font(.title2.weight(.semibold))
            } icon: {
                Image(systemName: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(failed.isEmpty ? .green : .orange)
            }

            if !restored.isEmpty {
                Text("Restored items are back where they were. Scan again to include them in MacCare's results.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !failed.isEmpty {
                Text("\(failed.count.formatted()) \(failed.count == 1 ? "item wasn't" : "items weren't") put back:")
                    .fontWeight(.medium)
                Table(failed) {
                    TableColumn("Name") { result in
                        Text(result.record.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(result.record.originalPath)
                    }
                    .width(min: 140, ideal: 200)
                    TableColumn("Reason") { result in
                        if case .failed(let reason) = result.outcome {
                            Text(reason)
                                .lineLimit(2)
                                .foregroundStyle(.secondary)
                                .help(reason)
                        }
                    }
                }
            } else {
                Spacer()
            }

            HStack {
                if !failed.isEmpty {
                    Button("Open Full Disk Access Settings…") { SystemSettingsLink.openFullDiskAccess() }
                }
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 640, minHeight: failed.isEmpty ? 180 : 380)
    }
}
