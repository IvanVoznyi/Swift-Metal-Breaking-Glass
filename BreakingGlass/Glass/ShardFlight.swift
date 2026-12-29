import Foundation
import simd

struct Pose {
    var position: SIMD3<Float>
    var rotation: simd_quatf
}

/// Where every piece is. First all are a whole pane that stands still. The hit pushes them apart, and physics decides
/// what happens then. A soft force leads each piece to its place in a slow ring around an empty middle. At the end
/// each piece flies home from the place where it is. Time 0 is the hit.
struct ShardFlight {
    /// The break runs over the pane this fast (lengths per second). There is no pause with visible cracks.
    private static let crackSpeed = 154.0
    private static let crackTime = 0.18
    private static let step = 1.0 / 240
    private static let drag: Float = 1.25                    // the air, per second
    private static let gravity = SIMD3<Float>(0, -1.6, 0)    // weak: the scene floats

    /// The place in the ring and the slow movement there.
    private struct Path {
        var target: SIMD3<Float>
        var turned: simd_quatf
        var axis: SIMD3<Float>
        var spin: Float                     // full turns: radians per second
        var sway: Float                     // or only a slow swing, radians
        var rhythm: Float
        var phase: Float
        var release: Double                 // when the break has crossed the piece
    }

    private struct Push {
        var impulse: SIMD3<Float>
        var point: SIMD3<Float>             // from the middle of the piece
    }

    private(set) var physics: GlassPhysics
    private var paths: [Path] = []
    private var pushes: [Push] = []
    private let mainCount: Int
    private let keepsSplinters: Bool
    private let startTilt: Float
    private let homes: [SIMD3<Float>]
    private let waysHomeOrder: [Float]          // distance from the hit
    private var now = 0.0

    /// After this many seconds every piece has found its place and may be called home.
    static let settled = 9.0

    /// The way home of one piece: from where it is, with the speed and spin it has, to its place in the pane.
    private struct WayHome {
        let start: Pose
        let velocity: SIMD3<Float>
        let spin: SIMD3<Float>
        let home: SIMD3<Float>
        let duration: Float

        func pose(at time: Float) -> Pose {
            // Sideways it arrives a little earlier, so at the end it slides into its gap straight from the front or back.
            let (sideRest, sideDrift) = Self.brake(time, duration * 0.86), (rest, drift) = Self.brake(time, duration)
            let position = home + (start.position - home) * SIMD3(sideRest, sideRest, rest) + velocity * SIMD3(sideDrift, sideDrift, drift)
            // By then it no longer turns.
            let (turnRest, turnDrift) = Self.brake(time, duration * 0.8), angle = simd_length(spin) * turnDrift
            let still = simd_quatf(angle: 0, axis: [0, 0, 1])
            let turning = angle > 1e-6 ? simd_quatf(angle: angle, axis: simd_normalize(spin)) : still
            return Pose(position: position, rotation: simd_normalize(turning * simd_slerp(still, start.rotation, turnRest)))
        }

        /// A curve of degree 5: the part of the way that is left (1 -> 0), and how far the first speed still carries.
        /// It begins with the speed the piece has and ends without speed and without a jerk.
        private static func brake(_ time: Float, _ duration: Float) -> (Float, Float) {
            let s = min(time / duration, 1), cube = s * s * s
            return (1 - cube * (10 - 15 * s + 6 * s * s), duration * (s - cube * (6 - 8 * s + 3 * s * s)))
        }
    }
    private var waysHome: [WayHome] = []
    private var returnAge: Double?

