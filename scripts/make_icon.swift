// Generates Tide's macOS app icon and menu bar glyphs from the app's own Strands shader.
// Usage: swift scripts/make_icon.swift [--concepts /path/to/output] [--ship a|b|c]
// The default writes every macOS size into Sources/Tide/Assets.xcassets.

import AppKit
import CoreImage
import Foundation
import Metal
import SwiftUI

struct AuroraUniforms {
    var canvas: SIMD4<Float>
    var ribbon: SIMD4<Float>
    var motion: SIMD4<Float>
    var shape: SIMD4<Float>
    var light: SIMD4<Float>
}

// Reuse the app's ribbon function, without the panel window's short edge fades,
// so the aurora can fill a square icon. light.z sets the vertical framing here.
let iconFragment = """

fragment half4 tideIconAurora(AuroraVertexOut in [[stage_in]], constant AuroraUniforms &U [[buffer(0)]]) {
    float2 pt = in.position.xy;
    float2 d = float2(pt.x - U.ribbon.x, U.ribbon.y - pt.y);
    float width = max(U.ribbon.z, 1.0);
    float level = clamp(U.shape.x, 0.0, 1.0);
    float x = d.x * 1.15 * (1.56 / width);
    float4 sheets = sheetHeights(x / uScale, level, U.motion.xyz, U);
    float upper = max(sheets.x, max(sheets.y, 0.0));
    float lower = min(sheets.y, 0.0);
    float center = axis(x / uScale, U.shape.z) + 0.5 * (upper + lower);
    float2 u = float2(x, d.y * U.light.z * (1.56 / width) + center);
    float fp = (0.78 / width) * U.light.z;
    float halo;
    float3 L = strandsLight(u, fp, 0.0, level, U.motion.xyz, U.shape.y, U, halo);
    L *= exp(-pow(abs(u.x) / 0.95, 4.0)) * U.light.y * U.ribbon.w;
    float3 col = grade(1.0 - exp(-L), U.canvas.w);
    float alpha = max(max(col.r, col.g), col.b);
    return half4(float4(col, alpha));
}
"""

let fm = FileManager.default
let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
let scriptRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let root = fm.fileExists(atPath: cwd.appendingPathComponent("Sources/Tide/Resources/Strands.metal.txt").path) ? cwd : scriptRoot

func argument(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}
let shipped = argument("--ship") ?? "b"
guard ["a", "b", "c"].contains(shipped) else { fatalError("--ship must be a, b, or c") }

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ci = CIContext(options: [.workingColorSpace: cs])

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [
        CGFloat((hex >> 16) & 255) / 255,
        CGFloat((hex >> 8) & 255) / 255,
        CGFloat(hex & 255) / 255,
        alpha
    ])!
}

func context(_ size: Int, height: Int? = nil) -> CGContext {
    CGContext(data: nil, width: size, height: height ?? size, bitsPerComponent: 8,
              bytesPerRow: size * 4, space: cs,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
}

let N: CGFloat = 1024
let full = CGRect(x: 0, y: 0, width: N, height: N)
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: N - y) }
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: N - y - h, width: w, height: h)
}

final class Shader {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    init() throws {
        let source = try String(contentsOf: root.appendingPathComponent("Sources/Tide/Resources/Strands.metal.txt"), encoding: .utf8)
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("Metal is unavailable")
        }
        let library = try device.makeLibrary(source: source + "\n" + iconFragment, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "tideAuroraVertex")
        desc.fragmentFunction = library.makeFunction(name: "tideIconAurora")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.device = device
        self.queue = queue
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)
    }

    func render(x: Float = 512, y: Float = 512, width: Float = 1250,
                twist: Float = 0.7, vertical: Float = 1.55,
                brightness: Float = 1.6) -> CGImage {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1024, height: 1024, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        let texture = device.makeTexture(descriptor: td)!
        var u = AuroraUniforms(
            canvas: SIMD4(1024, 1024, 1, 1.15),
            ribbon: SIMD4(x, y, width, 1.12),
            motion: SIMD4(twist, 1.05, 0, 0.42),
            shape: SIMD4(0.9, 1, 1.25, 1.45),
            light: SIMD4(1.3, brightness, vertical, -1)
        )
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        let buffer = queue.makeCommandBuffer()!
        let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<AuroraUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { fatalError("Metal render failed: \(error)") }
        var data = Data(count: 1024 * 1024 * 4)
        data.withUnsafeMutableBytes { ptr in
            texture.getBytes(ptr.baseAddress!, bytesPerRow: 4096, from: MTLRegionMake2D(0, 0, 1024, 1024), mipmapLevel: 0)
        }
        return CGImage(width: 1024, height: 1024, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: 4096, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: CGDataProvider(data: data as CFData)!, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }
}

