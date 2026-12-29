import simd

/// Cuts a pane the way a hit cuts it: cracks run out from the point of impact like spokes, other cracks
/// join them like rings, and the largest pieces break once more. Every piece is convex.
struct CrackPattern {
    typealias Polygon = [SIMD2<Float>]      // counterclockwise

    private(set) var pieces: [Polygon] = []
    /// The crushed glass right at the point of impact.
    private(set) var splinters: [Polygon] = []
    let impact: SIMD2<Float>

    /// - Parameter lastHit: where the pane before this one was hit, as a part of its size. The new hit is somewhere else.
    init(paneSize: SIMD2<Float>, count: Int, splinterCount: Int, lastHit: SIMD2<Float>? = nil, using dice: inout SeededGenerator) {
        var hit: SIMD2<Float>
        repeat {
            hit = [.random(in: -0.42...0.42, using: &dice), .random(in: -0.40...0.40, using: &dice)]
        } while lastHit.map { simd_distance($0, hit) < 0.3 } ?? false
        impact = paneSize * hit

        // Every hit has its own character: few long cracks or many, narrow rings or wide ones, even or wild pieces.
        let spokes = Int.random(in: 5...13, using: &dice)
        let wide = Float.random(in: 0.65...1.6, using: &dice), wildness = Float.random(in: 0.5...1.6, using: &dice)
        let count = Int(Float(count) * .random(in: 0.8...1.2, using: &dice))
        let turn = Float.random(in: 0 ..< 2 * .pi, using: &dice)
        let directions = (0..<spokes).map { spoke -> SIMD2<Float> in
            let angle = turn + (Float(spoke) + .random(in: -0.38...0.38, using: &dice)) / Float(spokes) * 2 * .pi
            return [cos(angle), sin(angle)]
        }
        // The last ring lies far outside; the rim of the pane cuts it.
        let rings: [Float] = [0, 0.4, 2.3 * wide, 5.2 * wide, 300]
        let corners = rings.map { radius in
            directions.map { impact + $0 * (radius * Float.random(in: 0.7...1.3, using: &dice)) }
        }

        for ring in 0 ..< rings.count - 1 {
            for a in 0..<spokes {
                let b = (a + 1) % spokes
                var cell = [corners[ring][a], corners[ring + 1][a], corners[ring + 1][b], corners[ring][b]]
                if ring == 0 { cell.removeLast() }          // all spokes start in one point
                for axis in [SIMD2<Float>(1, 0), [-1, 0], [0, 1], [0, -1]] {
                    cell = Self.cut(cell, normal: axis, distance: simd_dot(abs(axis), paneSize) / 2)
                }
                guard cell.count > 2 else { continue }
                if ring == 0 { splinters.append(cell) } else { pieces.append(cell) }
            }
        }
        pieces.removeAll { Self.area($0) < 0.02 }           // crumbs where a crack just touches the rim
        Self.breakMore(&pieces, until: count, wildness, impact, using: &dice)
        if splinterCount > 0 { Self.breakMore(&splinters, until: splinterCount, 0.7, impact, using: &dice) } else { splinters = [] }
    }

