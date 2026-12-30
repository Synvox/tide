import AppKit
import Foundation

/// Shared layout math for the expanded notch pill so SwiftUI content and the hosting
/// NSPanel agree on the pill's size. The panel stays at its maximum size, pinned to the top.
public enum NotchOverlayLayout {
    public static let expandedWidth: CGFloat = 470
    public static let horizontalPadding: CGFloat = 26
    /// Extra transparent room around the pill for its drop shadow.
    public static let shadowMargin: CGFloat = 36
    public static let maxTranscriptLines = 6
    /// Room below the transcript for the bottom-anchored aurora.
    public static let listeningBottomPadding: CGFloat = 26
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

    public static var transcriptWidth: CGFloat {
        expandedWidth - horizontalPadding * 2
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

    /// Small gap between the bottom of a physical notch and the first line of content.
    public static let physicalNotchContentGap: CGFloat = 4

    /// Top padding for expanded content. The black pill itself always reaches the top
    /// edge of the screen; only its content is pushed below a physical notch.
    public static func pillTopPadding(notchHeight: CGFloat, hasPhysicalNotch: Bool = false) -> CGFloat {
        if hasPhysicalNotch {
            return notchHeight + physicalNotchContentGap
        }
        return max(10, notchHeight * 0.34)
    }

    public static func pillTopPadding(metrics: NotchMetrics) -> CGFloat {
        pillTopPadding(notchHeight: metrics.notchHeight, hasPhysicalNotch: metrics.hasPhysicalNotch)
    }

    /// Height excluding the transcript while listening: top and bottom padding.
    public static func listeningChromeHeight(notchHeight: CGFloat, hasPhysicalNotch: Bool = false) -> CGFloat {
        pillTopPadding(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch) + listeningBottomPadding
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
        // Grow fixed-height states by the same amount as their top padding so the
        // content below the notch keeps all of its original space.
        let extraTop = pillTopPadding(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch)
            - pillTopPadding(notchHeight: notchHeight)
        switch phase {
        case .hidden:
            return notchHeight
        case .starting, .downloadingModel:
            return 56 + extraTop
        case .listening, .finalizing, .polishing:
            if finalized.isEmpty && volatile.isEmpty {
                // No instructional line: a compact panel for the bottom-anchored aurora.
                return listeningChromeHeight(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch)
                    + transcriptLineHeight + 2
            }
            let chrome = listeningChromeHeight(notchHeight: notchHeight, hasPhysicalNotch: hasPhysicalNotch)
            return chrome + transcriptViewportHeight(finalized: finalized, volatile: volatile)
        case .inserted:
            return 50 + extraTop
        case .copied:
            return 68 + extraTop
        case .permissionRequired, .error:
            return 72 + extraTop
        }
    }

    /// Largest footprint of any expanded state. Keeping the window at this size avoids
    /// AppKit window resizing while the SwiftUI shape animates.
    public static func fixedPanelFrame(metrics: NotchMetrics) -> CGRect {
        let listening = listeningChromeHeight(
            notchHeight: metrics.notchHeight,
            hasPhysicalNotch: metrics.hasPhysicalNotch
        ) + maxTranscriptHeight + 24
        let extraTop = pillTopPadding(metrics: metrics) - pillTopPadding(notchHeight: metrics.notchHeight)
        let maximum = max(listening, 108 + extraTop, metrics.notchHeight)
        // Extra room for the slight overshoot of the opening spring.
        return panelFrame(metrics: metrics, pillHeight: ceil(maximum) + 12)
    }

    /// Frame of the hosting panel: top-anchored to the screen's top edge, centered,
    /// large enough for the pill plus its shadow.
    public static func panelFrame(metrics: NotchMetrics, pillHeight: CGFloat) -> CGRect {
        let width = max(expandedWidth, metrics.notchWidth + 64) + auroraSideMargin * 2
        let height = max(pillHeight, metrics.notchHeight) + auroraOverflowHeight
        let originX = metrics.screenFrame.midX - width / 2.0
        let originY = metrics.screenFrame.maxY - height
        let roundedHeight = round(height)
        return CGRect(x: round(originX), y: metrics.screenFrame.maxY - roundedHeight, width: round(width), height: roundedHeight)
    }
}
