import MetalKit

@MainActor
final class GlassRenderer: NSObject, MTKViewDelegate {
    enum SetupError: Error { case commandQueue, shaderLibrary, texture }

    nonisolated static let outputPixelFormat = MTLPixelFormat.bgra8Unorm_srgb
    nonisolated static let outputPixelFormatHDR = MTLPixelFormat.rgba16Float
    nonisolated private static let lightFormat = MTLPixelFormat.rg11b10Float
    nonisolated private static let textFormat = MTLPixelFormat.rgba8Unorm

    private static let eyeDistance: Float = 14
    #if os(macOS)
    private static let layerLimit = 12
    private static let pixelLimit = 4_100_000.0
    #else
    private static let layerLimit = 9
    private static let pixelLimit = 2_200_000.0
    #endif

    var configuration: GlassConfiguration {
        didSet {
            if configuration.theme != oldValue.theme { needsStudio = true }
            if configuration.text != oldValue.text { textMask = nil }
            if configuration.seed != oldValue.seed { replay() }
            let cut = { (c: GlassConfiguration) in [c.pieces.rounded(), c.thickness, c.emptyCenter, c.showsSplinters ? 1 : 0] }
            if cut(configuration) != cut(oldValue) { needsPane = true }
        }
    }
    var hand = HandControl()

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let studioPipeline, wallPipeline, glassPipeline: MTLRenderPipelineState
    private let lensPipeline, shrinkPipeline, growPipeline, developPipeline: MTLRenderPipelineState
    private let dustPipeline: MTLRenderPipelineState
    private let shadePipeline, airPipeline, airBlurPipeline, airFrontPipeline: MTLRenderPipelineState
    private let smoothPipeline, smoothPipelineHDR: MTLRenderPipelineState

    private var shards: [Shard] = []
    private var flight: ShardFlight?
    private var impact = SIMD2<Float>.zero
    private var mainCount = 0                 // the shards after these are splinters
    private var paneSize = SIMD2<Float>.one
    private var vertexBuffer: MTLBuffer?
    private var planeBuffer: MTLBuffer?
    private var firstVertices: [Int] = [], firstPlanes: [Int] = []
    /// Width of the view divided by its height, and the zoom: for this view the pane was cut.
    private var paneView = SIMD2<Float>(1.6, 1)
    private var lastView = SIMD2<Float>.zero
    private var needsPane = true

    private let studio: MTLTexture
    private var needsStudio = true
    private var textMask: TextMask?
    private let noText: MTLTexture
    private let shadows: MTLTexture           // of the glass in the air, a stack of pictures along the light
    private var targets: Targets?

    private var time = 0.0                    // seconds since the hit; below 0 the pane is whole
    private var turn: Float = 0               // of the group, radians
    private var comeback: Comeback?
    private var isResting = false             // whole for good, until the user breaks it
    private var nextSeed: UInt64
    private var lastHit: SIMD2<Float>?        // of the pane before this one, as a part of its size
    private var clock: Float = 0              // follows the speed slider
    private var textStrength: Float = 0
    private var lastFrame: CFTimeInterval?

    /// All pictures between the scene and the screen.
    private struct Targets {
        let size: SIMD2<Int>
        let scene, behind, texts, lens, developed: MTLTexture
        let glow: [MTLTexture]
        let rawAir, air: [MTLTexture]         // light behind the group and in front of it
    }

