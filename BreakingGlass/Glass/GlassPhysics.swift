import simd

/// Rigid bodies: every piece has a mass, resists turning according to its real shape, and bumps into the others.
/// Units: 1 length = 10 cm, seconds. The mass is the volume, because all pieces are the same glass.
struct GlassPhysics {
    struct Body {
        var position: SIMD3<Float>
        var rotation: simd_quatf
        var velocity = SIMD3<Float>.zero
        var spin = SIMD3<Float>.zero            // axis * radians per second
        /// Splinters are too light to push a large piece, so they fly through.
        var collides: Bool
        /// Still a part of the pane.
        var isFixed = true

        let mass: Float
        let radius: Float
        let inverseInertia: simd_float3x3       // in the space of the piece
        let planes: [SIMD4<Float>]
        let probes: [SIMD3<Float>]              // points on the rim that can hit something
        var matrix: simd_float3x3               // the rotation again, faster to use

        init(_ shard: Shard, collides: Bool) {
            position = SIMD3(shard.home, 0)
            rotation = simd_quatf(angle: 0, axis: [0, 0, 1])
            matrix = matrix_identity_float3x3
            mass = shard.mass
            radius = shard.radius
            inverseInertia = shard.inertia.inverse
            planes = shard.planes
            probes = shard.probes
            self.collides = collides
        }

        /// A push at one point. Off the middle it also turns the piece.
        mutating func push(_ impulse: SIMD3<Float>, at point: SIMD3<Float>) {
            velocity += impulse / mass
            spin += turned(simd_cross(point - position, impulse))
        }

        /// Change of spin by an angular impulse.
        func turned(_ angular: SIMD3<Float>) -> SIMD3<Float> {
            matrix * (inverseInertia * (angular * matrix))       // vector * matrix = the inverse rotation
        }

        func velocity(at point: SIMD3<Float>) -> SIMD3<Float> { velocity + simd_cross(spin, point - position) }

        mutating func move(_ step: Float) {
            position += velocity * step
            let angle = simd_length(spin) * step
            guard angle > 1e-7 else { return }
            rotation = simd_normalize(simd_quatf(angle: angle, axis: simd_normalize(spin)) * rotation)
            matrix = simd_float3x3(rotation)
        }
    }

    private static let bounce: Float = 0.28         // glass on glass in the air: a dull clink
    private static let friction: Float = 0.25
    private static let allowedOverlap: Float = 0.025    // neighbours in the pane touch

    var bodies: [Body]
    private(set) var hits = 0

    /// Moves everything and lets the pieces bump into each other.
    mutating func step(_ seconds: Float) {
        for i in bodies.indices where !bodies[i].isFixed { bodies[i].move(seconds) }
        for a in bodies.indices where bodies[a].collides && !bodies[a].isFixed {
            for b in 0..<a where bodies[b].collides && !bodies[b].isFixed {
                let reach = bodies[a].radius + bodies[b].radius
                guard simd_distance_squared(bodies[a].position, bodies[b].position) < reach * reach else { continue }
                collide(a, b)
                collide(b, a)
            }
        }
    }

    /// Looks for the point of `a` that is deepest inside of `b`.
    private mutating func collide(_ a: Int, _ b: Int) {
        var deepest = Self.allowedOverlap, where_ = SIMD3<Float>.zero, side = SIMD3<Float>.zero
        let toB = bodies[b].matrix.transpose
        let turn = toB * bodies[a].matrix, shift = toB * (bodies[a].position - bodies[b].position)
        let reach = bodies[b].radius
        for probe in bodies[a].probes {
            let p = turn * probe + shift
            guard simd_length_squared(p) < reach * reach else { continue }
            // Inside means behind all planes. The nearest one is the way out.
            var out = -Float.infinity, normal = SIMD3<Float>.zero
            for plane in bodies[b].planes {
                let distance = simd_dot(simd_make_float3(plane), p) - plane.w
                if distance > out { (out, normal) = (distance, simd_make_float3(plane)) }
                if out > -deepest { break }
            }
            if -out > deepest { (deepest, where_, side) = (-out, p, normal) }
        }
        guard deepest > Self.allowedOverlap else { return }
        hits += 1

        let normal = bodies[b].matrix * side                                 // points from b to a
        let point = bodies[b].matrix * where_ + bodies[b].position
        // Apart again, the lighter one moves more.
        let share = bodies[b].mass / (bodies[a].mass + bodies[b].mass), gap = min((deepest - Self.allowedOverlap) * 0.25, 0.02)
        bodies[a].position += normal * gap * share
        bodies[b].position -= normal * gap * (1 - share)

        let relative = bodies[a].velocity(at: point) - bodies[b].velocity(at: point)
        let closing = simd_dot(relative, normal)
        guard closing < 0 else { return }
        let push = -(1 + Self.bounce) * closing / resistance(a, b, point, normal)
        var impulse = normal * push
        let sliding = relative - normal * closing, speed = simd_length(sliding)
        if speed > 1e-4 {
            let along = sliding / speed
            impulse -= along * min(speed / resistance(a, b, point, along), Self.friction * push)
        }
        bodies[a].push(impulse, at: point)
        bodies[b].push(-impulse, at: point)
    }

    /// How much impulse the two need at this point for a change of speed of 1.
    private func resistance(_ a: Int, _ b: Int, _ point: SIMD3<Float>, _ direction: SIMD3<Float>) -> Float {
        func one(_ body: Body) -> Float {
            let arm = point - body.position
            return 1 / body.mass + simd_dot(direction, simd_cross(body.turned(simd_cross(arm, direction)), arm))
        }
        return one(bodies[a]) + one(bodies[b])
    }
}