func gradient(_ c: CGContext, _ colors: [CGColor], _ stops: [CGFloat]? = nil,
              from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: stops)!
    c.saveGState()
    c.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
}

func radial(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: UInt32, _ alpha: CGFloat) {
    let g = CGGradient(colorsSpace: cs, colors: [color(hex, alpha), color(hex, 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(g, startCenter: p(x, y), startRadius: 0, endCenter: p(x, y), endRadius: radius, options: [])
}

func blurred(_ image: CGImage, _ radius: Double) -> CGImage {
    let input = CIImage(cgImage: image)
    let output = input.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: input.extent)
    return ci.createCGImage(output, from: input.extent)!
}

class Pen {
    let path = CGMutablePath()
    func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: p(x, y)) }
    func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: p(x, y)) }
    func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        path.addCurve(to: p(x, y), control1: p(x1, y1), control2: p(x2, y2))
    }
    func close() { path.closeSubpath() }
}

func light(_ c: CGContext, _ image: CGImage, angle: CGFloat = 0, alpha: CGFloat = 1, glow: CGFloat = 0.65) {
    c.saveGState()
    c.translateBy(x: 512, y: 512)
    c.rotate(by: angle * .pi / 180)
    c.translateBy(x: -512, y: -512)
    c.setBlendMode(.screen)
    if glow > 0 {
        c.setAlpha(alpha * glow)
        c.draw(blurred(image, 30), in: full)
    }
    c.setAlpha(alpha)
    c.draw(image, in: full)
    c.restoreGState()
}

func strokeGradient(_ c: CGContext, _ path: CGPath, width: CGFloat, colors: [CGColor],
                    from: CGPoint = p(200, 150), to: CGPoint = p(824, 874)) {
    c.saveGState()
    c.addPath(path)
    c.setLineWidth(width)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.replacePathWithStrokedPath()
    c.clip()
    gradient(c, colors, from: from, to: to)
    c.restoreGState()
}

func tilePath(_ inset: CGFloat = 0) -> CGPath {
    RoundedRectangle(cornerRadius: 185 - inset * 0.8, style: .continuous)
        .path(in: rect(100 + inset, 100 + inset, 824 - inset * 2, 824 - inset * 2)).cgPath
}

let shader = try Shader()

        func crestPath(_ pen: Pen) {
            pen.move(150, 700)
            pen.curve(238, 665, 287, 552, 337, 445)
            pen.curve(414, 280, 557, 183, 699, 220)
            pen.curve(815, 250, 883, 346, 866, 458)
            pen.curve(854, 535, 798, 590, 724, 608)
            pen.curve(770, 554, 778, 493, 744, 451)
            pen.curve(697, 392, 616, 414, 574, 474)
        }

