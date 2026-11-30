import SwiftUI

/// Shown for modules that haven't been built yet, so the app never pretends a feature works.
struct PlannedFeatureView: View {
    let item: SidebarItem

    var body: some View {
        ContentUnavailableView {
            Label(item.title, systemImage: item.systemImage)
        } description: {
            VStack(spacing: 8) {
                Text(item.plannedDescription)
                if let phase = item.plannedPhase {
                    Text("Not built yet. Planned for Phase \(phase).")
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .navigationTitle(item.title)
    }
}
