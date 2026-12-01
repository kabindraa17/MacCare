import ImageIO
import SwiftUI

/// Groups of photos that look alike, such as burst shots or resized copies, from the latest scan.
struct SimilarPhotosView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let model = appState.similarPhotos

        ScanResultGate(
            idleTitle: "Scan to Find Similar Photos",
            idleSystemImage: SidebarItem.similarPhotos.systemImage,
            idleDescription: "MacCare looks at the images in the results of a scan and groups the ones that look alike, such as burst shots, edited versions and resized copies. Scanning never changes anything."
        ) { _, result in
            SimilarPhotosContent(result: result, model: model, operations: appState.similarPhotosFiles)
        }
        .navigationTitle(SidebarItem.similarPhotos.title)
        .toolbar {
            ToolbarItemGroup {
                if model.isSearching {
                    Button("Stop", systemImage: "stop.fill") { model.cancel() }
                        .help("Stop comparing photos")
                } else {
                    ScanControls(scanHelp: "Scan the selected folder again to find similar photos")
                }
            }
        }
    }
}

private struct SimilarPhotosContent: View {
    let result: ScanResult
    @Bindable var model: SimilarPhotosViewModel
    let operations: FileOperationsModel

    var body: some View {
        Group {
            switch model.phase(for: result) {
            case .idle:
                start(notice: nil)
            case .cancelled:
                start(notice: "The search was stopped. Nothing was changed.")
            case .failed(_, let message):
                start(notice: "The search failed: \(message)")
            case .searching(_, let progress):
                SearchProgressView(progress: progress) { model.cancel() }
            case .finished(let report):
                if report.groups.isEmpty {
                    ContentUnavailableView {
                        Label("No Similar Photos", systemImage: "checkmark.circle")
                    } description: {
                        Text("None of the \(report.consideredCount.formatted()) images in “\(result.root.name)” look alike.")
                    } actions: {
                        Button("Search Again") { model.start(for: result) }
                    }
                } else {
                    SimilarPhotoResults(report: report, model: model, operations: operations) { model.start(for: result) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
        .fileOperations(operations)
    }

    private func start(notice: String?) -> some View {
        VStack(spacing: 18) {
            Image(systemName: SidebarItem.similarPhotos.systemImage)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Find Similar Photos")
                    .font(.title2.weight(.semibold))
                Text("MacCare reads a small preview of each image in “\(result.root.name)” and groups the ones that look alike. Nothing is checked for you: you choose which photos to keep.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }
            if let notice {
                Label(notice, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                Picker("Match", selection: $model.criteria.similarity) {
                    ForEach(SimilarPhotoCriteria.Similarity.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Nearly Identical finds resized or recompressed copies. Similar also finds burst shots and photos taken moments apart.")
                Picker("Compare images of", selection: $model.criteria.minimumSize) {
                    ForEach(SimilarPhotoCriteria.sizeChoices, id: \.self) { bytes in
                        Text(bytes <= 1 ? "Any size" : "\(bytes.formattedBytes) or larger").tag(bytes)
                    }
                }
                .fixedSize()
                Toggle("Include hidden files", isOn: $model.criteria.includeHidden)
                Toggle("Include the Library folder", isOn: $model.criteria.includeLibrary)
                    .help("Apps keep images in Library, such as artwork and caches")
                Text("Photos inside your Photos library are never included. Use the Photos app to manage them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 400, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            }

            Button("Find Similar Photos") { model.start(for: result) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SearchProgressView: View {
    let progress: SimilarPhotoProgress
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Comparing Photos…")
                .font(.title3.weight(.semibold))
            Group {
                if progress.total > 0, progress.done >= progress.total {
                    // Every image is read; grouping them can take a moment for large collections.
                    ProgressView {
                        Text("Grouping \(progress.total.formatted()) images…")
                            .monospacedDigit()
                    }
                } else {
                    ProgressView(value: progress.fraction) {
                        Text("\(progress.done.formatted()) of \(progress.total.formatted()) images")
                            .monospacedDigit()
                    } currentValueLabel: {
                        Text(progress.currentName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .frame(maxWidth: 460)
            Button("Stop", role: .cancel, action: onStop)
                .keyboardShortcut(.cancelAction)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Results

private struct SimilarPhotoResults: View {
    let report: SimilarPhotoReport
    let model: SimilarPhotosViewModel
    let operations: FileOperationsModel
    let onSearchAgain: () -> Void

    @AppStorage(DoubleClickAction.storageKey) private var doubleClickAction: DoubleClickAction = .quickLook

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(report.groups) { group in
                        groupView(group)
                    }
                }
                .padding(20)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 28) {
            stat("Groups", report.groups.count.formatted())
            stat("Photos", report.photoCount.formatted())
            stat("Extra Copies", report.extraBytes.formattedBytes)
                .help("Space freed by keeping only the best photo in each group")
            if report.unreadableCount > 0 {
                stat("Couldn't Read", report.unreadableCount.formatted())
                    .help("Images MacCare couldn't open, for example because they're damaged")
            }
            Spacer()
            Button("Search Again", action: onSearchAgain)
            Button("Check All but the Best") { model.checkAllButBest() }
                .help("In each group, check every photo except the one with the highest resolution")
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

    private func groupView(_ group: SimilarPhotoGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(group.photos.count) Similar Photos")
                    .font(.headline)
                Text(group.extraBytes.formattedBytes + " in extra copies")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Menu("Check") {
                    Button("Check All but the Best") { model.checkAllButBest(in: group) }
                    Button("Uncheck All") { model.uncheckAll(in: group) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(group.photos) { photo in
                        PhotoTile(
                            photo: photo,
                            isBest: photo.id == group.best.id,
                            isChecked: operations.selection.binding(for: photo.selectedItem)
                        )
                        .contextMenu {
                            FileContextMenu(items: [photo.selectedItem], operations: operations)
                        }
                        .onTapGesture(count: 2) {
                            switch doubleClickAction {
                            case .open: operations.open(photo.url)
                            case .quickLook: operations.toggleQuickLook(group.photos.map(\.url), focus: photo.url)
                            }
                        }
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }
}

private struct PhotoTile: View {
    let photo: SimilarPhoto
    let isBest: Bool
    @Binding var isChecked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PhotoThumbnail(url: photo.url)
                .overlay(alignment: .topLeading) {
                    SelectionCheckbox(isOn: $isChecked, name: photo.name)
                        .padding(6)
                }
                .overlay(alignment: .topTrailing) {
                    if isBest {
                        Text("Best")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .foregroundStyle(.white)
                            .background(.green, in: Capsule())
                            .padding(6)
                            .help("Highest resolution in this group")
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isChecked ? Color.accentColor : .clear, lineWidth: 2)
                }
            Text(photo.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(photo.path)
            Text("\(photo.dimensions) · \(photo.allocatedSize.formattedBytes)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(width: 168)
    }
}

/// A small preview, read off the main actor.
private struct PhotoThumbnail: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: 168, height: 126)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
        .task(id: url) { image = await Self.thumbnail(of: url) }
    }

    @concurrent
    private static func thumbnail(of url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 336,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
