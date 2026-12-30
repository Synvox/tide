import AppKit
import CoreGraphics

public struct NotchMetrics: Equatable, Sendable {
    public let screenFrame: CGRect
    public let notchWidth: CGFloat
    public let notchHeight: CGFloat
    public let hasPhysicalNotch: Bool

    public init(
        screenFrame: CGRect,
        notchWidth: CGFloat,
        notchHeight: CGFloat,
        hasPhysicalNotch: Bool
    ) {
        self.screenFrame = screenFrame
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
        self.hasPhysicalNotch = hasPhysicalNotch
    }

    /// The hosting NSPanel frame stays fixed at the maximum expanded footprint
    /// centered at the top edge of the screen so SwiftUI can animate smoothly
    /// inside it without fighting AppKit window-resize jank.
    public func panelFrame(expandedWidth: CGFloat = 456, expandedHeight: CGFloat = 152) -> CGRect {
        let width = max(expandedWidth, notchWidth + 64)
        let height = max(expandedHeight, notchHeight + 96)
        let originX = screenFrame.midX - width / 2.0
        let originY = screenFrame.maxY - height
        return CGRect(x: round(originX), y: round(originY), width: round(width), height: round(height))
    }
}

public enum NotchGeometry {
    public static let defaultVirtualNotchWidth: CGFloat = 196
    public static let defaultVirtualNotchHeight: CGFloat = 32

    public static func metrics(
        screenFrame: CGRect,
        safeAreaTop: CGFloat,
        auxiliaryTopLeftWidth: CGFloat?,
        auxiliaryTopRightWidth: CGFloat?
    ) -> NotchMetrics {
        if safeAreaTop > 0,
           let leftW = auxiliaryTopLeftWidth,
           let rightW = auxiliaryTopRightWidth {
            let computed = screenFrame.width - leftW - rightW
            if computed >= 120 && computed <= 420 {
                return NotchMetrics(
                    screenFrame: screenFrame,
                    notchWidth: round(computed),
                    notchHeight: ceil(safeAreaTop),
                    hasPhysicalNotch: true
                )
            }
        }
        // Still clear the camera cutout if the auxiliary areas don't give a usable width.
        if safeAreaTop > 0 {
            return NotchMetrics(
                screenFrame: screenFrame,
                notchWidth: defaultVirtualNotchWidth,
                notchHeight: ceil(safeAreaTop),
                hasPhysicalNotch: true
            )
        }
        return NotchMetrics(
            screenFrame: screenFrame,
            notchWidth: defaultVirtualNotchWidth,
            notchHeight: defaultVirtualNotchHeight,
            hasPhysicalNotch: false
        )
    }

    @MainActor
    public static func metrics(for screen: NSScreen) -> NotchMetrics {
        let topInset = screen.safeAreaInsets.top
        let leftW = screen.auxiliaryTopLeftArea?.width
        let rightW = screen.auxiliaryTopRightArea?.width
        return metrics(
            screenFrame: screen.frame,
            safeAreaTop: topInset,
            auxiliaryTopLeftWidth: leftW,
            auxiliaryTopRightWidth: rightW
        )
    }

    @MainActor
    public static func preferredScreen() -> NSScreen? {
        // Prefer the screen currently containing the mouse cursor or main menu bar
        let mouseLocation = NSEvent.mouseLocation
        if let underMouse = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return underMouse
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}
