import AppKit
import Foundation

/// Shared layout math for the expanded notch pill so SwiftUI content and the hosting
/// NSPanel agree on the pill's size. The panel stays at its maximum size, pinned to the top.
public enum NotchOverlayLayout {
    /// Concave ears extend beyond the visible side walls of the expanded panel.
    public static let expandedEarRadius: CGFloat = 14
    /// Keeps the same comfortable line length while the panel widens with its padding.
    public static let transcriptWidth: CGFloat = 418

    /// Left, right, and bottom framing match the thickness of the notch.
    public static func contentPadding(notchHeight: CGFloat) -> CGFloat {
        max(0, notchHeight)
    }

    /// Inset from the outer frame, including the ears, measured to the visible side walls.
    public static func horizontalPadding(metrics: NotchMetrics) -> CGFloat {
        contentPadding(notchHeight: metrics.notchHeight) + expandedEarRadius
    }

    public static func expandedWidth(metrics: NotchMetrics) -> CGFloat {
        transcriptWidth + horizontalPadding(metrics: metrics) * 2
    }

    /// Extra transparent room around the pill for its drop shadow.
    public static let shadowMargin: CGFloat = 36
    public static let maxTranscriptLines = 6
    /// Transparent space below the pill where the aurora fades onto the desktop.
    public static let auroraOverflowHeight: CGFloat = 100
    public static let auroraSideMargin: CGFloat = 60
    public static let transcriptFontSize: CGFloat = 13.5

    public static var transcriptFont: NSFont {
        NSFont.systemFont(ofSize: transcriptFontSize, weight: .regular)
    }

    public static var transcriptLineHeight: CGFloat {
        let font = transcriptFont
        return ceil(font.ascender - font.descender + font.leading)
    }

    public static var maxTranscriptHeight: CGFloat {
        transcriptLineHeight * CGFloat(maxTranscriptLines) + 2
    }

    public static func combinedTranscript(finalized: String, volatile: String) -> String {
        if !finalized.isEmpty && !volatile.isEmpty {
            return finalized + " " + volatile
        }
        return finalized.isEmpty ? volatile : finalized
    }

    /// Height the transcript text needs when wrapped to the pill's text width.
    public static func transcriptTextHeight(finalized: String, volatile: String) -> CGFloat {
        let text = combinedTranscript(finalized: finalized, volatile: volatile)
        guard !text.isEmpty else { return 0 }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: transcriptWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: transcriptFont, .paragraphStyle: paragraph]
        )
        // Round up to whole lines plus a hair of slack so descenders never clip.
        let lines = max(1, ceil((rect.height - 1) / transcriptLineHeight))
        return lines * transcriptLineHeight + 2
    }

    public static func transcriptViewportHeight(finalized: String, volatile: String) -> CGFloat {
        min(transcriptTextHeight(finalized: finalized, volatile: volatile), maxTranscriptHeight)
    }

    public static func transcriptOverflows(finalized: String, volatile: String) -> Bool {
        transcriptTextHeight(finalized: finalized, volatile: volatile) > maxTranscriptHeight + 0.5
    }

    /// Text begins directly below the physical or virtual notch.
    public static func pillTopPadding(notchHeight: CGFloat, hasPhysicalNotch: Bool = false) -> CGFloat {
        contentPadding(notchHeight: notchHeight)
    }

    public static func pillTopPadding(metrics: NotchMetrics) -> CGFloat {
        pillTopPadding(notchHeight: metrics.notchHeight, hasPhysicalNotch: metrics.hasPhysicalNotch)
    }

    /// Height excluding the transcript while listening: top and bottom padding.
    public static func listeningChromeHeight(notchHeight: CGFloat, hasPhysicalNotch: Bool = false) -> CGFloat {
        pillTopPadding(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch)
            + contentPadding(notchHeight: notchHeight)
    }

    /// Black tint over the behind-window blur: solid at the bottom of the notch, easing to
    /// a dark smoked-glass level at the panel's bottom edge.
    public static let panelBottomOpacity: Double = 0.62
    public static func panelOpacity(progress: Double) -> Double {
        let t = min(1, max(0, progress))
        let eased = t * t * (3 - 2 * t)
        return 1 + (panelBottomOpacity - 1) * eased
    }

    public static func pillHeight(
        phase: OverlayPhase,
        finalized: String,
        volatile: String,
        metrics: NotchMetrics
    ) -> CGFloat {
        pillHeight(
            phase: phase,
            finalized: finalized,
            volatile: volatile,
            notchHeight: metrics.notchHeight,
            hasPhysicalNotch: metrics.hasPhysicalNotch
        )
    }

    public static func pillHeight(
        phase: OverlayPhase,
        finalized: String,
        volatile: String,
        notchHeight: CGFloat,
        hasPhysicalNotch: Bool = false
    ) -> CGFloat {
        let fixedChrome = listeningChromeHeight(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch)
        switch phase {
        case .hidden:
            return notchHeight
        case .starting:
            // Reserve the same single line as an empty listening panel, whether or not the indicator is visible.
            return fixedChrome + transcriptLineHeight + 2
        case .downloadingModel:
            return fixedChrome + 28
        case .listening, .finalizing, .polishing:
            if finalized.isEmpty && volatile.isEmpty {
                // No instructional line: a compact panel for the bottom-anchored aurora.
                return listeningChromeHeight(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch)
                    + transcriptLineHeight + 2
            }
            let chrome = listeningChromeHeight(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch)
            return chrome + transcriptViewportHeight(finalized: finalized, volatile: volatile)
        case .inserted:
            return fixedChrome + 26
        case .copied:
            return fixedChrome + 44
        case .permissionRequired, .error:
            return fixedChrome + 48
        }
    }

    /// Largest footprint of any expanded state. Keeping the window at this size avoids
    /// AppKit window resizing while the SwiftUI shape animates.
    public static func fixedPanelFrame(metrics: NotchMetrics) -> CGRect {
        let listening = listeningChromeHeight(
            notchHeight: metrics.notchHeight,
            hasPhysicalNotch: metrics.hasPhysicalNotch
        ) + maxTranscriptHeight + 24
        let maximum = max(listening, metrics.notchHeight * 2 + 96, metrics.notchHeight)
        // Extra room for the slight overshoot of the opening spring.
        return panelFrame(metrics: metrics, pillHeight: ceil(maximum) + 12)
    }

    /// Frame of the hosting panel: top-anchored to the screen's top edge, centered,
    /// large enough for the pill plus its shadow.
    public static func panelFrame(metrics: NotchMetrics, pillHeight: CGFloat) -> CGRect {
        let width = max(expandedWidth(metrics: metrics), metrics.notchWidth + 64) + auroraSideMargin * 2
        let height = max(pillHeight, metrics.notchHeight) + auroraOverflowHeight
        let originX = metrics.screenFrame.midX - width / 2.0
        let originY = metrics.screenFrame.maxY - height
        let roundedHeight = round(height)
        return CGRect(x: round(originX), y: metrics.screenFrame.maxY - roundedHeight, width: round(width), height: roundedHeight)
    }
}
