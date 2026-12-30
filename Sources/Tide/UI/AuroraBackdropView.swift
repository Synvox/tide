import SwiftUI

/// Contents of the transparent window that sits directly behind the notch panel.
/// Draws the panel's outer shadow and the aurora, centered on the panel's bottom edge,
/// using the same geometry and presentation timing as `NotchOverlayView`.
struct AuroraBackdropView: View {
    @ObservedObject var model: NotchOverlayModel
    @State private var shapeExpanded = false
    @State private var contentVisible = false
    @State private var contentMounted = false

    private var isExpanded: Bool {
        model.phase.isExpanded
    }

    private var displayPhase: OverlayPhase {
        model.phase.isExpanded ? model.phase : model.displayedPhase
    }

    private var expandedWidth: CGFloat {
        NotchOverlayLayout.expandedWidth(metrics: model.metrics)
    }

    private var targetWidth: CGFloat {
        shapeExpanded ? expandedWidth : model.metrics.notchWidth + 24
    }

    private var cueExtraHeight: CGFloat {
        guard displayPhase != .hidden else { return 0 }
        let handsFree = model.isHandsFree && (displayPhase == .listening || displayPhase == .starting)
        let visible = handsFree || model.commandCue != nil || displayPhase == .polishing
        guard visible else { return 0 }
        let hasTranscript = !model.finalizedTranscript.isEmpty || !model.volatileTranscript.isEmpty
        if showsStartupPresentation {
            if model.commandCue != nil && !model.commandRemovedText.isEmpty {
                return 42
            }
            return 14
        }
        if !hasTranscript, displayPhase == .listening || displayPhase == .finalizing || displayPhase == .polishing {
            return 14
        }
        if model.commandCue != nil && !model.commandRemovedText.isEmpty {
            return 42
        }
        return 22
    }

    /// The startup panel stays the same size while the delayed indicator waits or is held.
    private var showsStartupPresentation: Bool {
        displayPhase == .starting || (displayPhase == .listening && model.showsStartingIndicator)
    }

    private var contentHeight: CGFloat {
        NotchOverlayLayout.pillHeight(
            phase: showsStartupPresentation ? .starting : displayPhase,
            finalized: model.finalizedTranscript,
            volatile: model.volatileTranscript,
            metrics: model.metrics
        ) + cueExtraHeight
    }

    private var targetHeight: CGFloat {
        shapeExpanded ? contentHeight : model.metrics.notchHeight
    }

    private var showsAurora: Bool {
        switch displayPhase {
        case .listening, .finalizing, .polishing: return true
        default: return false
        }
    }

    private var pill: NotchPillShape {
        NotchPillShape(
            topEarRadius: shapeExpanded ? NotchOverlayLayout.expandedEarRadius : 10,
            bottomCornerRadius: shapeExpanded ? 24 : 12
        )
    }

    private var clip: AnimatedNotchClip {
        AnimatedNotchClip(
            width: targetWidth,
            height: targetHeight,
            topEarRadius: shapeExpanded ? NotchOverlayLayout.expandedEarRadius : 10,
            bottomCornerRadius: shapeExpanded ? 24 : 12
        )
    }

    var body: some View {
        let canvas = NotchOverlayLayout.fixedPanelFrame(metrics: model.metrics).size
        let top = NotchOverlayLayout.pillTopPadding(metrics: model.metrics)
        let hasTranscript = !model.finalizedTranscript.isEmpty || !model.volatileTranscript.isEmpty
        let textBottom = top + NotchOverlayLayout.transcriptViewportHeight(
            finalized: model.finalizedTranscript,
            volatile: model.volatileTranscript
        ) + ((model.commandCue != nil && !model.commandRemovedText.isEmpty) ? 19 : 0)

        ZStack(alignment: .top) {
            // Outer shadow only, so it never darkens the glass or the ribbons.
            pill.fill(Color.black)
                .frame(width: targetWidth, height: targetHeight, alignment: .top)
                .shadow(color: Color.black.opacity(shapeExpanded ? 0.30 : 0.0), radius: 12, x: 0, y: 6)
                .mask {
                    OuterNotchMask(clip: clip)
                        .fill(style: FillStyle(eoFill: true))
                }
                .opacity(shapeExpanded ? 1.0 : 0.0)
                .animation(.spring(response: 0.32, dampingFraction: 0.86), value: contentHeight)
                .allowsHitTesting(false)

            if (isExpanded || contentMounted) && showsAurora && AuroraWaveformView.isAvailable {
                Color.clear
                    .frame(width: canvas.width, height: canvas.height)
                    .modifier(AnchoredAurora(
                        bottom: targetHeight,
                        pillWidth: targetWidth,
                        textTop: top,
                        textBottom: textBottom,
                        expandedWidth: expandedWidth,
                        hasText: hasTranscript,
                        canvas: canvas,
                        level: model.voiceLevel,
                        isActive: displayPhase == .listening,
                        spectrum: model.audioSpectrum
                    ))
                    .animation(.spring(response: 0.32, dampingFraction: 0.86), value: contentHeight)
                    .opacity(contentVisible ? 1 : 0)
                    .opacity(shapeExpanded ? 1 : 0)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .task(id: isExpanded) {
            await animatePresentation(expanded: isExpanded)
        }
    }

    @MainActor
    private func animatePresentation(expanded: Bool) async {
        guard !Task.isCancelled else { return }
        if expanded {
            contentMounted = true
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                shapeExpanded = true
            }
            do {
                try await Task.sleep(nanoseconds: UInt64(NotchOverlayTiming.contentRevealDelay * 1_000_000_000))
            } catch { return }
            guard !Task.isCancelled, model.phase.isExpanded else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                contentVisible = true
            }
        } else {
            withAnimation(.easeOut(duration: NotchOverlayTiming.contentFadeOut)) {
                contentVisible = false
            }
            do {
                try await Task.sleep(nanoseconds: UInt64(NotchOverlayTiming.collapseDelay * 1_000_000_000))
            } catch { return }
            guard !Task.isCancelled, !model.phase.isExpanded else { return }
            withAnimation(.spring(response: 0.31, dampingFraction: 0.92)) {
                shapeExpanded = false
            }
            do {
                let remaining = NotchOverlayTiming.contentFadeOut - NotchOverlayTiming.collapseDelay
                try await Task.sleep(nanoseconds: UInt64(max(0, remaining) * 1_000_000_000))
            } catch { return }
            guard !Task.isCancelled, !model.phase.isExpanded else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                contentMounted = false
            }
        }
    }
}