    /// - Parameter mainCount: the pieces after these are splinters.
    init(shards: [Shard], mainCount: Int, keepsSplinters: Bool, impact: SIMD2<Float>, emptyCenter: Float, force: Float,
         using dice: inout SeededGenerator) {
        self.mainCount = mainCount
        self.keepsSplinters = keepsSplinters
        homes = shards.map { SIMD3($0.home, 0) }
        waysHomeOrder = shards.map { simd_distance($0.home, impact) }
        startTilt = .random(in: 0.08...0.18, using: &dice) * (Bool.random(using: &dice) ? 1 : -1)
        physics = GlassPhysics(bodies: shards.indices.map { GlassPhysics.Body(shards[$0], collides: $0 < mainCount) })
        let force = force * .random(in: 0.8...1.15, using: &dice)        // no hit is like the one before
        for index in shards.indices { pushes.append(Self.push(shards[index], isSplinter: index >= mainCount, impact, force, &dice)) }

        var targets = Self.makePlaces(shards, mainCount, hole: 3.3 * emptyCenter, &dice)
        matchPlaces(&targets, shards)
        for (index, shard) in shards.enumerated() {
            let target = targets[index]
            // Most pieces turn a broad face outwards, like a wall that was blown apart.
            let facing = simd_quatf(angle: atan2(target.x, target.z), axis: [0, 1, 0])
            let around = simd_quatf(angle: .random(in: -.pi ... .pi, using: &dice), axis: [0, 0, 1])
            let lean = simd_quatf(angle: .random(in: 0.05...0.95, using: &dice), axis: Self.direction(&dice))
            let tumbles = Float.random(in: 0...1, using: &dice) < 0.35
            paths.append(Path(target: target, turned: simd_normalize(lean * facing * around), axis: Self.direction(&dice),
                              spin: tumbles ? .random(in: 0.12...0.34, using: &dice) : 0,
                              sway: tumbles ? 0 : .random(in: 0.12...0.42, using: &dice),
                              rhythm: .random(in: 0.18...0.45, using: &dice), phase: .random(in: 0 ..< 2 * .pi, using: &dice),
                              release: Double(simd_distance(shard.home, impact) + shard.radius) * 1.3 / Self.crackSpeed))
        }
    }

    // MARK: Places in the ring

    private static func makePlaces(_ shards: [Shard], _ mainCount: Int, hole: Float, _ dice: inout SeededGenerator) -> [SIMD3<Float>] {
        // Openings in the ring: while one passes, only a few pieces cover the middle.
        let firstGap = Float.random(in: 0 ..< 2 * .pi, using: &dice)
        let gaps = [firstGap, firstGap + .random(in: 2.2...3.9, using: &dice)]

        // A few pieces travel on the outside and pass right in front of the camera.
        let medium = (0..<mainCount).filter { (0.8...1.9).contains(shards[$0].radius) }.shuffled(using: &dice)
        let travellers = Set(medium.prefix(5))
        var travellerCount: Float = 0
        let travellerTurn = Float.random(in: 0 ..< 2 * .pi, using: &dice)

        var targets = [SIMD3<Float>](repeating: .zero, count: shards.count)
        var placed: [Int] = []
        // The travellers first, then the large ones: those are the hardest to find a place for.
        let order = shards.indices.sorted {
            (travellers.contains($0) ? 1 : 0, shards[$0].radius) > (travellers.contains($1) ? 1 : 0, shards[$1].radius)
        }
        for index in order {
            let radius = shards[index].radius
            var best = SIMD3<Float>(0, hole + 2, 0), bestScore = -Float.infinity
            if travellers.contains(index) {
                let angle = travellerTurn + (travellerCount + .random(in: -0.25...0.25, using: &dice)) / 5 * 2 * .pi
                travellerCount += 1
                let distance = max(hole + 2.5, .random(in: 8.8...10.4, using: &dice))
                best = [sin(angle) * distance, .random(in: -1.5...1.5, using: &dice), cos(angle) * distance]
            } else {
                for _ in 0..<260 {
                    let angle = Float.random(in: 0 ..< 2 * .pi, using: &dice)
                    let distance = Float.random(in: 0.5...(8.2 + max(0, hole - 3.3)), using: &dice)
                    let point = SIMD3(sin(angle) * distance, .random(in: -5...5, using: &dice), cos(angle) * distance)
                    let middle = simd_length(point * [1, 1.15, 1])
                    guard middle > hole + radius * 0.6, middle < hole + 6 else { continue }
                    let nearGap = gaps.map { abs((angle - $0).remainder(dividingBy: 2 * .pi)) }.min()!
                    let room = placed.map { simd_distance(targets[$0], point) - (shards[$0].radius + radius) }.min() ?? 9
                    // Room for itself first (pieces that cut into each other look wrong), then close to the empty middle,
                    // then away from the openings.
                    let score = min(room, 0.35) * 6 - middle * 0.12 - max(0, 0.42 - nearGap) * 4 + .random(in: 0...0.7, using: &dice)
                    if score > bestScore { (best, bestScore) = (point, score) }
                }
            }
            targets[index] = best
            placed.append(index)
        }
        return targets
    }