func renderConcept(_ concept: String) -> CGImage {
    let c = context(1024)
    let tile = tilePath()

    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: color(0x000000, 0.48))
    c.addPath(tile)
    c.setFillColor(color(0x07090e))
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(tile)
    c.clip()
    gradient(c, [color(0x151923), color(0x090b12), color(0x030507)], [0, 0.5, 1],
             from: p(300, 100), to: p(700, 924))

    switch concept {
    case "a":
        radial(c, 650, 560, 460, 0x2f6bff, 0.16)
        radial(c, 330, 420, 420, 0x00c2a8, 0.12)
        let back = shader.render(x: 550, y: 665, width: 1320, twist: 3.6, vertical: 2.3, brightness: 0.80)
        light(c, back, angle: 18, alpha: 0.70, glow: 0.35)
        let main = shader.render(x: 490, y: 475, width: 1320, twist: 4.8, vertical: 1.95, brightness: 1.10)
        light(c, main, angle: 18, alpha: 1, glow: 0.40)

    case "b":
        radial(c, 512, 490, 500, 0x2f6bff, 0.22)
        radial(c, 350, 440, 360, 0x00c2a8, 0.15)
        let lower = shader.render(x: 512, y: 660, width: 1050, twist: 4.0, vertical: 2.5, brightness: 0.70)
        light(c, lower, angle: 0, alpha: 0.45, glow: 0.35)
        let aurora = shader.render(x: 512, y: 510, width: 1320, twist: 4.8, vertical: 1.85, brightness: 1.15)
        light(c, aurora, angle: 0, alpha: 1, glow: 0.40)

        // A smoked-glass sheet spreads the light beneath the notch.
        c.saveGState()
        gradient(c, [color(0x020306, 0.05), color(0x111622, 0.05), color(0x030509, 0.45)],
                 [0, 0.55, 1], from: p(512, 100), to: p(512, 924))
        c.restoreGState()

        let notch = Pen()
        notch.move(194, 80)
        notch.line(830, 80)
        notch.curve(786, 100, 776, 112, 776, 168)
        notch.line(776, 300)
        notch.curve(776, 385, 735, 420, 650, 420)
        notch.line(374, 420)
        notch.curve(289, 420, 248, 385, 248, 300)
        notch.line(248, 168)
        notch.curve(248, 112, 238, 100, 194, 80)
        notch.close()

        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -5), blur: 26, color: color(0x000000, 0.8))
        c.addPath(notch.path)
        c.setFillColor(color(0x000000))
        c.fillPath()
        c.restoreGState()

        c.saveGState()
        c.addPath(notch.path)
        c.clip()
        gradient(c, [color(0x000000), color(0x020305), color(0x101923, 0.96)], [0, 0.55, 1],
                 from: p(512, 100), to: p(512, 420))
        radial(c, 512, 440, 260, 0x00c2a8, 0.30)
        c.restoreGState()
        strokeGradient(c, notch.path, width: 7,
                       colors: [color(0xffffff, 0.20), color(0xffffff, 0.10), color(0xc8fff0, 0.58)],
                       from: p(512, 100), to: p(512, 420))

    default:
        radial(c, 470, 440, 510, 0x2f6bff, 0.18)
        radial(c, 650, 650, 400, 0x00c2a8, 0.12)

        // Lower tide, offset behind the main crest.
        let lower = Pen()
        lower.move(150, 735)
        lower.curve(300, 660, 410, 805, 575, 748)
        lower.curve(700, 705, 785, 665, 880, 705)
        lower.curve(840, 820, 680, 875, 510, 866)
        lower.curve(340, 860, 220, 810, 150, 735)
        lower.close()

        c.saveGState()
        c.addPath(lower.path)
        c.clip()
        gradient(c, [color(0x00c2a8), color(0x2f6bff), color(0x6a4dff)], [0, 0.52, 1],
                 from: p(150, 750), to: p(880, 750))
        light(c, shader.render(x: 512, y: 775, width: 1400, twist: 2.4, vertical: 2.4, brightness: 0.8), alpha: 0.55, glow: 0)
        c.restoreGState()
        strokeGradient(c, lower.path, width: 5, colors: [color(0x7fe3ff, 0.55), color(0x6a4dff, 0.25)])

        // A single bold crest rising from the left and curling over to the right.
        let wave = Pen()
        crestPath(wave)
        wave.curve(510, 565, 550, 656, 650, 674)
        wave.curve(733, 689, 813, 658, 872, 602)
        wave.curve(851, 720, 724, 784, 562, 773)
        wave.curve(391, 762, 286, 690, 151, 740)
        wave.curve(124, 728, 126, 711, 150, 700)
        wave.close()

        c.saveGState()
        c.setShadow(offset: .zero, blur: 65, color: color(0x00e08a, 0.55))
        c.addPath(wave.path)
        c.setFillColor(color(0x00c2a8))
        c.fillPath()
        c.restoreGState()

        c.saveGState()
        c.addPath(wave.path)
        c.clip()
        gradient(c, [color(0x6a4dff), color(0x2f6bff), color(0x00c2a8), color(0x00e08a), color(0x3dffb0)],
                 [0, 0.28, 0.57, 0.82, 1], from: p(180, 800), to: p(760, 245))
        light(c, shader.render(x: 512, y: 365, width: 1500, twist: 4.8, vertical: 1.45, brightness: 1.0), angle: -14, alpha: 0.65, glow: 0)
        light(c, shader.render(x: 512, y: 690, width: 1500, twist: 4.0, vertical: 2.2, brightness: 0.9), angle: -8, alpha: 0.55, glow: 0)
        gradient(c, [color(0xffffff, 0), color(0x06102b, 0.30)], [0.45, 1],
                 from: p(512, 200), to: p(512, 800))
        c.restoreGState()

        let crest = Pen()
        crest.move(150, 700)
        crest.curve(238, 665, 287, 552, 337, 445)
        crest.curve(414, 280, 557, 183, 699, 220)
        crest.curve(815, 250, 883, 346, 866, 458)
        crest.curve(854, 535, 798, 590, 724, 608)
        c.saveGState()
        c.setShadow(offset: .zero, blur: 20, color: color(0x3dffb0, 0.8))
        c.addPath(crest.path)
        c.setStrokeColor(color(0xc8fff0, 0.85))
        c.setLineWidth(10)
        c.setLineCap(.round)
        c.strokePath()
        c.restoreGState()
    }

    // Subtle glass sheen across the upper part of the tile.
    gradient(c, [color(0xffffff, 0.065), color(0xffffff, 0)], [0, 1],
             from: p(512, 100), to: p(512, 480))
    strokeGradient(c, tilePath(3), width: 6,
                   colors: [color(0xffffff, 0.25), color(0xffffff, 0.08), color(0x7fe3ff, 0.16)])
    c.restoreGState()
    return c.makeImage()!
}

