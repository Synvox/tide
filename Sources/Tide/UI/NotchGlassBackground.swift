import AppKit
import SwiftUI

/// Smoked-glass fill for the notch pill: a behind-window vibrancy view that blurs the
/// aurora window and desktop beneath it, covered by a black tint that is solid through
/// the notch and eases down to `panelBottomOpacity` at the bottom edge.
/// Both layers are masked to the animated pill shape.
struct NotchGlassBackground: NSViewRepresentable {
    var width: CGFloat
    var height: CGFloat
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var notchHeight: CGFloat
    var opacity: CGFloat

    func makeNSView(context: Context) -> NotchGlassNSView {
        let view = NotchGlassNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NotchGlassNSView, context: Context) {
        view.configure(
            width: width,
            height: height,
            topEarRadius: topEarRadius,
            bottomCornerRadius: bottomCornerRadius,
            notchHeight: notchHeight,
            opacity: opacity
        )
    }
}

/// Interpolates the pill geometry with the same animations as the SwiftUI shape.
struct AnimatedNotchGlass: View, Animatable {
    var width: CGFloat
    var height: CGFloat
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var notchHeight: CGFloat
    var opacity: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(AnimatablePair(width, height), AnimatablePair(topEarRadius, bottomCornerRadius))
        }
        set {
            width = newValue.first.first
            height = newValue.first.second
            topEarRadius = newValue.second.first
            bottomCornerRadius = newValue.second.second
        }
    }

    var body: some View {
        NotchGlassBackground(
            width: width,
            height: height,
            topEarRadius: topEarRadius,
            bottomCornerRadius: bottomCornerRadius,
            notchHeight: notchHeight,
            opacity: opacity
        )
        .allowsHitTesting(false)
    }
}

final class NotchGlassNSView: NSView {
    private let effect = NSVisualEffectView()
    private let tintHost = NSView()
    private let tint = CAGradientLayer()
    private let effectMask = CAShapeLayer()
    private let tintMask = CAShapeLayer()

    private var pillWidth: CGFloat = 0
    private var pillHeight: CGFloat = 0
    private var earRadius: CGFloat = 12
    private var cornerRadius: CGFloat = 22
    private var notchHeight: CGFloat = 32

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        effect.material = NotchGlassStyle.material
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.isEmphasized = false
        effect.wantsLayer = true
        effectMask.fillColor = NSColor.black.cgColor
        effect.layer?.mask = effectMask
        addSubview(effect)

        tintHost.wantsLayer = true
        tint.startPoint = CGPoint(x: 0.5, y: 1) // top
        tint.endPoint = CGPoint(x: 0.5, y: 0)   // bottom
        tintHost.layer?.addSublayer(tint)
        tintMask.fillColor = NSColor.black.cgColor
        tintHost.layer?.mask = tintMask
        addSubview(tintHost)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(
        width: CGFloat,
        height: CGFloat,
        topEarRadius: CGFloat,
        bottomCornerRadius: CGFloat,
        notchHeight: CGFloat,
        opacity: CGFloat
    ) {
        pillWidth = width
        pillHeight = height
        earRadius = topEarRadius
        cornerRadius = bottomCornerRadius
        self.notchHeight = notchHeight
        alphaValue = max(0, min(1, opacity))
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effect.frame = bounds
        tintHost.frame = bounds
        tint.frame = bounds

        let w = max(0, pillWidth)
        let h = max(0, pillHeight)
        // Pill hangs from the top edge, centered horizontally. AppKit coordinates are bottom-up.
        let rect = CGRect(x: bounds.midX - w / 2, y: bounds.height - h, width: w, height: h)
        let path = Self.pillPath(in: rect, ear: earRadius, corner: cornerRadius, flipped: false)
        effectMask.frame = bounds
        tintMask.frame = bounds
        effectMask.path = path
        tintMask.path = path

        updateGradient(pillTop: bounds.height, pillHeight: h)
        CATransaction.commit()
    }

    private func updateGradient(pillTop: CGFloat, pillHeight h: CGFloat) {
        let steps = 24
        var colors: [CGColor] = []
        var locations: [NSNumber] = []
        let height = max(bounds.height, 1)
        // Solid black from the top of the window down to the bottom of the notch.
        colors.append(NSColor.black.cgColor)
        locations.append(0)
        let notchBottomFromTop = max(0, notchHeight)
        let start = min(1, notchBottomFromTop / height)
        colors.append(NSColor.black.cgColor)
        locations.append(NSNumber(value: Double(start)))
        let fadeLength = max(1, h - notchBottomFromTop)
        for step in 0...steps {
            let t = Double(step) / Double(steps)
            let distanceFromTop = notchBottomFromTop + CGFloat(t) * fadeLength
            let location = min(1, distanceFromTop / height)
            let alpha = NotchOverlayLayout.panelOpacity(progress: t)
            colors.append(NSColor.black.withAlphaComponent(alpha).cgColor)
            locations.append(NSNumber(value: Double(location)))
        }
        // Below the pill the mask hides everything anyway.
        tint.colors = colors
        tint.locations = locations
    }

    /// Same outline as `NotchPillShape`, optionally mirrored for bottom-up coordinates.
    static func pillPath(in rect: CGRect, ear topEarRadius: CGFloat, corner bottomCornerRadius: CGFloat, flipped: Bool) -> CGPath {
        let ear = min(topEarRadius, rect.width * 0.12, rect.height * 0.35)
        let br = min(bottomCornerRadius, (rect.width - ear * 2) / 2, rect.height - ear)
        let top = flipped ? rect.minY : rect.maxY
        let bottom = flipped ? rect.maxY : rect.minY
        let down: CGFloat = flipped ? 1 : -1

        let p = CGMutablePath()
        p.move(to: CGPoint(x: rect.minX, y: top))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear, y: top + down * ear),
            control: CGPoint(x: rect.minX + ear, y: top)
        )
        p.addLine(to: CGPoint(x: rect.minX + ear, y: bottom - down * br))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear + br, y: bottom),
            control: CGPoint(x: rect.minX + ear, y: bottom)
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear - br, y: bottom))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - ear, y: bottom - down * br),
            control: CGPoint(x: rect.maxX - ear, y: bottom)
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: top + down * ear))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: top),
            control: CGPoint(x: rect.maxX - ear, y: top)
        )
        p.closeSubpath()
        return p
    }
}

enum NotchGlassStyle {
    /// Dark HUD material keeps the glass smoky rather than milky.
    static let material: NSVisualEffectView.Material = .hudWindow
}
