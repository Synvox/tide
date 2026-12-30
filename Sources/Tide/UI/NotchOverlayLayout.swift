import AppKit
import Foundation

/// Shared layout math for the expanded notch pill so SwiftUI content and the hosting
/// NSPanel agree on the pill's size (the panel is resized to match, so nothing clips).
public enum NotchOverlayLayout {
    public static let expandedWidth: CGFloat = 470
    public static let horizontalPadding: CGFloat = 26
    /// Extra transparent room around the pill for its drop shadow.
    public static let shadowMargin: CGFloat = 36
    public static let maxTranscriptLines = 6
    /// Height of the aurora visualizer area.
    public static let auroraHeight: CGFloat = 64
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

    public static func pillTopPadding(notchHeight: CGFloat) -> CGFloat {
        max(10, notchHeight * 0.34)
    }

    /// Height of everything above the transcript while listening: top padding, status row,
    /// waveform and the spacing between them.
    public static func listeningChromeHeight(notchHeight: CGFloat) -> CGFloat {
        pillTopPadding(notchHeight: notchHeight) + 18 + 10 + auroraHeight + 10 + 14
    }

    public static func pillHeight(
        phase: OverlayPhase,
        finalized: String,
        volatile: String,
        notchHeight: CGFloat
    ) -> CGFloat {
        switch phase {
        case .hidden:
            return notchHeight
        case .starting, .downloadingModel:
            return 96
        case .listening, .finalizing, .polishing:
            let chrome = listeningChromeHeight(notchHeight: notchHeight)
            if finalized.isEmpty && volatile.isEmpty {
                return chrome + 18
            }
            return chrome + transcriptViewportHeight(finalized: finalized, volatile: volatile)
        case .inserted:
            return 84
        case .copied:
            return 100
        case .permissionRequired, .error:
            return 108
        }
    }

    /// Frame of the hosting panel: top-anchored to the screen's top edge, centered,
    /// large enough for the pill plus its shadow.
    public static func panelFrame(metrics: NotchMetrics, pillHeight: CGFloat) -> CGRect {
        let width = max(expandedWidth, metrics.notchWidth + 64) + shadowMargin
        let height = max(pillHeight, metrics.notchHeight) + shadowMargin
        let originX = metrics.screenFrame.midX - width / 2.0
        let originY = metrics.screenFrame.maxY - height
        return CGRect(x: round(originX), y: round(originY), width: round(width), height: round(height))
    }
}