func resized(_ image: CGImage, _ size: Int) -> CGImage {
    let c = context(size)
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return c.makeImage()!
}

func save(_ image: CGImage, _ url: URL) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let rep = NSBitmapImageRep(cgImage: image)
    try rep.representation(using: .png, properties: [:])!.write(to: url, options: .atomic)
}

func json(_ object: Any, _ url: URL) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    data.append(0x0a)
    try data.write(to: url, options: .atomic)
}

func label(_ c: CGContext, _ text: String, _ x: CGFloat, _ y: CGFloat, _ foreground: NSColor, size: CGFloat = 24) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: foreground]
    let s = NSAttributedString(string: text, attributes: attrs)
    s.draw(at: CGPoint(x: x - s.size().width / 2, y: y))
    NSGraphicsContext.restoreGraphicsState()
}

func menuBarGlyph(recording: Bool, scale: Int) -> CGImage {
    let width = 20, height = 18
    let c = context(width * scale, height: height * scale)
    c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    c.setStrokeColor(color(0x000000))
    // Keep 20 x 18 pt canvas; visible ribbons are about 15.6 x 13 pt.
    c.setLineWidth(1.85)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    for base in [4.675, 9.0, 13.325] {
        for i in 0...100 {
            let t = Double(i) / 100
            let x = 3.125 + 13.75 * t
            let y = base - 1.25 * sin(2 * Double.pi * t)
            let point = CGPoint(x: x, y: Double(height) - y)
            if i == 0 { c.move(to: point) } else { c.addLine(to: point) }
        }
        c.strokePath()
    }
    if recording {
        let center = CGPoint(x: 4.1, y: Double(height) - 4.2)
        c.setBlendMode(.clear)
        c.fillEllipse(in: CGRect(x: center.x - 3.4, y: center.y - 3.4, width: 6.8, height: 6.8))
        c.setBlendMode(.normal)
        c.setFillColor(color(0x000000))
        c.fillEllipse(in: CGRect(x: center.x - 2.125, y: center.y - 2.125, width: 4.25, height: 4.25))
    }
    return c.makeImage()!
}