    /// Gives every piece the free place that is closest to where its own flight carries it. Otherwise they would have to
    /// turn around in the air.
    private func matchPlaces(_ targets: inout [SIMD3<Float>], _ shards: [Shard]) {
        guard mainCount > 1 else { return }
        var ends = (0..<mainCount).map { SIMD3(shards[$0].home, 0) + pushes[$0].impulse / shards[$0].mass / Self.drag }
        let middle = ends.reduce(.zero, +) / Float(mainCount)
        for i in ends.indices { ends[i] = (ends[i] - SIMD3(0, 0, middle.z)) * SIMD3(1, 1, 1.6) }
        func cost(_ piece: Int, _ place: SIMD3<Float>) -> Float { simd_distance_squared(ends[piece], place) }
        // Two pieces swap places when that is shorter for both together. Only pieces of about the same size:
        // the places were made to fit.
        for _ in 0..<12 {
            var changed = false
            for a in 0..<mainCount {
                for b in 0..<a where abs(shards[a].radius - shards[b].radius) < 0.55 {
                    if cost(a, targets[b]) + cost(b, targets[a]) < cost(a, targets[a]) + cost(b, targets[b]) - 1e-3 {
                        targets.swapAt(a, b)
                        changed = true
                    }
                }
            }
            if !changed { break }
        }
    }

    private static func direction(_ dice: inout SeededGenerator) -> SIMD3<Float> {
        let z = Float.random(in: -1...1, using: &dice), angle = Float.random(in: 0 ..< 2 * .pi, using: &dice)
        let r = (1 - z * z).squareRoot()
        return [r * cos(angle), r * sin(angle), z]
    }

    // MARK: The hit

    /// The hit comes from behind the glass, so the pieces fly towards the camera. Close to it they get a hard push forward,
    /// farther out a weaker one that points more to the side.
    private static func push(_ shard: Shard, isSplinter: Bool, _ impact: SIMD2<Float>, _ force: Float, _ dice: inout SeededGenerator) -> Push {
        if isSplinter {
            // Crushed glass sprays to both sides.
            let forward: Float = Float.random(in: 0...1, using: &dice) < 0.7 ? 1 : -0.7
            let angle = Float.random(in: 0 ..< 2 * .pi, using: &dice), wide = Float.random(in: 2...11, using: &dice)
            let velocity = SIMD3(cos(angle) * wide, sin(angle) * wide, forward * .random(in: 6...17, using: &dice)) * force
            let edge = SIMD3<Float>(.random(in: -1...1, using: &dice), .random(in: -1...1, using: &dice), 0) * (shard.radius * 0.15)
            return Push(impulse: velocity * shard.mass, point: edge)
        }
        let away = shard.home - impact, distance = simd_length(away)
        let outward = distance > 0.01 ? away / distance : SIMD2<Float>.zero
        let near = 1 / (1 + distance * distance / 9)
        let side = (1.5 + 4.2 * near) * Float.random(in: 0.75...1.25, using: &dice)
        // At the rim some pieces are thrown back.
        let forward = 8.5 * near * Float.random(in: 0.6...1.3, using: &dice) + (1 - near) * Float.random(in: -4.5...3.5, using: &dice)
        // Most of the push goes through the middle, a part through the edge that faces the hit. So that edge moves first
        // and the pane opens like a flower.
        let inwards = -shard.radius * Float.random(in: 0.05...0.16, using: &dice)
        let across = shard.radius * Float.random(in: -0.08...0.08, using: &dice)
        let point = SIMD3(outward * inwards + SIMD2(outward.y, -outward.x) * across, 0)
        return Push(impulse: SIMD3(outward * side, forward) * (force * shard.mass), point: point)
    }

