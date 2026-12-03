import SwiftUI

/// Reminds you that space from MacCare's cleanups is freed only when you empty the Trash.
struct TrashReminderCard: View {
    let reminder: TrashReminder
    let onShowInFinder: () -> Void
    let onShowHistory: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "trash")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(reminder.title)
                    .font(.headline)
                    .accessibilityIdentifier("trashReminder.title")
                Text(reminder.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 6) {
                if !reminder.trashURLs.isEmpty {
                    Button("Show in Trash", action: onShowInFinder)
                        .help("Show these items in Finder, where you can empty the Trash or put items back.")
                        .accessibilityIdentifier("trashReminder.show")
                }
                Button("Cleanup History", action: onShowHistory)
                    .buttonStyle(.link)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trashReminder")
    }
}
