import SwiftUI

struct ScanIssuesSheet: View {
    let result: ScanResult
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Items MacCare Couldn't Read")
                .font(.title2.weight(.semibold))

            Text("These items aren't included in the totals, so sizes may be low. “Permission denied” usually means macOS privacy protection blocked access. Granting MacCare Full Disk Access in System Settings may let it read more. No files were changed.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if result.totalIssueCount > result.issues.count {
                Text("Showing the first \(result.issues.count.formatted()) of \(result.totalIssueCount.formatted()).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Table(result.issues) {
                TableColumn("Problem") { issue in
                    Text(issue.kind.title)
                }
                .width(min: 110, ideal: 130, max: 160)

                TableColumn("Path") { issue in
                    Text(issue.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(issue.message)
                }
            }

            HStack {
                Button("Open Full Disk Access Settings…") { SystemSettingsLink.openFullDiskAccess() }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 720, minHeight: 420, idealHeight: 480)
    }
}
