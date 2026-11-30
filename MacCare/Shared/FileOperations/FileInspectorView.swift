import AppKit
import SwiftUI

/// MacCare's Get Info: general details, dates, permissions and extended metadata for one item.
struct FileInspectorView: View {
    let url: URL
    let operations: FileOperationsModel

    @Environment(\.dismiss) private var dismiss
    @State private var metadata: Result<FileMetadata, any Error>?
    @State private var folderSize: FolderSizeState = .notApplicable

    enum FolderSizeState {
        case notApplicable, calculating, measured(FolderSize), failed(String)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            HStack {
                Button("Reveal in Finder") { operations.revealInFinder([url]) }
                Button("Copy Path") { operations.copyPaths([url]) }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 620)
        .task(id: url) { await load() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                if case .success(let metadata) = metadata, let type = metadata.typeDescription {
                    Text(type).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(14)
    }

    @ViewBuilder
    private var content: some View {
        switch metadata {
        case nil:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failure(let error):
            ContentUnavailableView(
                "Information Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text(error.localizedDescription)
            )
        case .success(let metadata):
            Form {
                Section("General") {
                    row("Where", (url.path as NSString).deletingLastPathComponent)
                    sizeRows(metadata)
                    if let volume = metadata.volumeName { row("Volume", volume) }
                    if let destination = metadata.symlinkDestination { row("Link points to", destination) }
                }
                Section("Dates") {
                    dateRow("Created", metadata.creationDate)
                    dateRow("Modified", metadata.modificationDate)
                    dateRow("Added to folder", metadata.addedDate)
                    dateRow("Last opened", metadata.accessDate)
                        .help("macOS doesn't update this reliably, so it doesn't prove whether a file is used.")
                }
                Section("Permissions") {
                    if let owner = metadata.owner { row("Owner", owner) }
                    if let group = metadata.group { row("Group", group) }
                    if let permissions = metadata.permissionsString { row("Permissions", permissions, monospaced: true) }
                    row("Locked", metadata.isLocked ? "Yes" : "No")
                    row("Hidden", metadata.isHidden ? "Yes" : "No")
                }
                Section("Advanced") {
                    if let uti = metadata.contentTypeIdentifier { row("Uniform Type", uti, monospaced: true) }
                    if let identifier = metadata.fileIdentifier { row("File ID", String(identifier), monospaced: true) }
                    if let links = metadata.hardLinkCount, !metadata.kind.isContainer { row("Hard links", links.formatted()) }
                    if metadata.isQuarantined { row("Quarantine", "Downloaded from the internet") }
                    ForEach(metadata.whereFroms, id: \.self) { source in
                        row("Downloaded from", source)
                    }
                    if !metadata.extendedAttributeNames.isEmpty {
                        LabeledContent("Extended attributes") {
                            VStack(alignment: .trailing, spacing: 2) {
                                ForEach(metadata.extendedAttributeNames, id: \.self) { name in
                                    Text(name).font(.caption.monospaced())
                                }
                            }
                            .textSelection(.enabled)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder
    private func sizeRows(_ metadata: FileMetadata) -> some View {
        if let logical = metadata.logicalSize, let allocated = metadata.allocatedSize {
            row("Size", "\(logical.formattedBytes) (\(logical.formatted()) bytes)")
            row("On disk (estimated)", allocated.formattedBytes)
        } else {
            switch folderSize {
            case .notApplicable:
                EmptyView()
            case .calculating:
                LabeledContent("Size") { ProgressView().controlSize(.small) }
            case .measured(let size):
                row("Size", "\(size.logicalSize.formattedBytes) for \(size.fileCount.formatted()) items")
                row("On disk (estimated)", size.allocatedSize.formattedBytes)
                if !size.isComplete {
                    row("Couldn't read", "\(size.unreadableCount.formatted()) items. The total may be low.")
                }
            case .failed(let message):
                row("Size", message)
            }
        }
    }

    private func row(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        LabeledContent(title) {
            Text(value)
                .font(monospaced ? .body.monospaced() : .body)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func dateRow(_ title: String, _ date: Date?) -> some View {
        LabeledContent(title) {
            if let date {
                Text(date, format: .dateTime.year().month().day().hour().minute())
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        let result = operations.metadata(for: url)
        metadata = result
        guard case .success(let loaded) = result, loaded.kind.isContainer else { return }
        folderSize = .calculating
        do {
            folderSize = .measured(try await operations.folderSize(of: url))
        } catch is CancellationError {
            return
        } catch {
            folderSize = .failed(error.localizedDescription)
        }
    }
}
