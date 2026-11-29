import Foundation
import CoreGraphics

public struct TreemapItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var value: Double
    public init(id: String, label: String, value: Double) { self.id = id; self.label = label; self.value = value }
}

public struct TreemapTile: Identifiable, Hashable, Sendable {
    public var item: TreemapItem
    public var rect: CGRect
    public var id: String { item.id }
}

/// Squarified treemap layout (Bruls, Huijsen, van Wijk): tiles stay as close to square as possible,
/// which keeps labels readable. Pure function, no UI types beyond CGRect.
public enum Treemap {
    public static func layout(_ items: [TreemapItem], in rect: CGRect) -> [TreemapTile] {
        let sorted = items.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let total = sorted.reduce(0.0) { $0 + $1.value }
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }
        let scale = Double(rect.width * rect.height) / total

        var tiles: [TreemapTile] = []
        var free = rect
        var row: [(item: TreemapItem, area: Double)] = []

        func worst(_ areas: [Double], side: Double) -> Double {
            guard let lo = areas.min(), let hi = areas.max(), lo > 0 else { return .infinity }
            let sum = areas.reduce(0, +)
            let s2 = side * side, sum2 = sum * sum
            return max(s2 * hi / sum2, sum2 / (s2 * lo))
        }

        func flush() {
            guard !row.isEmpty else { return }
            let sum = row.reduce(0.0) { $0 + $1.area }
            if free.width >= free.height {
                // Lay the row out as a column on the left.
                let w = CGFloat(sum) / free.height
                var y = free.minY
                for r in row {
                    let h = CGFloat(r.area) / w
                    tiles.append(TreemapTile(item: r.item, rect: CGRect(x: free.minX, y: y, width: w, height: h)))
                    y += h
                }
                free = CGRect(x: free.minX + w, y: free.minY, width: free.width - w, height: free.height)
            } else {
                // Lay the row out along the top.
                let h = CGFloat(sum) / free.width
                var x = free.minX
                for r in row {
                    let w = CGFloat(r.area) / h
                    tiles.append(TreemapTile(item: r.item, rect: CGRect(x: x, y: free.minY, width: w, height: h)))
                    x += w
                }
                free = CGRect(x: free.minX, y: free.minY + h, width: free.width, height: free.height - h)
            }
            row = []
        }

        for item in sorted {
            let entry = (item: item, area: item.value * scale)
            let side = Double(min(free.width, free.height))
            let current = row.map(\.area)
            if row.isEmpty || worst(current + [entry.area], side: side) <= worst(current, side: side) {
                row.append(entry)
            } else {
                flush()
                row = [entry]
            }
        }
        flush()
        return tiles
    }
}
