import SwiftUI

struct ScanProgressView: View {
    let location: ScanLocation
    let progress: ScanProgress
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            // The total isn't known in advance, so the indicator is indeterminate and the counts show activity.
            ProgressView()
                .controlSize(.large)

            Text("Scanning “\(location.displayName)”…")
                .font(.title3.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                stat("Files", progress.filesVisited.formatted())
                stat("Folders", progress.directoriesVisited.formatted())
                stat("Size found so far", progress.allocatedBytes.formattedBytes)
                stat("Couldn't read", progress.issueCount.formatted())
                stat("Elapsed", progress.elapsed.formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))
            }
            .font(.callout)

            Text(progress.currentPath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 560)
                .accessibilityLabel("Current folder")
                .accessibilityValue(progress.currentPath)

            Button("Cancel Scan", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .monospacedDigit()
        }
    }
}
