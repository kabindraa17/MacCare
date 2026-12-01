import CoreGraphics
import Foundation

/// Squarified treemap layout (Bruls, Huizing and van Wijk, 2000). Rectangles are kept as close to
/// square as possible, which makes sizes easier to compare than long thin strips.
enum TreemapLayout {
    /// Returns one rectangle per value, in the same order, whose areas are proportional to the values
    /// and which together fill `rect`. Values should be sorted largest first for the best result.
    /// Zero and negative values get an empty rectangle.
    static func squarify(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var frames = [CGRect](repeating: .zero, count: values.count)
        let positive = values.indices.filter { values[$0] > 0 && values[$0].isFinite }
        let total = positive.reduce(0.0) { $0 + values[$1] }
        guard total > 0, rect.width > 0, rect.height > 0 else { return frames }

        let scale = Double(rect.width * rect.height) / total
        let areas = positive.map { values[$0] * scale }
        var remaining = rect
        var start = 0

        while start < areas.count {
            let side = Double(min(remaining.width, remaining.height))
            var end = start + 1
            var rowSum = areas[start]
            var rowMin = areas[start]
            var rowMax = areas[start]
            var current = worstRatio(sum: rowSum, min: rowMin, max: rowMax, side: side)

            // Keep adding items to the row while that makes its worst aspect ratio no worse.
            while end < areas.count {
                let area = areas[end]
                let candidate = worstRatio(sum: rowSum + area, min: Swift.min(rowMin, area), max: Swift.max(rowMax, area), side: side)
                guard candidate <= current else { break }
                rowSum += area
                rowMin = Swift.min(rowMin, area)
                rowMax = Swift.max(rowMax, area)
                current = candidate
                end += 1
            }

            let isLastRow = end == areas.count
            remaining = place(
                rowAreas: areas[start..<end],
                indices: positive[start..<end],
                rowSum: rowSum,
                in: remaining,
                fillRemaining: isLastRow,
                frames: &frames
            )
            start = end
        }
        return frames
    }

    /// The largest aspect ratio (≥ 1) among items in a row laid along a side of length `side`.
    private static func worstRatio(sum: Double, min: Double, max: Double, side: Double) -> Double {
        guard sum > 0, min > 0, side > 0 else { return .infinity }
        let sideSquared = side * side
        let sumSquared = sum * sum
        return Swift.max(sideSquared * max / sumSquared, sumSquared / (sideSquared * min))
    }

    /// Places a row along the shorter side of `rect` and returns the space left over.
    private static func place(
        rowAreas: ArraySlice<Double>,
        indices: ArraySlice<Int>,
        rowSum: Double,
        in rect: CGRect,
        fillRemaining: Bool,
        frames: inout [CGRect]
    ) -> CGRect {
        if rect.width >= rect.height {
            // A column on the left edge.
            let width = fillRemaining ? rect.width : CGFloat(rowSum / Double(rect.height))
            var y = rect.minY
            for (offset, (area, index)) in zip(rowAreas, indices).enumerated() {
                let isLast = offset == rowAreas.count - 1
                let height = isLast ? rect.maxY - y : CGFloat(area / Double(width))
                frames[index] = CGRect(x: rect.minX, y: y, width: width, height: height)
                y += height
            }
            return CGRect(x: rect.minX + width, y: rect.minY, width: max(0, rect.width - width), height: rect.height)
        } else {
            // A row along the top edge.
            let height = fillRemaining ? rect.height : CGFloat(rowSum / Double(rect.width))
            var x = rect.minX
            for (offset, (area, index)) in zip(rowAreas, indices).enumerated() {
                let isLast = offset == rowAreas.count - 1
                let width = isLast ? rect.maxX - x : CGFloat(area / Double(height))
                frames[index] = CGRect(x: x, y: rect.minY, width: width, height: height)
                x += width
            }
            return CGRect(x: rect.minX, y: rect.minY + height, width: rect.width, height: max(0, rect.height - height))
        }
    }
}

/// One tile in a folder's treemap: an item from the folder, or all the items too small to draw.
struct TreemapItem: Identifiable, Sendable {
    enum Content: Sendable {
        case node(FileNode)
        /// Items too small to show individually, combined into one tile.
        case smallerItems(count: Int)
    }

    let content: Content
    let bytes: Int64

    var id: String {
        switch content {
        case .node(let node): "n:" + node.name
        case .smallerItems: "smaller"
        }
    }

    var node: FileNode? {
        if case .node(let node) = content { return node }
        return nil
    }

    /// The tiles for a folder's children, largest first. Children that would be smaller than
    /// `minimumFraction` of the folder, or beyond `maximumCount`, are combined into one tile so the
    /// map stays readable. Empty items are left out.
    static func items(for folder: FileNode, maximumCount: Int = 150, minimumFraction: Double = 0.002) -> [TreemapItem] {
        let total = folder.allocatedSize
        guard total > 0 else { return [] }
        let sorted = folder.children.filter { $0.allocatedSize > 0 }.sorted(by: FileNode.largestFirst)
        let threshold = Int64(Double(total) * minimumFraction)

        var items: [TreemapItem] = []
        var restCount = 0
        var restBytes: Int64 = 0
        for child in sorted {
            if items.count < maximumCount && child.allocatedSize >= threshold {
                items.append(TreemapItem(content: .node(child), bytes: child.allocatedSize))
            } else {
                restCount += 1
                restBytes += child.allocatedSize
            }
        }
        // A single leftover item is shown as itself rather than as a group of one.
        if restCount == 1, let last = sorted.last {
            items.append(TreemapItem(content: .node(last), bytes: last.allocatedSize))
        } else if restCount > 1 {
            items.append(TreemapItem(content: .smallerItems(count: restCount), bytes: restBytes))
        }
        return items
    }
}