let chosen = renderConcept(shipped)

if !CommandLine.arguments.contains("--concepts-only") {
    let catalog = root.appendingPathComponent("Sources/Tide/Assets.xcassets")
    let appIcon = catalog.appendingPathComponent("AppIcon.appiconset")
    try json(["info": ["author": "xcode", "version": 1]], catalog.appendingPathComponent("Contents.json"))
    var entries: [[String: String]] = []
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            let pixels = points * scale
            try save(pixels == 1024 ? chosen : resized(chosen, pixels), appIcon.appendingPathComponent(name))
            entries.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
        }
    }
    try json(["images": entries, "info": ["author": "xcode", "version": 1]], appIcon.appendingPathComponent("Contents.json"))
    try save(resized(chosen, 256), root.appendingPathComponent("docs/images/tide-icon.png"))
    for (name, recording) in [("MenuBarIcon", false), ("MenuBarIconRecording", true)] {
        let set = catalog.appendingPathComponent(name + ".imageset")
        var menuEntries: [[String: String]] = []
        for scale in [1, 2] {
            let filename = name + (scale == 2 ? "@2x" : "") + ".png"
            try save(menuBarGlyph(recording: recording, scale: scale), set.appendingPathComponent(filename))
            menuEntries.append(["idiom": "mac", "scale": "\(scale)x", "filename": filename])
        }
        try json([
            "images": menuEntries,
            "info": ["author": "xcode", "version": 1],
            "properties": ["template-rendering-intent": "template"]
        ], set.appendingPathComponent("Contents.json"))
    }
    print("Wrote Tide app icon (concept \(shipped))")
}

if let output = argument("--concepts") {
    let dir = URL(fileURLWithPath: output)
    for concept in ["a", "b", "c"] {
        try save(concept == shipped ? chosen : renderConcept(concept), dir.appendingPathComponent("icon-concept-\(concept).png"))
    }

    // Actual pixel sizes. The right side also enlarges 32 and 16 px with nearest-neighbor
    // sampling so their appearance can be inspected.
    let w = 1600, h = 2160
    let c = context(w, height: h)
    for (index, dark) in [true, false].enumerated() {
        let base = CGFloat(index == 0 ? 1080 : 0)
        c.setFillColor(dark ? color(0x17191e) : color(0xf1f2f4))
        c.fill(CGRect(x: 0, y: base, width: CGFloat(w), height: 1080))
        let fg = dark ? NSColor.white : NSColor.black
        c.interpolationQuality = .high
        c.draw(chosen, in: CGRect(x: 24, y: base + 48, width: 1024, height: 1024))
        label(c, "1024 px", 536, base + 20, fg)
        let small = [(128, CGFloat(1130)), (32, CGFloat(1320)), (16, CGFloat(1470))]
        for (size, x) in small {
            c.interpolationQuality = .high
            c.draw(resized(chosen, size), in: CGRect(x: x - CGFloat(size) / 2, y: base + 700 - CGFloat(size) / 2, width: CGFloat(size), height: CGFloat(size)))
            label(c, "\(size) px", x, base + 590, fg)
        }
        for (size, x) in [(32, CGFloat(1180)), (16, CGFloat(1430))] {
            c.interpolationQuality = .none
            c.draw(resized(chosen, size), in: CGRect(x: x - 96, y: base + 230, width: 192, height: 192))
            label(c, "\(size) px enlarged", x, base + 180, fg, size: 20)
        }
    }
    try save(c.makeImage()!, dir.appendingPathComponent("icon-sizes.png"))
    print("Wrote concepts to \(dir.path)")
}
