import SwiftUI

/// Actual disk usage as reported by macOS. Kept separate from scan-based figures.
struct DiskOverviewCard: View {
    let state: DashboardViewModel.VolumeState
    /// Opens System Diagnostics. Offered when storage is running low.
    var onShowDiagnostics: (() -> Void)?

    var body: some View {
        Card(title: "Startup Disk", systemImage: "internaldrive") {
            switch state {
            case .loading:
                AnimationView(animation: .dashboard, size: 72)
                    .frame(maxWidth: .infinity, minHeight: 80)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            case .loaded(let info):
                loaded(info)
            }
        }
    }

    private func loaded(_ info: VolumeInfo) -> some View {
        let purgeable = info.estimatedPurgeable ?? 0
        let segments = [
            SegmentedCapacityBar.Segment(title: "Used", bytes: info.usedCapacity - purgeable, color: .accentColor),
            SegmentedCapacityBar.Segment(title: "Purgeable (estimated)", bytes: purgeable, color: .gray),
        ]

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(info.name)
                    .font(.title2.weight(.semibold))
                if let format = info.formatDescription {
                    Text(format)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(info.availableCapacity.formattedBytes) available of \(info.totalCapacity.formattedBytes)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            SegmentedCapacityBar(segments: segments, total: info.totalCapacity)

            let health = StorageHealth.evaluate(info)
            if health.level >= .warning {
                HStack(alignment: .top, spacing: 8) {
                    HealthIcon(level: health.level)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(health.title)
                            .fontWeight(.medium)
                        Text(health.message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if let onShowDiagnostics {
                        Button("View Diagnostics", action: onShowDiagnostics)
                    }
                }
                .padding(10)
                .background((health.level == .critical ? Color.red : Color.orange).opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 24) {
                legendItem("Used", info.usedCapacity - purgeable, color: .accentColor)
                if info.estimatedPurgeable != nil {
                    legendItem("Purgeable (estimated)", purgeable, color: .gray)
                }
                legendItem("Free", info.availableCapacity, color: Color(nsColor: .quaternaryLabelColor))
            }

            Text("Figures come from macOS. Purgeable space (such as optimized iCloud files, system caches and local snapshots) is an estimate. macOS frees it automatically when space is needed, so MacCare doesn't count it as recoverable.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func legendItem(_ title: String, _ bytes: Int64, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).foregroundStyle(.secondary)
            Text(bytes.formattedBytes).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}