    private static func breakMore(_ polygons: inout [Polygon], until count: Int, _ wildness: Float, _ impact: SIMD2<Float>,
                                  using dice: inout SeededGenerator) {
        while polygons.count < count {
            // Usually the largest one, but not always: pieces of the same size would look made by a machine.
            // Close to the hit there is more energy, so the pieces get smaller there.
            var index = 0, highest = -Float.infinity
            for (i, polygon) in polygons.enumerated() {
                let far = simd_distance(polygon.reduce(.zero, +) / Float(polygon.count), impact)
                let score = area(polygon) / (1 + 0.05 * far) * exp(wildness * .random(in: -0.7...0.7, using: &dice))
                if score > highest { (index, highest) = (i, score) }
            }
            let polygon = polygons.remove(at: index)
            let middle = polygon.reduce(.zero, +) / Float(polygon.count)
            var best: (Polygon, Polygon)?
            var bestShape: Float = 0
            for _ in 0..<8 {
                let angle = Float.random(in: 0 ..< 2 * .pi, using: &dice)
                let normal = SIMD2(cos(angle), sin(angle))
                let distance = simd_dot(normal, middle) + Float.random(in: -0.2...0.2, using: &dice) * area(polygon).squareRoot()
                let halves = (cut(polygon, normal: normal, distance: distance), cut(polygon, normal: -normal, distance: -distance))
                let shape = min(roundness(halves.0), roundness(halves.1))
                if shape > bestShape { (best, bestShape) = (halves, shape) }
                if shape > 0.42 { break }                   // long daggers are fine, needles are not
            }
            guard let best else { polygons.append(polygon); return }
            polygons += [best.0, best.1]
        }
    }

    /// Keeps the part with dot(normal, point) <= distance.
    static func cut(_ polygon: Polygon, normal: SIMD2<Float>, distance: Float, smallest: Float = 0.004) -> Polygon {
        var kept: Polygon = []
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            let da = simd_dot(normal, a) - distance, db = simd_dot(normal, b) - distance
            if da <= 0 { kept.append(a) }
            if (da < 0) != (db < 0), da != db { kept.append(a + (b - a) * (da / (da - db))) }
        }
        return cleaned(kept, smallest)
    }

    /// Without corners that lie on top of each other.
    private static func cleaned(_ polygon: Polygon, _ smallest: Float) -> Polygon {
        var result: Polygon = []
        for point in polygon where result.last.map({ simd_distance($0, point) > smallest }) ?? true { result.append(point) }
        if result.count > 1, simd_distance(result[0], result[result.count - 1]) <= smallest { result.removeLast() }
        return result.count > 2 ? result : []
    }

    /// Glass corners are fragile: many lose their tip.
    static func withBrokenCorners(_ polygon: Polygon, using dice: inout SeededGenerator) -> Polygon {
        var result: Polygon = []
        for i in polygon.indices {
            let point = polygon[i], before = polygon[(i + polygon.count - 1) % polygon.count] - point, after = polygon[(i + 1) % polygon.count] - point
            let shortest = min(simd_length(before), simd_length(after)), size = Float.random(in: 0.03...0.13, using: &dice)
            guard Float.random(in: 0...1, using: &dice) < 0.4, shortest > size * 4 else { result.append(point); continue }
            result.append(point + simd_normalize(before) * size * Float.random(in: 0.5...1.3, using: &dice))
            result.append(point + simd_normalize(after) * size * Float.random(in: 0.5...1.3, using: &dice))
        }
        return result
    }

    static func area(_ polygon: Polygon) -> Float {
        polygon.indices.reduce(0) { sum, i in
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            return sum + (a.x * b.y - b.x * a.y) / 2
        }
    }

    static func centerOfMass(_ polygon: Polygon) -> SIMD2<Float> {
        let start = polygon[0]                               // near the numbers, so nothing is lost by rounding
        var sum = SIMD2<Float>.zero, whole: Float = 0
        for i in 1 ..< polygon.count - 1 {
            let a = polygon[i] - start, b = polygon[i + 1] - start
            let part = a.x * b.y - b.x * a.y
            sum += (a + b) / 3 * part
            whole += part
        }
        return whole > 1e-9 ? start + sum / whole : polygon.reduce(.zero, +) / Float(polygon.count)
    }

    /// 1 for a circle, 0.6 for an even triangle, near 0 for a needle.
    private static func roundness(_ polygon: Polygon) -> Float {
        guard polygon.count > 2 else { return 0 }
        let around = polygon.indices.reduce(Float(0)) { $0 + simd_distance(polygon[$1], polygon[($1 + 1) % polygon.count]) }
        return 4 * .pi * area(polygon) / (around * around)
    }
}
