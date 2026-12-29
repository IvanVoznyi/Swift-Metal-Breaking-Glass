import simd

/// One solid piece of glass, described by the planes of its flat sides. The shader follows light inside the glass
/// with the same planes, so what you see through it always fits its shape.
///
/// Order of the planes: front, back, then three for every edge of the outline: side, front bevel, back bevel.
struct Shard {
    /// xyz points out of the glass, w is the distance from the middle.
    let planes: [SIMD4<Float>]
    let vertices: [GlassVertex]
    /// All corners, for the outline on the screen.
    let corners: [SIMD3<Float>]
    /// The middle of the piece while the pane is still whole.
    let home: SIMD2<Float>
    let radius: Float
    /// The middle of the thickness at every corner and halfway between: what touches others first.
    let probes: [SIMD3<Float>]
    let mass: Float
    /// Resistance against turning, from the real outline.
    let inertia: simd_float3x3

    init(outline: CrackPattern.Polygon, thickness: Float, using dice: inout SeededGenerator) {
        let home = CrackPattern.centerOfMass(outline)
        let points = outline.map { $0 - home }
        let radius = points.map(simd_length).max()!
        let half = min(thickness / 2, radius * 0.3)

        // Both faces lean a little, so each piece is a weak prism and moves the text its own way.
        let lean = 0.55 * half / radius
        func face(_ z: Float) -> SIMD4<Float> {
            let angle = Float.random(in: 0 ..< 2 * .pi, using: &dice), amount = lean * .random(in: 0.3...1, using: &dice)
            let normal = simd_normalize(SIMD3(cos(angle) * amount, sin(angle) * amount, z))
            return SIMD4(normal, half * abs(normal.z))
        }
        let front = face(1), back = face(-1)
        var planes = [front, back]

        // The outline as triangles around the middle: that gives the mass and how it is spread.
        var area: Float = 0, xx: Float = 0, yy: Float = 0, xy: Float = 0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let part = (a.x * b.y - b.x * a.y) / 2
            area += part
            xx += part * (a.x * a.x + a.x * b.x + b.x * b.x) / 6
            yy += part * (a.y * a.y + a.y * b.y + b.y * b.y) / 6
            xy += part * (2 * a.x * a.y + a.x * b.y + b.x * a.y + 2 * b.x * b.y) / 12
        }
        let thick = 2 * half, flat = area * thick * thick * thick / 12
        mass = area * thick
        inertia = simd_float3x3(columns: ([yy * thick + flat, -xy * thick, 0], [-xy * thick, xx * thick + flat, 0], [0, 0, (xx + yy) * thick]))
        probes = points.indices.flatMap { i -> [SIMD3<Float>] in
            let a = points[i], b = points[(i + 1) % points.count]
            return [SIMD3(a * 0.98, 0), SIMD3((a + b) * 0.49, 0)]
        }

        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let along = simd_normalize(b - a)
            let outward = SIMD2(along.y, -along.x)
            let normal = simd_normalize(SIMD3(outward, .random(in: -0.22...0.22, using: &dice)))      // a break is never quite square
            let side = SIMD4(normal, simd_dot(normal, SIMD3(a, 0)) - 0.008)
            planes.append(side)
            // The sum of two planes runs through the line where they meet. Moved inwards, it cuts that edge off.
            for face in [front, back] {
                let sum = side + face, length = simd_length(simd_make_float3(sum))
                planes.append(SIMD4(simd_make_float3(sum) / length, sum.w / length - half * .random(in: 0.05...0.16, using: &dice)))
            }
        }

        var vertices: [GlassVertex] = [], corners: [SIMD3<Float>] = []
        for (index, plane) in planes.enumerated() {
            let polygon = Self.side(of: planes, at: index, plane)
            guard polygon.count > 2 else { continue }
            corners += polygon
            for i in 1 ..< polygon.count - 1 {
                vertices += [polygon[0], polygon[i], polygon[i + 1]].map { GlassVertex(position: $0, plane: UInt32(index)) }
            }
        }
        self.planes = planes
        self.vertices = vertices
        self.corners = corners
        self.home = home
        self.radius = radius
    }

    /// Starts with a huge square on the plane and cuts it with all the others. What is left is the visible side.
    private static func side(of planes: [SIMD4<Float>], at index: Int, _ plane: SIMD4<Float>) -> [SIMD3<Float>] {
        let normal = simd_make_float3(plane)
        let helper: SIMD3<Float> = abs(normal.x) < 0.7 ? [1, 0, 0] : [0, 1, 0]
        let u = simd_normalize(simd_cross(helper, normal)), v = simd_cross(normal, u)
        let middle = normal * plane.w
        var polygon = [middle + (-u - v) * 60, middle + (u - v) * 60, middle + (u + v) * 60, middle + (v - u) * 60]
        for (other, cutter) in planes.enumerated() where other != index {
            var kept: [SIMD3<Float>] = []
            for i in polygon.indices {
                let a = polygon[i], b = polygon[(i + 1) % polygon.count]
                let da = simd_dot(simd_make_float3(cutter), a) - cutter.w, db = simd_dot(simd_make_float3(cutter), b) - cutter.w
                if da <= 0 { kept.append(a) }
                if (da < 0) != (db < 0), da != db { kept.append(a + (b - a) * (da / (da - db))) }
            }
            polygon = kept
            if polygon.count < 3 { return [] }
        }
        return polygon
    }
}
