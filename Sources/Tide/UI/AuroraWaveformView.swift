import AppKit
import Metal
import QuartzCore
import SwiftUI

/// Aurora voice visualizer: three luminous spectral ribbons rendered by a Metal fragment shader.
///
/// The shader (Sources/Tide/UI/Strands.metal, bundled as a resource) is compiled at runtime with
/// `MTLDevice.makeLibrary(source:)`, so building Tide does not require Xcode's optional Metal toolchain. Falls back to the classic bar
/// waveform (`LiveWaveformView`) if Metal is unavailable or the shader fails to compile.
public struct AuroraWaveformView: View {
    public let level: CGFloat
    public let isActive: Bool

    public init(level: CGFloat, isActive: Bool) {
        self.level = level
        self.isActive = isActive
    }

    public var body: some View {
        if AuroraRenderer.shared != nil {
            AuroraMetalView(level: level, isActive: isActive)
                .frame(height: NotchOverlayLayout.auroraHeight)
                .allowsHitTesting(false)
        } else {
            LiveWaveformView(bars: Array(repeating: max(0.08, level), count: 28), isActive: isActive)
        }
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

    func makeNSView(context: Context) -> AuroraNSView {
        AuroraNSView()
    }

    func updateNSView(_ view: AuroraNSView, context: Context) {
        view.targetLevel = Float(level)
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: AuroraNSView, coordinator: ()) {
        view.stop()
    }
}

final class AuroraNSView: NSView {
    var targetLevel: Float = 0
    var isActive: Bool = true
    /// Strands motion state (ported from the React Bits per-frame JS).
    private var activity: Float = 0
    private var pace: Float = 0
    private var clock: Float = 0
    private var introStart = CACurrentMediaTime()
    static let idleEnergy: Float = 0.25
    static let speed: Float = 1
    private var metalLayer: CAMetalLayer?
    private var timer: Timer?
    private let startTime = CACurrentMediaTime()
    private var lastFrame = CACurrentMediaTime()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let renderer = AuroraRenderer.shared else { return }
        let layer = CAMetalLayer()
        layer.device = renderer.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.backgroundColor = NSColor.black.cgColor
        self.layer = layer
        metalLayer = layer
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            introStart = CACurrentMediaTime()
            lastFrame = introStart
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
        guard timer == nil, metalLayer != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.draw() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func draw() {
        guard let renderer = AuroraRenderer.shared, let metalLayer,
              bounds.width > 1, bounds.height > 1 else { return }
        // Hidden (collapsed) panels stop rendering.
        if let window, !window.isVisible || window.alphaValue < 0.01 { return }
        updateDrawableSize()
        guard let drawable = metalLayer.nextDrawable() else { return }

        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, max(0, now - lastFrame)))
        lastFrame = now

        // intro: 1 - (1 - clamp(elapsed / 1.4, 0, 1))^3
        let introT = Float(min(1, max(0, (now - introStart) / 1.4)))
        let intro = 1 - pow(1 - introT, 3)

        let voice = min(max(targetLevel, 0), 1)
        let target = min(1.2, max(Self.idleEnergy, voice))
        activity += (target - activity) * (1 - exp(-dt / (target > activity ? 0.12 : 0.4)))
        pace += (min(1, activity) - pace) * (1 - exp(-dt / 0.8))
        clock += dt * Self.speed * (0.6 + 1.6 * pace)

        let c = clock
        let sway = 0.75 + 0.45 * pace
        let motion = SIMD3<Float>(
            (0.26 * sin(0.53 * c) + 0.10 * sin(1.19 * c + 1.3)) * sway,
            1 + (0.06 * sin(0.71 * c) + 0.035 * sin(1.37 * c + 0.4)) * sway,
            0.06 * sin(0.41 * c + 2) * sway
        )

        var uniforms = AuroraUniforms(
            size: SIMD2<Float>(Float(metalLayer.drawableSize.width), Float(metalLayer.drawableSize.height)),
            motion: motion,
            level: min(max(activity, 0), 1),
            intro: intro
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
    var size: SIMD2<Float>
    var motion: SIMD3<Float>
    var level: Float
    var intro: Float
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
