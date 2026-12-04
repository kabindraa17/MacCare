import SwiftUI

/// Review → progress → results for moving items to the Trash.
struct CleanupFlowSheet: View {
    let operations: FileOperationsModel

    var body: some View {
        Group {
            switch operations.cleanupStage {
            case .reviewing(let plan):
                CleanupReviewView(plan: plan, operations: operations)
            case .running(_, let progress):
                CleanupProgressView(progress: progress) { operations.cancelCleanup() }
            case .finished(let report):
                CleanupResultView(report: report, operations: operations)
            case nil:
                EmptyView()
            }
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 440, idealHeight: 520)
    }
}

private struct CleanupReviewView: View {
    let plan: CleanupPlan
    let operations: FileOperationsModel
    @State private var excluded: Set<String> = []

    var body: some View {
        let included = plan.items.filter { !excluded.contains($0.path) }
        let includedBytes = included.reduce(Int64(0)) { $0 + $1.allocatedSize }
        let warnings = plan.warnings()

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Move \(included.count.formatted()) \(included.count == 1 ? "Item" : "Items") to the Trash?")
                    .font(.title2.weight(.semibold))
                Text("\(plan.containsUnmeasuredFolders ? "At least " : "")\(includedBytes.formattedBytes). You can restore items from the Trash in Finder until you empty it. Space is freed only when the Trash is emptied.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            Table(plan.items) {
                TableColumn("") { item in
                    SelectionCheckbox(isOn: inclusionBinding(for: item.path), name: item.name)
                }
                .width(24)
                TableColumn("Name") { item in
                    Label(item.name, systemImage: item.kind.isContainer ? "folder.fill" : "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .width(min: 160, ideal: 220)
                TableColumn("Location") { item in
                    Text((item.path as NSString).deletingLastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(.secondary)
                        .help(item.path)
                }
                TableColumn("Size") { item in
                    Text(item.isSizeKnown ? item.allocatedSize.formattedBytes : "Not measured")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 100)
            }

            HStack {
                Text("Each item is checked again before it's moved. Anything that changed since you selected it is skipped.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { operations.dismissCleanup() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cleanup.cancel")
                Button("Move to Trash", role: .destructive) { operations.confirmCleanup(excluding: excluded) }
                    .disabled(included.isEmpty)
                    .accessibilityIdentifier("cleanup.confirm")
            }
        }
        .padding(20)
    }
}

extension CleanupReviewView {
    fileprivate func inclusionBinding(for path: String) -> Binding<Bool> {
        let excluded = $excluded
        return Binding(
            get: { !excluded.wrappedValue.contains(path) },
            set: { isIncluded in
                if isIncluded {
                    excluded.wrappedValue.remove(path)
                } else {
                    excluded.wrappedValue.insert(path)
                }
            }
        )
    }
}

private struct CleanupProgressView: View {
    let progress: CleanupProgress
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            AnimationView(animation: .cleaning, size: 110)
            Text("Moving Items to the Trash…")
                .font(.title3.weight(.semibold))
            ProgressView(value: progress.fraction) {
                Text("\(progress.completed.formatted()) of \(progress.total.formatted())")
                    .monospacedDigit()
            } currentValueLabel: {
                Text(progress.currentName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: 420)
            Button("Stop", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
                .help("Stop after the current item. Items already moved stay in the Trash.")
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CleanupResultView: View {
    let report: CleanupReport
    let operations: FileOperationsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(report.trashed.isEmpty ? "Nothing Was Moved" : "Moved \(report.trashed.count.formatted()) \(report.trashed.count == 1 ? "Item" : "Items") to the Trash")
                    .font(.title2.weight(.semibold))
                    .accessibilityIdentifier("cleanup.resultTitle")
            } icon: {
                Image(systemName: report.notTrashed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.notTrashed.isEmpty ? .green : .orange)
            }

            if !report.trashed.isEmpty {
                Text("\(report.trashedBytes.formattedBytes) is in the Trash. It's freed when you empty the Trash, and you can restore items from the Trash in Finder until then.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !report.notTrashed.isEmpty {
                Text("\(report.notTrashed.count.formatted()) \(report.notTrashed.count == 1 ? "item wasn't" : "items weren't") moved:")
                    .fontWeight(.medium)
                Table(report.notTrashed) {
                    TableColumn("Name") { result in
                        Text(result.item.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(result.item.path)
                    }
                    .width(min: 160, ideal: 220)
                    TableColumn("Reason") { result in
                        Text(result.message ?? "")
                            .lineLimit(2)
                            .foregroundStyle(.secondary)
                            .help(result.message ?? "")
                    }
                }
            } else {
                Spacer()
                if !report.trashed.isEmpty {
                    AnimationView(animation: .success, size: 120)
                        .frame(maxWidth: .infinity)
                    Spacer()
                }
            }

            HStack {
                if !report.trashLocations.isEmpty {
                    Button("Show in Trash") {
                        operations.revealInFinder(Array(report.trashLocations.prefix(100)))
                    }
                }
                Spacer()
                Button("Done") { operations.dismissCleanup() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("cleanup.done")
            }
        }
        .padding(20)
    }
}
