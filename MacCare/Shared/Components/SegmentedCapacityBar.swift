import SwiftUI

/// A horizontal storage bar like the one in System Settings. Unfilled space represents free space.
struct SegmentedCapacityBar: View {
    struct Segment: Identifiable {
        let title: String
        let bytes: Int64
        let color: Color
        var id: String { title }
    }

    let segments: [Segment]
    let total: Int64

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 1) {
                ForEach(segments) { segment in
                    Rectangle()
                        .fill(segment.color.gradient)
                        .frame(width: width(of: segment, in: geometry.size.width))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 20)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Storage usage")
        .accessibilityValue(segments.map { "\($0.title) \($0.bytes.formattedBytes)" }.joined(separator: ", "))
    }

    private func width(of segment: Segment, in available: CGFloat) -> CGFloat {
        guard total > 0 else { return 0 }
        return max(0, available * CGFloat(segment.bytes) / CGFloat(total))
    }
}

/// A thin proportional bar used in size columns.
struct SizeBar: View {
    let fraction: Double
    var color: Color = .accentColor

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(color.opacity(0.8))
                .frame(width: max(2, geometry.size.width * min(max(fraction, 0), 1)))
        }
        .frame(height: 5)
        .background(Capsule().fill(.quaternary))
        .accessibilityHidden(true)
    }
}