    /// How far the break has run at this time. Before the hit it is 0, at the end it is larger than any pane.
    static func crackReach(at time: Double) -> Float {
        if time <= 0 { return 0 }
        return time < crackTime ? Float(time * crackSpeed) : 1000
    }

    // MARK: Time

    /// 0 until the hit, 1 when the group turns at full speed.
    static func calm(at time: Double) -> Float { smooth(Float(time / 3)) }

    /// Brings the simulation to this time.
    mutating func advance(to time: Double, clock: Float) {
        if time - max(now, 0) > 8 {          // a new cut long after the hit: straight to the places
            now = time
            for i in paths.indices {
                physics.bodies[i].isFixed = false
                physics.bodies[i].position = place(i, clock)
                physics.bodies[i].rotation = turning(i, clock)
                physics.bodies[i].matrix = simd_float3x3(physics.bodies[i].rotation)
            }
            return
        }
        now = max(now, min(time, 0) - Self.step)             // nothing moves before the hit
        while now + Self.step <= time {
            now += Self.step
            act(clock)
            physics.step(Float(Self.step))
        }
    }

    /// All forces of one step.
    private mutating func act(_ clock: Float) {
        let dt = Float(Self.step)
        let strength: Float = 0.95                  // of the soft force; 2 * strength brakes without swinging past
        for i in paths.indices {
            var body = physics.bodies[i]
            if body.isFixed {
                guard now >= paths[i].release else { continue }
                body.isFixed = false
                body.push(pushes[i].impulse, at: body.position + pushes[i].point)
                let speed = simd_length(body.spin), most: Float = i < mainCount ? 7 : 22
                if speed > most { body.spin *= most / speed }
            }
            // 0: only the air slows the piece down. 1: the soft force has taken over.
            let x = min(max((Float(now - paths[i].release) - 0.5) / 4.4, 0), 1)
            let lead = i < mainCount || keepsSplinters ? x * x * (3 - 2 * x) : 0
            let drag = i < mainCount ? Self.drag : 0.35
            if lead == 0, now > Self.settled { continue }                         // a splinter far away

            var push = -body.velocity * (drag * (1 - lead) + 2 * strength * lead) + Self.gravity * (1 - lead)
            var twist = -body.spin * (0.75 * (1 - lead) + 2 * strength * lead)
            if lead > 0 {
                push += (place(i, clock) - body.position) * (strength * strength * lead)
                var rest = turning(i, clock) * body.rotation.inverse
                if rest.real < 0 { rest = simd_quatf(vector: -rest.vector) }         // the shorter way round
                twist += rest.imag * (2 * strength * strength * lead)
            }
            body.velocity += push * dt
            body.spin += twist * dt
            physics.bodies[i] = body
        }
    }

    private func place(_ index: Int, _ clock: Float) -> SIMD3<Float> {
        paths[index].target * (1 + 0.03 * sin(clock * 0.23 + paths[index].phase))
    }

    private func turning(_ index: Int, _ clock: Float) -> simd_quatf {
        let path = paths[index]
        let angle = path.spin * clock + path.sway * (sin(clock * path.rhythm + path.phase) - sin(path.phase))
        return simd_quatf(angle: angle, axis: path.axis) * path.turned
    }

    /// Splinters are gone after a while, unless the user wants to keep them. They all come back for the way home.
    func isVisible(_ index: Int) -> Bool { index < mainCount || keepsSplinters || now < 5 || returnAge != nil }

    // MARK: The way home

