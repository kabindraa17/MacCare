import QuickLook
import SwiftUI

extension View {
    /// Attaches Quick Look, the inspector sheet, and the Move to Trash sheets for `operations`.
    func fileOperations(_ operations: FileOperationsModel) -> some View {
        modifier(FileOperationsModifier(operations: operations))
    }
}

private struct FileOperationsModifier: ViewModifier {
    @Bindable var operations: FileOperationsModel

    func body(content: Content) -> some View {
        content
            .quickLookPreview($operations.quickLookURL, in: operations.quickLookItems)
            .sheet(item: $operations.inspected) { file in
                FileInspectorView(url: file.url, operations: operations)
            }
            .sheet(isPresented: Binding(
                get: { operations.cleanupStage != nil },
                set: { if !$0 { operations.dismissCleanup() } }
            )) {
                CleanupFlowSheet(operations: operations)
                    .interactiveDismissDisabled(operations.isCleanupRunning)
            }
    }
}

/// A checkbox for a table row.
struct SelectionCheckbox: View {
    @Binding var isOn: Bool
    let name: String

    var body: some View {
        Toggle(isOn: $isOn) {
            Text("Select \(name)")
        }
        .toggleStyle(.checkbox)
        .labelsHidden()
    }
}

/// Shows how many items are checked and offers the Move to Trash review.
struct SelectionBar: View {
    let selection: FileSelectionModel
    let onReview: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text("\(selection.count.formatted()) selected")
                .fontWeight(.medium)
            Text(selection.hasUnmeasuredItems ? "at least \(selection.totalBytes.formattedBytes)" : selection.totalBytes.formattedBytes)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("Deselect All") { selection.clear() }
            Button("Review & Move to Trash…", action: onReview)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.delete, modifiers: .command)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selection")
        .accessibilityIdentifier("selectionBar")
    }
}

/// Context menu actions for one or more items. Features add their own items through `extra`.
struct FileContextMenu<Extra: View>: View {
    let items: [SelectedItem]
    let operations: FileOperationsModel
    /// False when the feature offers its own Check and Uncheck actions through `extra`.
    var showsCheckActions = true
    @ViewBuilder var extra: Extra

    var body: some View {
        let urls = items.map(\.url)
        let single = items.count == 1 ? items.first : nil

        if let single {
            Button("Open") { operations.open(single.url) }
        }
        Button("Quick Look") { operations.toggleQuickLook(urls) }
        extra
        Divider()
        Button("Reveal in Finder") { operations.revealInFinder(urls) }
        if let single {
            Button("Open Enclosing Folder") { operations.openContainingFolder(single.url) }
        }
        Button(items.count == 1 ? "Copy Path" : "Copy Paths") { operations.copyPaths(urls) }
        if let single {
            Button("Get Info") { operations.showInfo(single.url) }
        }
        Divider()
        if showsCheckActions {
            let allChecked = items.allSatisfy { operations.selection.isSelected($0.path) }
            if allChecked {
                Button("Uncheck") { operations.selection.deselect(paths: items.map(\.path)) }
            } else {
                Button("Check") { operations.selection.select(items) }
            }
            Divider()
        }
        Button("Move to Trash…", role: .destructive) { operations.reviewTrash(items) }
    }
}

extension FileContextMenu where Extra == EmptyView {
    init(items: [SelectedItem], operations: FileOperationsModel) {
        self.init(items: items, operations: operations, extra: { EmptyView() })
    }
}

/// Bulk selection for the items currently visible in a list.
struct BulkSelectionMenu: View {
    let candidates: [SelectedItem]
    let selection: FileSelectionModel

    private static let sizeThresholds: [Int64] = [10_000_000, 100_000_000, 500_000_000, 1_000_000_000]
    private static let ageThresholds = [30, 90, 180, 365]

    var body: some View {
        Menu {
            Button("Check All") { apply(.all) }
            Button("Uncheck All") { selection.deselect(paths: candidates.map(\.path)) }
            Divider()
            Menu("Check by Kind") {
                let categories = Set(candidates.filter { $0.kind == .file }.map(\.category))
                ForEach(FileCategory.allCases.filter { categories.contains($0) }) { category in
                    Button(category.displayName) { apply(.category(category)) }
                }
            }
            Menu("Check by Extension") {
                ForEach(BulkSelectionCriterion.commonExtensions(in: candidates), id: \.ext) { entry in
                    Button(".\(entry.ext) (\(entry.count))") { apply(.fileExtension(entry.ext)) }
                }
            }
            Menu("Check by Size") {
                ForEach(Self.sizeThresholds, id: \.self) { bytes in
                    Button("\(bytes.formattedBytes) or Larger") { apply(.atLeast(bytes: bytes)) }
                }
            }
            Menu("Check by Last Modified") {
                ForEach(Self.ageThresholds, id: \.self) { days in
                    Button("Files Not Modified in \(days) Days") { apply(.notModifiedInDays(days)) }
                }
            }
        } label: {
            Label("Check", systemImage: "checklist")
        }
        .disabled(candidates.isEmpty)
        .help("Check several items in this folder at once")
    }

    private func apply(_ criterion: BulkSelectionCriterion) {
        let now = Date()
        selection.select(candidates.filter { criterion.matches($0, now: now) })
    }
}

extension FileSelectionModel {
    /// A binding that checks or unchecks `item`.
    func binding(for item: SelectedItem) -> Binding<Bool> {
        Binding(
            get: { self.isSelected(item.path) },
            set: { self.setSelected(item, $0) }
        )
    }
}

extension View {
    /// For a row with a checkbox that VoiceOver reads as one element. Combining hides the checkbox,
    /// so the row reports whether it's checked and offers Check or Uncheck itself.
    func checkableRow(isChecked: Binding<Bool>, isEnabled: Bool = true) -> some View {
        accessibilityElement(children: .combine)
            .accessibilityValue(isChecked.wrappedValue ? "Checked" : "Not checked")
            .accessibilityAction(named: isChecked.wrappedValue ? "Uncheck" : "Check") {
                if isEnabled { isChecked.wrappedValue.toggle() }
            }
    }
}