    init(device: MTLDevice, library: MTLLibrary? = nil, configuration: GlassConfiguration) throws {
        guard let queue = device.makeCommandQueue() else { throw SetupError.commandQueue }
        guard let library = library ?? device.makeDefaultLibrary() else { throw SetupError.shaderLibrary }
        self.device = device
        self.queue = queue
        self.configuration = configuration
        nextSeed = configuration.seed
        time = -Double(configuration.wait)

        func pipeline(_ fragment: String, vertex: String = "screenVertex", _ formats: [MTLPixelFormat], adds: Bool = false,
                      multiplies: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = fragment
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            for (index, format) in formats.enumerated() { d.colorAttachments[index].pixelFormat = format }
            if adds {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].sourceRGBBlendFactor = .one
                d.colorAttachments[0].destinationRGBBlendFactor = .one
            }
            if multiplies {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].sourceRGBBlendFactor = .zero
                d.colorAttachments[0].destinationRGBBlendFactor = .sourceColor
                d.inputPrimitiveTopology = .triangle             // needed to choose the slice
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        studioPipeline = try pipeline("studioFragment", [.rgba16Float])
        wallPipeline = try pipeline("wallFragment", [Self.lightFormat, Self.textFormat])
        glassPipeline = try pipeline("glassFragment", vertex: "glassVertex", [Self.lightFormat, Self.textFormat])
        lensPipeline = try pipeline("lensFragment", [Self.lightFormat])
        dustPipeline = try pipeline("dustFragment", vertex: "dustVertex", [Self.lightFormat], adds: true)
        shadePipeline = try pipeline("shadeFragment", vertex: "shadeVertex", [Self.lightFormat], multiplies: true)
        airPipeline = try pipeline("airFragment", [.rgba16Float, Self.lightFormat])
        airBlurPipeline = try pipeline("airBlurFragment", [.rgba16Float, Self.lightFormat])
        airFrontPipeline = try pipeline("airFrontFragment", [Self.lightFormat], adds: true)
        shrinkPipeline = try pipeline("shrinkFragment", [Self.lightFormat])
        growPipeline = try pipeline("growFragment", [Self.lightFormat], adds: true)
        developPipeline = try pipeline("developFragment", [.rgba16Float])
        smoothPipeline = try pipeline("smoothFragment", [Self.outputPixelFormat])
        smoothPipelineHDR = try pipeline("smoothFragment", [Self.outputPixelFormatHDR])

        studio = try Self.texture(device, .rgba16Float, 2048, 1024, mipmapped: true)
        let stack = MTLTextureDescriptor()
        stack.textureType = .type3D
        stack.pixelFormat = Self.lightFormat
        (stack.width, stack.height, stack.depth) = (512, 512, 32)
        stack.usage = [.renderTarget, .shaderRead]
        stack.storageMode = .private
        guard let shadows = device.makeTexture(descriptor: stack) else { throw SetupError.texture }
        self.shadows = shadows
        let empty = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        guard let noText = device.makeTexture(descriptor: empty) else { throw SetupError.texture }
        noText.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8(0)], bytesPerRow: 1)
        self.noText = noText
        super.init()
    }

    private static func texture(_ device: MTLDevice, _ format: MTLPixelFormat, _ width: Int, _ height: Int, mipmapped: Bool = false) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(width, 1), height: max(height, 1), mipmapped: mipmapped)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d) else { throw SetupError.texture }
        return texture
    }

    // MARK: Glass

    /// The user wants a new break.
    private func replay() {
        nextSeed = configuration.seed
        startWhole()
    }

    private func cutPane() {
        needsPane = false
        var dice = SeededGenerator(seed: nextSeed)
        // The glass is the whole view. Its rim lies just outside, so only the cracks are visible.
        let tall = 2 * Self.eyeDistance * Self.tanHalfHeight(paneView.x) / paneView.y
        let size = SIMD2(tall * paneView.x, tall) * 1.01
        let pattern = CrackPattern(paneSize: size, count: Int(configuration.pieces.rounded()),
                                   splinterCount: 46, lastHit: lastHit, using: &dice)
        let thickness = configuration.thickness / 10                 // 1 unit is 10 cm
        var shapeDice = SeededGenerator(seed: nextSeed &+ 1), flightDice = SeededGenerator(seed: nextSeed &+ 2)
        let pieces = pattern.pieces.map { CrackPattern.withBrokenCorners($0, using: &shapeDice) }
        shards = (pieces + pattern.splinters).map { Shard(outline: $0, thickness: thickness, using: &shapeDice) }
        impact = pattern.impact
        (mainCount, paneSize) = (pattern.pieces.count, size)
        flight = ShardFlight(shards: shards, mainCount: pattern.pieces.count, keepsSplinters: configuration.showsSplinters,
                             impact: pattern.impact, emptyCenter: configuration.emptyCenter, force: configuration.force, using: &flightDice)

        if time > 0 { flight?.advance(to: time, clock: clock) }      // cut again while the pieces are in the air
        if let comeback {
            flight?.beginReturn(duration: comeback.duration)
            flight?.flyHome(comeback.age)
        }

        var vertices: [GlassVertex] = [], planes: [SIMD4<Float>] = []
        (firstVertices, firstPlanes) = ([], [])
        for shard in shards {
            firstVertices.append(vertices.count)
            firstPlanes.append(planes.count)
            vertices += shard.vertices
            planes += shard.planes
        }
        vertexBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<GlassVertex>.stride)
        planeBuffer = device.makeBuffer(bytes: planes, length: planes.count * MemoryLayout<SIMD4<Float>>.stride)
    }

    // MARK: Time

    /// Radians per second at normal speed: one turn takes 21 seconds.
    private static let turnSpeed: Float = 0.3
    /// How long the pieces need to melt together when they are home.
    private static let healTime = 0.9

    /// The pieces on their way home.
    private struct Comeback {
        var age = 0.0
        let duration: Double
        let firstTurn: Float
        let lastTurn: Float
        let speed: Float

        /// The group brakes and stops exactly after a full turn (a cubic Hermite curve).
        var turn: Float {
            let u = Float(min(age / duration, 1)), rest = 1 - u
            return firstTurn * (1 + 2 * u) * rest * rest + speed * Float(duration) * u * rest * rest + lastTurn * u * u * (3 - 2 * u)
        }
    }

    func advance(by seconds: Double) {
        textStrength += ((configuration.showsText ? 1 : 0) - textStrength) * Float(1 - exp(-seconds * 6))
        hand.advance(by: seconds)

        if time < 0 {                                    // whole: only the text is there
            hand.straighten()
            hand.influence = 0
            if isResting { return }
        } else if comeback == nil, hand.influence < 1 {
            hand.influence = 1
        }
        time += seconds
        clock += Float(seconds) * configuration.speed * ShardFlight.calm(at: time)

        if comeback != nil {
            comeback!.age += seconds
            let progress = comeback!.age / comeback!.duration
            turn = comeback!.turn
            hand.influence = min(0.9999, 1 - ShardFlight.smooth(Float(progress)))
            flight?.flyHome(comeback!.age)
            if comeback!.age > comeback!.duration + Self.healTime { beWhole() }
        } else {
            turn += Float(seconds) * configuration.speed * Self.turnSpeed * ShardFlight.calm(at: time)
            flight?.advance(to: time, clock: clock)
            if configuration.gluesBack { returnIfDue() }
        }
    }

    /// After the chosen number of rotations the pieces fly home, early enough to be there when the last turn is complete.
    private func returnIfDue() {
        guard time > ShardFlight.settled else { return }
        let speed = configuration.speed * Self.turnSpeed, duration = Double(configuration.returnTime)
        let full = 2 * Float.pi, braking = speed * Float(duration) / 2
        let rounds = max(configuration.rotations.rounded(), ((turn + braking) / full).rounded(.down))
        let left = rounds * full - turn
        guard speed > 0, left <= braking, left > braking * 0.7 else { return }
        comeback = Comeback(duration: duration, firstTurn: turn, lastTurn: rounds * full, speed: speed)
        hand.settle()
        flight?.beginReturn(duration: duration)
    }

    /// The glass is one piece again. New cracks for the next time.
    private func beWhole() {
        nextSeed = nextSeed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        startWhole()
        isResting = !configuration.repeats
    }

    private func startWhole() {
        if !shards.isEmpty { lastHit = impact / paneSize }
        time = -Double(configuration.wait)
        (clock, turn, comeback, isResting) = (0, 0, nil, false)
        needsPane = true
    }

    /// 1 while the pieces are glass, 0 when they have melted together.
    private func healing(from start: Double, to end: Double) -> Float {
        guard let comeback else { return 1 }
        return 1 - ShardFlight.smooth(Float((comeback.age - comeback.duration - start) / (end - start)))
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard view.isSeen else { return lastFrame = nil }        // nobody should miss the break
        let now = CACurrentMediaTime()
        advance(by: min(now - (lastFrame ?? now), 0.1))
        lastFrame = now
        view.setHDR(view.possibleHeadroom > 1)
        guard let drawable = view.currentDrawable, let commands = queue.makeCommandBuffer() else { return }
        render(to: drawable.texture, headroom: view.headroom, commands)
        commands.present(drawable)
        commands.commit()
    }

    func makeCommandBuffer() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    func render(to output: MTLTexture, headroom: Float, _ commands: MTLCommandBuffer) {
        // A small window is drawn larger and shrunk at the end: that smooths thin edges. A very large screen gets the opposite.
        let scale = min(1.6, (Self.pixelLimit / Double(output.width * output.height)).squareRoot())
        let size = SIMD2(Int(Double(output.width) * scale), Int(Double(output.height) * scale))
        if targets?.size != size {
            targets = try? makeTargets(size)
            textMask = nil
        }
        guard let targets else { return }
        // A window with another shape gets a new pane, but not while the pieces are in the air. Only a turned phone cannot wait.
        // While the size is still changing, the cut waits too.
        let view = SIMD2(Float(size.x) / Float(size.y), hand.zoom)
        let isSteady = view == lastView || lastView == .zero, isTurned = (view.x < 1) != (paneView.x < 1)
        if view != paneView, isSteady, time < 0 || isTurned { (paneView, needsPane) = (view, true) }
        lastView = view
        if needsPane { cutPane() }
        if textMask == nil { textMask = TextMask(configuration.text, screen: size, device: device) }

        var colors = configuration.theme.studio
        if needsStudio {
            needsStudio = false
            draw(studioPipeline, to: [studio], commands) { $0.setFragmentBytes(&colors, length: MemoryLayout<StudioColors>.stride, index: 0) }
            // Smaller and smaller copies: frosted glass reads the room from them.
            if let blit = commands.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: studio)
                blit.endEncoding()
            }
        }

        var frame = makeFrame(size)
        let placed = time > 0 ? placeShards(frame) : nil
        let hasBeams = placed != nil && frame.air * frame.beams > 0
        if let placed { drawShadows(placed.buffer, placed.uniforms, &frame, commands) }        // the dust needs them too
        if hasBeams { drawAir(targets, &frame, &colors, commands) }
        draw(wallPipeline, to: [targets.scene, targets.texts], commands) {
            $0.setFragmentBytes(&colors, length: MemoryLayout<StudioColors>.stride, index: 0)
            $0.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            $0.setFragmentTexture(textMask?.texture ?? noText, index: 0)
            $0.setFragmentTexture(hasBeams ? targets.air[0] : noText, index: 1)
        }
        copy(targets, [MTLRegionMake2D(0, 0, size.x, size.y)], commands)
        if let placed { drawGlass(placed, targets, &frame, colors, commands) }
        if hasBeams { draw(airFrontPipeline, to: [targets.scene], keeps: true, commands) { $0.setFragmentTexture(targets.air[1], index: 0) } }
        finish(targets, output, headroom, frame, colors, commands)
    }

    /// A narrow screen gets a wider view, or it would show only a slice of the group.
    private static func tanHalfHeight(_ aspect: Float) -> Float { 0.36 + 0.14 * min(max((1.3 - aspect) / 0.8, 0), 1) }

    private func makeFrame(_ size: SIMD2<Int>) -> FrameUniforms {
        let aspect = Float(size.x) / Float(size.y)
        let tall = Self.tanHalfHeight(aspect) / hand.zoom
        let near: Float = 0.2, far: Float = 60
        var move = matrix_identity_float4x4
        move.columns.3 = [0, 0, -Self.eyeDistance, 1]
        let projection = simd_float4x4(columns: (
            [1 / (tall * aspect), 0, 0, 0], [0, 1 / tall, 0, 0],
            [0, 0, far / (near - far), -1], [0, 0, near * far / (near - far), 0]))

        var frame = FrameUniforms()
        frame.viewProjection = projection * move
        frame.eye = [0, 0, Self.eyeDistance]
        frame.absorption = configuration.theme.absorption
        frame.viewportSize = SIMD2(Float(size.x), Float(size.y))
        frame.tanHalfFov = [tall * aspect, tall]
        frame.textHalfSize = (textMask?.halfSize ?? [1, 1]) * hand.zoom      // the text belongs to the group and grows with it
        frame.refractiveIndex = 1 + 0.52 * configuration.refraction
        frame.dispersion = 0.0062 * configuration.rainbow * configuration.refraction
        frame.textStrength = textStrength
        frame.impact = impact
        frame.crackReach = ShardFlight.crackReach(at: time)
        // First the letters slide into line, then the edges fade.
        frame.bend = healing(from: -0.9, to: 0.1)
        frame.glassiness = healing(from: -0.5, to: Self.healTime)
        frame.air = ShardFlight.smooth(Float(time / 0.8)) * healing(from: -1.5, to: Self.healTime * 0.9)
        frame.dust = configuration.dust
        frame.reflections = configuration.reflections
        // The lamp goes around the group against its turn.
        let angle = 0.6 - clock * 0.42
        frame.lamp = simd_normalize([sin(angle), 0.30, cos(angle)])
        // The closed pane is one large mirror: a lamp in it would be a white flash over half of the picture.
        let way = comeback?.duration ?? 0
        frame.lampStrength = configuration.light * healing(from: -way * 0.6, to: -way * 0.25)
        // The other lamp stands above and a little behind the group. It moves only a little.
        frame.sun = simd_normalize([-0.42 + 0.08 * sin(clock * 0.11), 1, -0.62 + 0.06 * sin(clock * 0.17 + 1)])
        frame.sunRight = simd_normalize(simd_cross([0, 0, 1], frame.sun)) * -1
        frame.sunUp = simd_cross(frame.sun, frame.sunRight)
        frame.beams = configuration.beams * healing(from: -way * 0.6, to: -way * 0.25)
        frame.wear = configuration.wear
        frame.rough = configuration.rough
        frame.paneHalfSize = paneSize / 2
        frame.sinceHit = Float(max(time, 0))
        frame.clock = clock
        return frame
    }

    /// Where every piece is in this frame, for the graphics chip and for the plan of the layers.
    private func placeShards(_ frame: FrameUniforms) -> (buffer: MTLBuffer, uniforms: [ShardUniforms], items: [LayerPlan.Item])? {
        guard let flight, !shards.isEmpty else { return nil }
        var uniforms: [ShardUniforms] = [], items: [LayerPlan.Item] = []
        for (index, shard) in shards.enumerated() {
            let pose = flight.pose(index, time: time, clock: clock, turn: turn, view: hand.rotation)
            let rotation = simd_float3x3(pose.rotation)
            uniforms.append(ShardUniforms(rotation: rotation, position: pose.position, firstPlane: UInt32(firstPlanes[index]),
                                          planeCount: UInt32(shard.planes.count), seed: Float(index % 97) / 97,
                                          home: shard.home, neighbours: .zero, nearness: .zero))
            guard flight.isVisible(index) else { continue }
            let depth = Self.eyeDistance - pose.position.z
            guard depth > 0.4 else { continue }
            var nearest = depth, farthest = depth
            let points = shard.corners.map { corner -> SIMD2<Float> in
                let p = rotation * corner + pose.position
                nearest = min(nearest, Self.eyeDistance - p.z)
                farthest = max(farthest, Self.eyeDistance - p.z)
                return SIMD2(p.x, p.y) / (max(Self.eyeDistance - p.z, 0.2) * frame.tanHalfFov)
            }
            // Where the line of sight through (x, y) meets the middle plane of the piece.
            let normal = rotation.columns.2, away = simd_dot(normal, pose.position - frame.eye)
            let slope = SIMD3(normal.x * frame.tanHalfFov.x, normal.y * frame.tanHalfFov.y, -normal.z) / (abs(away) > 1e-4 ? away : 1e-4)
            if let item = LayerPlan.Item(index: index, depth: depth, depthRange: nearest...farthest, slope: slope, points: points) { items.append(item) }
        }
        findNeighbours(&uniforms)
        guard let buffer = device.makeBuffer(bytes: uniforms, length: uniforms.count * MemoryLayout<ShardUniforms>.stride) else { return nil }
        return (buffer, uniforms, items)
    }

    /// The shadow map of the air: the pieces as the lamp sees them, once for every slice behind them.
    private func drawShadows(_ shardBuffer: MTLBuffer, _ shardUniforms: [ShardUniforms], _ frame: inout FrameUniforms, _ commands: MTLCommandBuffer) {
        guard let flight, let vertexBuffer, let planeBuffer else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = shadows
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        pass.renderTargetArrayLength = shadows.depth
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var slices = UInt32(shadows.depth)
        encoder.setRenderPipelineState(shadePipeline)
        encoder.setCullMode(.back)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(shardBuffer, offset: 0, index: 1)
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        encoder.setVertexBytes(&slices, length: 4, index: 3)
        encoder.setFragmentBuffer(shardBuffer, offset: 0, index: 1)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&slices, length: 4, index: 3)
        encoder.setFragmentBuffer(planeBuffer, offset: 0, index: 4)
        for index in shards.indices where flight.isVisible(index) {
            // No slice above the piece can have its shadow.
            let top = 0.5 - (simd_dot(shardUniforms[index].position, frame.sun) + shards[index].radius) / (2 * AIR_REACH)
            let first = min(max(Int(top * Float(slices)) - 1, 0), Int(slices))
            guard first < Int(slices) else { continue }
            let offset = index * MemoryLayout<ShardUniforms>.stride
            encoder.setVertexBufferOffset(offset, index: 1)
            encoder.setFragmentBufferOffset(offset, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: firstVertices[index], vertexCount: shards[index].vertices.count,
                                   instanceCount: Int(slices) - first, baseInstance: first)
        }
        encoder.endEncoding()
    }

    /// The light in the air, behind the group and in front of it.
    private func drawAir(_ targets: Targets, _ frame: inout FrameUniforms, _ colors: inout StudioColors, _ commands: MTLCommandBuffer) {
        draw(airPipeline, to: targets.rawAir, commands) {
            $0.setFragmentBytes(&colors, length: MemoryLayout<StudioColors>.stride, index: 0)
            $0.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            $0.setFragmentTexture(shadows, index: 0)
        }
        draw(airBlurPipeline, to: targets.air, commands) { $0.setFragmentTextures(targets.rawAir, range: 0..<2) }
    }

    private func drawGlass(_ placed: (buffer: MTLBuffer, uniforms: [ShardUniforms], items: [LayerPlan.Item]), _ targets: Targets, _ frame: inout FrameUniforms,
                           _ colors: StudioColors, _ commands: MTLCommandBuffer) {
        guard let vertexBuffer, let planeBuffer else { return }
        let shardBuffer = placed.buffer
        var colors = colors

        let layers = LayerPlan(placed.items, limit: Self.layerLimit).layers
        for (number, layer) in layers.enumerated() {
            draw(glassPipeline, to: [targets.scene, targets.texts], keeps: true, commands) { encoder in
                encoder.setCullMode(.back)
                encoder.setFrontFacing(.counterClockwise)
                encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
                encoder.setVertexBuffer(shardBuffer, offset: 0, index: 1)
                encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
                encoder.setFragmentBuffer(shardBuffer, offset: 0, index: 1)
                encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
                encoder.setFragmentBuffer(planeBuffer, offset: 0, index: 3)
                encoder.setFragmentBuffer(shardBuffer, offset: 0, index: 4)
                encoder.setFragmentBytes(&colors, length: MemoryLayout<StudioColors>.stride, index: 5)
                encoder.setFragmentTexture(targets.behind, index: 0)
                encoder.setFragmentTexture(studio, index: 1)
                encoder.setFragmentTexture(textMask?.texture ?? noText, index: 2)
                for item in layer {
                    let offset = item.index * MemoryLayout<ShardUniforms>.stride
                    encoder.setVertexBufferOffset(offset, index: 1)
                    encoder.setFragmentBufferOffset(offset, index: 1)
                    encoder.drawPrimitives(type: .triangle, vertexStart: firstVertices[item.index], vertexCount: shards[item.index].vertices.count)
                }
            }
            // The next layer looks through its glass at this one. Only the changed parts are copied.
            if number < layers.count - 1 { copy(targets, layer.map { region($0, targets.size) }, commands) }
        }
    }

    /// The four nearest large pieces of every piece. The fifth decides how strong they are, so no reflection
    /// appears from one frame to the next when the list changes.
    private func findNeighbours(_ uniforms: inout [ShardUniforms]) {
        for i in uniforms.indices {
            var best = [(gap: Float, index: Int)](repeating: (.infinity, 0), count: 5)
            for k in 0..<mainCount where k != i {
                let gap = simd_distance(uniforms[i].position, uniforms[k].position)
                guard gap < best[4].gap else { continue }
                var place = 4
                while place > 0, best[place - 1].gap > gap { best[place] = best[place - 1]; place -= 1 }
                best[place] = (gap, k)
            }
            guard best[4].gap.isFinite else { continue }
            for k in 0..<4 {
                uniforms[i].neighbours[k] = UInt32(best[k].index)
                uniforms[i].nearness[k] = min((1 - best[k].gap / best[4].gap) * 6, 1)
            }
        }
    }

    private func region(_ item: LayerPlan.Item, _ size: SIMD2<Int>) -> MTLRegion {
        let full = SIMD2<Float>(size)
        let low = simd_clamp((SIMD2(item.low.x, -item.high.y) * 0.5 + 0.5) * full - 2, .zero, full)
        let high = simd_clamp((SIMD2(item.high.x, -item.low.y) * 0.5 + 0.5) * full + 2, .zero, full)
        return MTLRegionMake2D(Int(low.x), Int(low.y), Int(high.x) - Int(low.x), Int(high.y) - Int(low.y))
    }

    private func copy(_ targets: Targets, _ regions: [MTLRegion], _ commands: MTLCommandBuffer) {
        guard let blit = commands.makeBlitCommandEncoder() else { return }
        for region in regions where region.size.width > 0 && region.size.height > 0 {
            blit.copy(from: targets.scene, sourceSlice: 0, sourceLevel: 0, sourceOrigin: region.origin, sourceSize: region.size,
                      to: targets.behind, destinationSlice: 0, destinationLevel: 0, destinationOrigin: region.origin)
        }
        blit.endEncoding()
    }

    // MARK: Lens and screen

    private func makeTargets(_ size: SIMD2<Int>) throws -> Targets {
        func full(_ format: MTLPixelFormat) throws -> MTLTexture { try Self.texture(device, format, size.x, size.y) }
        func small() throws -> [MTLTexture] { try [.rgba16Float, Self.lightFormat].map { try Self.texture(device, $0, size.x / 3, size.y / 3) } }
        let levels = min(7, max(1, Int(log2(Double(min(size.x, size.y)))) - 3))
        return try Targets(size: size, scene: full(Self.lightFormat), behind: full(Self.lightFormat), texts: full(Self.textFormat),
                           lens: full(Self.lightFormat), developed: full(.rgba16Float),
                           glow: (1...levels).map { try Self.texture(device, Self.lightFormat, size.x >> $0, size.y >> $0) },
                           rawAir: small(), air: small())
    }

    private func finish(_ targets: Targets, _ output: MTLTexture, _ headroom: Float, _ frame: FrameUniforms,
                        _ colors: StudioColors, _ commands: MTLCommandBuffer) {
        var lens = LensUniforms()
        lens.textColor = configuration.theme.textColor * 1.35
        lens.blur = configuration.blur * Float(min(targets.size.x, targets.size.y)) * 0.0065
        lens.focus = Self.eyeDistance - 3
        lens.glow = configuration.glow * 0.055
        lens.headroom = headroom

        func step(_ pipeline: MTLRenderPipelineState, _ sources: [MTLTexture], to target: MTLTexture, adds: Bool = false) {
            lens.texelSize = [1 / Float(sources[0].width), 1 / Float(sources[0].height)]
            draw(pipeline, to: [target], keeps: adds, commands) {
                $0.setFragmentBytes(&lens, length: MemoryLayout<LensUniforms>.stride, index: 0)
                for (index, source) in sources.enumerated() { $0.setFragmentTexture(source, index: index) }
            }
        }
        step(lensPipeline, [targets.scene, targets.texts], to: targets.lens)
        if frame.air > 0, frame.dust > 0 {
            var frame = frame, colors = colors
            draw(dustPipeline, to: [targets.lens], keeps: true, commands) {
                $0.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
                $0.setVertexBytes(&lens, length: MemoryLayout<LensUniforms>.stride, index: 1)
                $0.setVertexBytes(&colors, length: MemoryLayout<StudioColors>.stride, index: 2)
                $0.setVertexTexture(targets.texts, index: 0)
                $0.setVertexTexture(shadows, index: 1)
                $0.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(POWDER_COUNT + MOTE_COUNT + BEAM_DUST_COUNT))
            }
        }
        var source = targets.lens
        for level in targets.glow {
            step(shrinkPipeline, [source], to: level)
            source = level
        }
        for level in targets.glow.indices.dropLast().reversed() {
            step(growPipeline, [targets.glow[level + 1]], to: targets.glow[level], adds: true)
        }
        step(developPipeline, [targets.lens, targets.glow[0]], to: targets.developed)
        step(output.pixelFormat == Self.outputPixelFormatHDR ? smoothPipelineHDR : smoothPipeline, [targets.developed], to: output)
    }

    /// One render pass. Except for the glass and the dust, one big triangle fills the target.
    private func draw(_ pipeline: MTLRenderPipelineState, to textures: [MTLTexture], keeps: Bool = false,
                      _ commands: MTLCommandBuffer, _ setup: (MTLRenderCommandEncoder) -> Void) {
        let pass = MTLRenderPassDescriptor()
        for (index, texture) in textures.enumerated() {
            pass.colorAttachments[index].texture = texture
            pass.colorAttachments[index].loadAction = keeps ? .load : .dontCare
            pass.colorAttachments[index].storeAction = .store
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        setup(encoder)
        if ![glassPipeline, dustPipeline].contains(where: { $0 === pipeline }) { encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
        encoder.endEncoding()
    }
}
