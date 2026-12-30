import AppKit
import Metal
import QuartzCore
import SwiftUI

/// Aurora voice visualizer centered on the notch panel's bottom edge, behind the panel.
///
/// Strands.metal.txt is compiled at runtime with \`MTLDevice.makeLibrary(source:)\`,
/// so building Tide does not require Xcode's optional Metal toolchain.
struct AuroraWaveformView: View {
    let level: CGFloat
    let isActive: Bool
    let rendering: Bool
    let spectrum: AudioSpectrum?
    let ribbon: CGRect
    let textTop: CGFloat?
    let textBottom: CGFloat?

    static var isAvailable: Bool { AuroraRenderer.shared != nil }

    var body: some View {
        AuroraMetalView(
            level: level,
            isActive: isActive,
            rendering: rendering,
            spectrum: spectrum,
            ribbon: ribbon,
            textTop: textTop,
            textBottom: textBottom
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

final class AuroraRenderer {
    static let shared: AuroraRenderer? = AuroraRenderer()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: AuroraShaderSource.load(), options: nil)
            guard let vertex = library.makeFunction(name: "tideAuroraVertex"),
                  let fragment = library.makeFunction(name: "tideAurora") else { return nil }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertex
            desc.fragmentFunction = fragment
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            // Premultiplied alpha over the black notch.
            desc.colorAttachments[0].isBlendingEnabled = false
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Tide: aurora shader failed to compile: \(error)")
            return nil
        }
        self.device = device
        self.queue = queue
    }
}

struct AuroraMetalView: NSViewRepresentable {
    let level: CGFloat
    let isActive: Bool
    let rendering: Bool
    let spectrum: AudioSpectrum?
    let ribbon: CGRect
    let textTop: CGFloat?
    let textBottom: CGFloat?

    func makeNSView(context: Context) -> AuroraNSView {
        let view = AuroraNSView()
        configure(view)
        return view
    }

    func updateNSView(_ view: AuroraNSView, context: Context) {
        configure(view)
    }

    private func configure(_ view: AuroraNSView) {
        view.targetLevel = isActive ? Float(level) : 0
        view.spectrum = isActive ? spectrum : nil
        view.ribbon = ribbon
        view.textTop = textTop
        view.textBottom = textBottom
        view.setRendering(rendering)
    }

    static func dismantleNSView(_ view: AuroraNSView, coordinator: ()) {
        view.setRendering(false)
    }
}

final class AuroraNSView: NSView {
    var targetLevel: Float = 0
    var spectrum: AudioSpectrum?
    var ribbon: CGRect = .zero
    var textTop: CGFloat?
    var textBottom: CGFloat?
    private var renderingEnabled = true
    private var motionState = AuroraMotion()
    private var introStart = CACurrentMediaTime()
    private var metalLayer: CAMetalLayer?
    private var timer: Timer?
    private var lastFrame = CACurrentMediaTime()

    var isRendering: Bool { timer != nil }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        guard let renderer = AuroraRenderer.shared else {
            wantsLayer = true
            return
        }
        let layer = CAMetalLayer()
        layer.device = renderer.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.backgroundColor = NSColor.clear.cgColor
        self.layer = layer
        wantsLayer = true
        metalLayer = layer
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            start()
        } else {
            stop()
        }
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    func setRendering(_ enabled: Bool) {
        renderingEnabled = enabled
        if enabled {
            start()
        } else {
            stop()
        }
    }

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
        }
    }

    private func start() {
        guard renderingEnabled, window != nil, timer == nil, metalLayer != nil else { return }
        lastFrame = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.draw()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func draw() {
        guard renderingEnabled, let renderer = AuroraRenderer.shared, let metalLayer,
              bounds.width > 1, bounds.height > 1 else { return }
        if let window, !window.isVisible || window.alphaValue < 0.01 { return }
        updateDrawableSize()
        guard let drawable = metalLayer.nextDrawable() else { return }

        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, max(0, now - lastFrame)))
        lastFrame = now

        let introT = Float(min(1, max(0, (now - introStart) / 1.4)))
        let intro = 1 - pow(1 - introT, 3)
        motionState.advance(level: targetLevel, spectrum: spectrum, deltaTime: dt)

        let m = motionState.motion
        let scale = Float(window?.backingScaleFactor ?? 2)
        var uniforms = AuroraUniforms(
            canvas: SIMD4<Float>(Float(drawable.texture.width), Float(drawable.texture.height), scale, motionState.saturation),
            ribbon: SIMD4<Float>(Float(ribbon.midX), Float(ribbon.midY), Float(max(1, ribbon.width)), motionState.colorIntensity),
            motion: SIMD4<Float>(m.x, m.y, m.z, motionState.glintPhase),
            shape: SIMD4<Float>(motionState.shaderLevel, intro, motionState.amplitude, motionState.waviness),
            light: SIMD4<Float>(
                motionState.spread,
                motionState.brightness,
                Float(textBottom ?? 0),
                textTop.map { Float($0) } ?? -1
            )
        )

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)

        guard let buffer = renderer.queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(renderer.pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<AuroraUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

struct AuroraUniforms {
    var canvas: SIMD4<Float>
    var ribbon: SIMD4<Float>
    var motion: SIMD4<Float>
    var shape: SIMD4<Float>
    var light: SIMD4<Float>
}

enum AuroraShaderSource {
    static func load() -> String {
        if let url = Bundle.main.url(forResource: "Strands.metal", withExtension: "txt"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            return source
        }
        return ""
    }
}