    /// From here on `flyHome` moves the pieces.
    mutating func beginReturn(duration: Double) {
        returnAge = 0
        let farthest = waysHomeOrder.max() ?? 1
        waysHome = physics.bodies.indices.map { i in
            var body = physics.bodies[i]
            if i >= mainCount, !keepsSplinters {
                // The splinters are far away by now. They come in from above and below the picture.
                let side: Float = i % 3 == 0 ? 1 : -1
                body.position = [homes[i].x + 3 * sin(Float(i) * 2.4), side * (11 + Float(i % 7) * 0.4), 2 * cos(Float(i) * 1.7)]
                (body.velocity, body.spin) = (.zero, .zero)
                physics.bodies[i] = body
            }
            if body.rotation.real < 0 { body.rotation = simd_quatf(vector: -body.rotation.vector) }      // the shorter way round
            // The rim comes first, then the pane closes towards the point of the hit.
            let order = 1 - waysHomeOrder[i] / farthest
            return WayHome(start: Pose(position: body.position, rotation: body.rotation), velocity: body.velocity, spin: body.spin,
                           home: homes[i], duration: Float(duration) * (0.74 + 0.26 * order))
        }
    }

    /// - Parameter age: seconds since `beginReturn`.
    mutating func flyHome(_ age: Double) {
        guard var now = returnAge else { return }
        returnAge = age
        if age - now > 0.5 {                                 // a new cut in the middle of the way
            for i in waysHome.indices {
                let pose = waysHome[i].pose(at: Float(age))
                (physics.bodies[i].position, physics.bodies[i].rotation) = (pose.position, pose.rotation)
                (physics.bodies[i].velocity, physics.bodies[i].spin) = (.zero, .zero)
                physics.bodies[i].matrix = simd_float3x3(pose.rotation)
            }
            return
        }
        while now + Self.step <= age {
            now += Self.step
            pullHome(Float(now))
            physics.step(Float(Self.step))
        }
        returnAge = now
    }

    /// The pieces are still real bodies: a spring holds each one on its way, and they can bump into each other.
    private mutating func pullHome(_ age: Float) {
        let dt = Float(Self.step), strength: Float = 5
        for i in waysHome.indices {
            let way = waysHome[i]
            if age > way.duration * 0.6 { physics.bodies[i].collides = false }       // the last part is exact
            let before = way.pose(at: age - dt), goal = way.pose(at: age)
            var body = physics.bodies[i]
            let velocity = (goal.position - before.position) / dt
            let spin = Self.shortest(goal.rotation * before.rotation.inverse).imag * (2 / dt)
            body.velocity += ((goal.position - body.position) * strength * strength + (velocity - body.velocity) * 2 * strength) * dt
            body.spin += (Self.shortest(goal.rotation * body.rotation.inverse).imag * (2 * strength * strength) + (spin - body.spin) * 2 * strength) * dt
            physics.bodies[i] = body
        }
    }

    private static func shortest(_ q: simd_quatf) -> simd_quatf { q.real < 0 ? simd_quatf(vector: -q.vector) : q }

    private func poseOnTheWayHome(_ index: Int, _ age: Float) -> Pose {
        let way = waysHome[index], body = physics.bodies[index], goal = way.pose(at: age)
        let exact = Self.smooth((age / way.duration - 0.55) / 0.3)
        return Pose(position: simd_mix(body.position, goal.position, SIMD3(repeating: exact)),
                    rotation: simd_slerp(body.rotation, goal.rotation, exact))
    }

    /// How complete the way home is, 0 to 1.
    private var progress: Float {
        guard let returnAge, let longest = waysHome.map(\.duration).max() else { return 0 }
        return Float(returnAge) / longest
    }

    static func smooth(_ x: Float) -> Float {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// - Parameters:
    ///   - clock: like time, but it follows the speed slider. It moves the turning and swaying.
    ///   - turn: of the whole group, in radians.
    ///   - view: how far the user has turned the group by hand.
    func pose(_ index: Int, time: Double, clock: Float, turn: Float, view: simd_quatf) -> Pose {
        let leaning = Self.calm(at: time) * (1 - Self.smooth(progress))
        let tilt = simd_quatf(angle: (startTilt + 0.07 * sin(clock * 0.11)) * leaning, axis: [1, 0, 0])
        let group = view * tilt * simd_quatf(angle: turn, axis: [0, 1, 0])
        let pose = returnAge.map { poseOnTheWayHome(index, Float($0)) }
            ?? Pose(position: physics.bodies[index].position, rotation: physics.bodies[index].rotation)
        return Pose(position: group.act(pose.position), rotation: group * pose.rotation)
    }
}
