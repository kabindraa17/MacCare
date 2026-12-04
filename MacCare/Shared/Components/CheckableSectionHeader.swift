import SwiftUI

/// A list section's header with a disclosure chevron, a checkbox that checks or clears every item
/// in the section, a count and an explanation.
struct CheckableSectionHeader: View {
    let id: String
    let title: String
    let count: Int
    let explanation: String
    @Binding var collapsed: Set<String>
    let checkboxes: [Binding<Bool>]

    var body: some View {
        let isExpanded = !collapsed.contains(id)

        HStack(alignment: .top, spacing: 8) {
            Button {
                if isExpanded { collapsed.insert(id) } else { collapsed.remove(id) }
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse \(title)" : "Expand \(title)")

            Toggle(sources: checkboxes, isOn: \.self) {
                Text("Select all \(title)")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(count.formatted())
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }
}
