import simd

/// Glass shows what is behind it, so a piece can only be drawn when everything behind it is finished.
/// Pieces that do not overlap on the screen can share a layer. That keeps the number of render passes small.
struct LayerPlan {
    struct Item {
        var index: Int
        var depth: Float                    // distance along the view
        var depthRange: ClosedRange<Float>  // of all corners
        var slope: SIMD3<Float>             // the middle plane: 1 / depth = dot(slope, (x, y, 1)) at the place x, y on the screen
        var outline: [SIMD2<Float>]         // convex, on the screen from -1 to 1
        var low: SIMD2<Float>
        var high: SIMD2<Float>

        init?(index: Int, depth: Float, depthRange: ClosedRange<Float>, slope: SIMD3<Float>, points: [SIMD2<Float>]) {
            low = points.reduce(SIMD2(repeating: .infinity), simd_min)
            high = points.reduce(SIMD2(repeating: -.infinity), simd_max)
            guard low.x < 1, low.y < 1, high.x > -1, high.y > -1 else { return nil }
            self.index = index
            self.depth = depth
            self.depthRange = depthRange
            self.slope = slope
            outline = Self.hull(points)
        }

        /// The rubber band around the points (Andrew's monotone chain).
        private static func hull(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
            let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
            func chain(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
                var chain: [SIMD2<Float>] = []
                for p in points {
                    while chain.count > 1 {
                        let a = chain[chain.count - 1] - chain[chain.count - 2], b = p - chain[chain.count - 1]
                        if a.x * b.y - a.y * b.x > 0 { break }
                        chain.removeLast()
                    }
                    chain.append(p)
                }
                return Array(chain.dropLast())
            }
            return chain(sorted) + chain(sorted.reversed())
        }

        func overlaps(_ other: Item) -> Bool {
            guard low.x < other.high.x, other.low.x < high.x, low.y < other.high.y, other.low.y < high.y else { return false }
            return !isSeparated(from: other) && !other.isSeparated(from: self)
        }

        /// True when one edge of this outline has the whole other outline on its outer side.
        private func isSeparated(from other: Item) -> Bool {
            for i in outline.indices {
                let edge = outline[(i + 1) % outline.count] - outline[i]
                let length = simd_length(edge)
                guard length > 1e-6 else { continue }
                let outward = SIMD2(edge.y, -edge.x) / length
                let start = simd_dot(outward, outline[i])
                // Neighbours in the whole pane touch each other. That does not count.
                if other.outline.allSatisfy({ simd_dot(outward, $0) - start > -0.012 }) { return true }
            }
            return false
        }
    }

    /// From back to front.
    private(set) var layers: [[Item]] = []

    init(_ items: [Item], limit: Int) {
        // For each piece: the pieces that lie in front of it, and how many behind it are not placed yet.
        var inFront = [[Int]](repeating: [], count: items.count)
        var waiting = [Int](repeating: 0, count: items.count)
        for a in items.indices {
            for b in 0..<a where items[a].overlaps(items[b]) {
                let aIsBehind = Self.isBehind(items[a], items[b])
                let (back, front) = aIsBehind ? (a, b) : (b, a)
                inFront[back].append(front)
                waiting[front] += 1
            }
        }
        var level = [Int](repeating: 0, count: items.count)
        var open = Set(items.indices)
        while !open.isEmpty {
            // Three pieces can overlap in a circle, like the flaps of a box. Then the farthest one starts.
            let next = open.first { waiting[$0] == 0 } ?? open.max { items[$0].depth < items[$1].depth }!
            open.remove(next)
            for front in inFront[next] where open.contains(front) {
                waiting[front] -= 1
                level[front] = max(level[front], level[next] + 1)
            }
        }
        // Too many layers: the ones at the very back are joined.
        let count = (level.max() ?? -1) + 1, joined = max(0, count - limit)
        layers = Array(repeating: [], count: min(count, limit))
        for i in items.indices.sorted(by: { (level[$0], -items[$0].depth) < (level[$1], -items[$1].depth) }) {
            layers[max(0, level[i] - joined)].append(items[i])
        }
    }

    /// Compares two pieces at a place where they cover each other. The distance of their middles is not enough:
    /// a large tilted piece can have its middle farther away and still be in front.
    private static func isBehind(_ a: Item, _ b: Item) -> Bool {
        var shared = a.outline
        for i in b.outline.indices {
            let start = b.outline[i], edge = b.outline[(i + 1) % b.outline.count] - start
            let outward = SIMD2(edge.y, -edge.x)
            shared = CrackPattern.cut(shared, normal: outward, distance: simd_dot(outward, start), smallest: 0)
        }
        guard !shared.isEmpty else { return a.depth > b.depth }
        let middle = shared.reduce(.zero, +) / Float(shared.count)
        func depth(_ item: Item) -> Float {
            let inverse = simd_dot(item.slope, SIMD3(middle, 1))
            guard inverse > 1e-4 else { return item.depth }
            return min(max(1 / inverse, item.depthRange.lowerBound), item.depthRange.upperBound)
        }
        return depth(a) > depth(b)
    }
}
