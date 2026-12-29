import Foundation
import simd

/// Turning the group with a finger or the mouse, and the zoom.
struct HandControl {
    private var turn: Float = 0
    private var tilt: Float = 0
    private var push = SIMD2<Float>.zero        // speed left over from a drag, radians per second
    private var isHeld = false
    /// How much the turning by hand counts. While the pane comes together it goes to 0, so the pane faces the camera.
    var influence: Float = 1 { didSet { if influence < 1 { push = .zero } } }
    var zoom: Float = 1 { didSet { zoom = min(max(zoom, 0.6), 2.5) } }

    var rotation: simd_quatf { simd_quatf(angle: tilt * influence, axis: [1, 0, 0]) * simd_quatf(angle: turn * influence, axis: [0, 1, 0]) }

    /// Stops the swing and takes the shorter way back.
    mutating func settle() {
        push = .zero
        turn = turn.remainder(dividingBy: 2 * .pi)
    }

    /// Faces the camera again. The zoom stays.
    mutating func straighten() { (turn, tilt, push) = (0, 0, .zero) }

    mutating func drag(by radians: SIMD2<Float>) {
        guard influence == 1 else { return }
        isHeld = true
        push = .zero
        turn += radians.x
        tilt = min(max(tilt + radians.y, -1.2), 1.2)
    }

    mutating func release(speed: SIMD2<Float>) {
        isHeld = false
        guard influence == 1 else { return }
        push = simd_clamp(speed, .init(repeating: -4), .init(repeating: 4))
    }

    mutating func advance(by seconds: Double) {
        guard !isHeld, influence == 1 else { return }
        turn = (turn + push.x * Float(seconds)).remainder(dividingBy: 2 * .pi)
        tilt = min(max(tilt + push.y * Float(seconds), -1.2), 1.2)
        push *= Float(exp(-seconds * 2.2))
    }
}
