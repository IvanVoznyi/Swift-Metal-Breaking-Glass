import MetalKit
import SwiftUI

/// The glass as a SwiftUI view. The same code runs on macOS and iOS.
struct GlassView: View {
    var configuration: GlassConfiguration
    @State private var holder = Holder()
    @State private var lastDrag = CGSize.zero
    @State private var firstZoom: Float?

    @MainActor
    final class Holder {
        var renderer: GlassRenderer?
    }

    var body: some View {
        MetalSurface(configuration: configuration, holder: holder)
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let step = CGSize(width: drag.translation.width - lastDrag.width, height: drag.translation.height - lastDrag.height)
                    lastDrag = drag.translation
                    holder.renderer?.hand.drag(by: Self.radians(step))
                }
                .onEnded { drag in
                    lastDrag = .zero
                    holder.renderer?.hand.release(speed: Self.radians(drag.velocity))
                })
            .simultaneousGesture(MagnificationGesture()
                .onChanged { scale in
                    guard let renderer = holder.renderer else { return }
                    let start = firstZoom ?? renderer.hand.zoom
                    firstZoom = start
                    renderer.hand.zoom = start * Float(scale)
                }
                .onEnded { _ in firstZoom = nil })
    }

    private static func radians(_ points: CGSize) -> SIMD2<Float> { [Float(points.width), Float(points.height)] * 0.005 }
}

private struct MetalSurface {
    var configuration: GlassConfiguration
    let holder: GlassView.Holder

    @MainActor
    private func makeView() -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = GlassRenderer.outputPixelFormat
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = 60
        guard let device = view.device else {
            assertionFailure("Metal is not available on this device")
            return view
        }
        do {
            let renderer = try GlassRenderer(device: device, configuration: configuration)
            holder.renderer = renderer            // MTKView holds its delegate weakly
            view.delegate = renderer
        } catch {
            assertionFailure("Could not create the glass renderer: \(error)")
        }
        return view
    }
}

#if os(macOS)
extension MetalSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> MTKView { makeView() }
    func updateNSView(_ view: MTKView, context: Context) { holder.renderer?.configuration = configuration }
}
#else
extension MetalSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> MTKView { makeView() }
    func updateUIView(_ view: MTKView, context: Context) { holder.renderer?.configuration = configuration }
}
#endif
