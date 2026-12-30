import SwiftUI

/// Pure black Enconvo-style notch pill with concave top ears that merge into the screen's top edge.
public struct NotchPillShape: Shape {
    public var topEarRadius: CGFloat
    public var bottomCornerRadius: CGFloat

    public init(topEarRadius: CGFloat = 12, bottomCornerRadius: CGFloat = 22) {
        self.topEarRadius = topEarRadius
        self.bottomCornerRadius = bottomCornerRadius
    }

    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topEarRadius, bottomCornerRadius) }
        set {
            topEarRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    public func path(in rect: CGRect) -> Path {
        let ear = min(topEarRadius, rect.width * 0.12, rect.height * 0.35)
        let br = min(bottomCornerRadius, (rect.width - ear * 2) / 2, rect.height - ear)

        var p = Path()
        // Start at top-left outer ear edge
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Concave curve curving down into the left wall of the pill
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
            control: CGPoint(x: rect.minX + ear, y: rect.minY)
        )
        // Left vertical edge down to bottom-left corner
        p.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - br))
        // Bottom-left rounded corner
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + ear, y: rect.maxY)
        )
        // Bottom edge
        p.addLine(to: CGPoint(x: rect.maxX - ear - br, y: rect.maxY))
        // Bottom-right rounded corner
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - ear, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - ear, y: rect.maxY)
        )
        // Right vertical edge up to top-right ear
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        // Concave curve out to top-right outer ear edge
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - ear, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

public struct LiveWaveformView: View {
    public let bars: [CGFloat]
    public let isActive: Bool

    public init(bars: [CGFloat], isActive: Bool) {
        self.bars = bars
        self.isActive = isActive
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(bars.enumerated()), id: \.offset) { index, value in
                let centerDist = abs(CGFloat(index) - CGFloat(bars.count - 1) / 2.0) / max(1, CGFloat(bars.count) / 2.0)
                let height = max(4, min(26, 4 + value * 22))
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isActive
                                ? [
                                    Color.white.opacity(0.95 - centerDist * 0.25),
                                    Color(red: 0.56, green: 0.80, blue: 1.0).opacity(0.85 - centerDist * 0.30)
                                ]
                                : [Color.white.opacity(0.35), Color.white.opacity(0.20)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3, height: height)
            }
        }
        .frame(height: 28)
    }
}

public struct NotchOverlayView: View {
    @ObservedObject public var model: NotchOverlayModel
    @State private var shapeExpanded = false
    @State private var contentVisible = false
    @State private var contentMounted = false

    public init(model: NotchOverlayModel) {
        self.model = model
    }

    private var isExpanded: Bool {
        model.phase.isExpanded
    }

    private var displayPhase: OverlayPhase {
        model.phase.isExpanded ? model.phase : model.displayedPhase
    }

    private var targetWidth: CGFloat {
        shapeExpanded ? expandedWidth : model.metrics.notchWidth + 24
    }

    private var expandedWidth: CGFloat {
        NotchOverlayLayout.expandedWidth(metrics: model.metrics)
    }

    private var cueExtraHeight: CGFloat {
        guard displayPhase != .hidden else { return 0 }
        let handsFree = model.isHandsFree && (displayPhase == .listening || displayPhase == .starting)
        let visible = handsFree || model.commandCue != nil || displayPhase == .polishing
        guard visible else { return 0 }
        if !hasTranscript, displayPhase == .listening || displayPhase == .finalizing || displayPhase == .polishing {
            return 14
        }
        // Leave room for the struck-through text as well as the command chip.
        if model.commandCue != nil && !model.commandRemovedText.isEmpty {
            return 42
        }
        return 22
    }

    private var contentHeight: CGFloat {
        NotchOverlayLayout.pillHeight(
            phase: displayPhase,
            finalized: model.finalizedTranscript,
            volatile: model.volatileTranscript,
            metrics: model.metrics
        ) + cueExtraHeight
    }

    private var targetHeight: CGFloat {
        shapeExpanded ? contentHeight : model.metrics.notchHeight
    }

    private var hasTranscript: Bool {
        !model.finalizedTranscript.isEmpty || !model.volatileTranscript.isEmpty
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

    public var body: some View {
        let canvas = NotchOverlayLayout.fixedPanelFrame(metrics: model.metrics).size
        let top = NotchOverlayLayout.pillTopPadding(metrics: model.metrics)
        let textBottom = top + NotchOverlayLayout.transcriptViewportHeight(
            finalized: model.finalizedTranscript,
            volatile: model.volatileTranscript
        ) + ((model.commandCue != nil && !model.commandRemovedText.isEmpty) ? 19 : 0)

        return ZStack(alignment: .top) {
            // Cast the shadow behind the aurora. Only the outer shadow is drawn,
            // so it neither covers nor darkens the ribbons.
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

            // Keep desktop content from washing out the light inside the panel.
            // The lower part transitions from black to the aurora's own colors.
            if showsAurora && AuroraWaveformView.isAvailable {
                pill.fill(Color.black)
                    .frame(width: targetWidth, height: targetHeight, alignment: .top)
                    .clipShape(clip)
                    .opacity(shapeExpanded ? 1.0 : 0.0)
                    .animation(.spring(response: 0.32, dampingFraction: 0.86), value: contentHeight)
                    .allowsHitTesting(false)
                    .transition(.identity)
            }

            // The aurora is behind the panel, centered on its bottom edge.
            // Its lower half spills onto the desktop without a rectangular clip.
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

            ZStack {
                pill.fill(Color.black)
                    .mask {
                        VStack(spacing: 0) {
                            Rectangle().fill(Color.white)
                            if showsAurora && AuroraWaveformView.isAvailable {
                                LinearGradient(
                                    stops: (0...8).map { step in
                                        let t = Double(step) / 8
                                        return Gradient.Stop(
                                            color: Color.white.opacity(NotchOverlayLayout.panelOpacity(progress: t)),
                                            location: t
                                        )
                                    },
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: min(NotchOverlayLayout.contentPadding(notchHeight: model.metrics.notchHeight), targetHeight * 0.5))
                            }
                        }
                    }
                pill.stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.08), Color.white.opacity(0.16)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: shapeExpanded ? 0.75 : 0
                )
                .allowsHitTesting(false)
            }
            .frame(width: targetWidth, height: targetHeight, alignment: .top)
            .clipShape(clip)
            .opacity(shapeExpanded ? 1.0 : 0.0)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: contentHeight)

            ZStack(alignment: .top) {
                if isExpanded || contentMounted {
                    panelContent
                }
            }
            .frame(width: targetWidth, height: targetHeight, alignment: .top)
            .clipShape(clip)
            .opacity(shapeExpanded ? 1.0 : 0.0)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: contentHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The black pill extends to the screen's top edge; content padding is applied above.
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
            // Unmounting removes the Metal view and invalidates its render timer.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                contentMounted = false
            }
        }
    }

    private var panelContent: some View {
        ZStack(alignment: .top) {
            expandedContent
                .padding(.horizontal, NotchOverlayLayout.horizontalPadding(metrics: model.metrics))
                .padding(.top, NotchOverlayLayout.pillTopPadding(metrics: model.metrics))
                .padding(.bottom, NotchOverlayLayout.contentPadding(notchHeight: model.metrics.notchHeight))
                .frame(width: expandedWidth, alignment: .top)
                .shadow(color: showsAurora ? Color.black.opacity(0.9) : Color.clear, radius: 2, x: 0, y: 1)

            cueOverlay

            if showsAurora && !AuroraWaveformView.isAvailable {
                LiveWaveformView(
                    bars: Array(repeating: max(0.08, model.voiceLevel), count: 28),
                    isActive: displayPhase == .listening
                )
                .padding(.bottom, 2)
                .frame(width: expandedWidth, height: contentHeight, alignment: .bottom)
            }
        }
        .frame(width: expandedWidth, alignment: .top)
        .opacity(contentVisible ? 1 : 0)
        .scaleEffect(contentVisible ? 1 : 0.96, anchor: .top)
        .allowsHitTesting(isExpanded && contentVisible)
        .transition(.identity)
    }

    @ViewBuilder
    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch displayPhase {
            case .starting:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("Starting microphone…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, alignment: .center)

            case .listening, .finalizing, .polishing:
                if hasTranscript {
                    transcriptLine
                }

            case .downloadingModel:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("Preparing on-device Apple speech model…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, alignment: .center)

            case .copied(let preview):
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.56, green: 0.80, blue: 1.0))
                        Text("Copied — press ⌘V to paste")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                    }
                    Text(preview)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

            case .inserted(let preview):
                Text(preview)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

            case .permissionRequired(let missing):
                HStack(spacing: 10) {
                    Text("Needs: \(missing.joined(separator: ", "))")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                    Spacer()
                    Button("Open Settings") {
                        model.onOpenPermissions?()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.blue)
                }

            case .error(let message):
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(red: 1.0, green: 0.65, blue: 0.60))
                    .lineLimit(2)

            case .hidden:
                EmptyView()
            }
        }
    }

    private var transcriptLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            TranscriptPreview(
                finalized: model.finalizedTranscript,
                volatile: model.volatileTranscript
            )
            if model.commandCue != nil, !model.commandRemovedText.isEmpty {
                Text(model.commandRemovedText)
                    .font(.system(size: 11.5))
                    .strikethrough(true, color: .white.opacity(0.5))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.commandCue)
    }

    private var cueOverlay: some View {
        HStack(spacing: 8) {
            if model.isHandsFree && (displayPhase == .listening || displayPhase == .starting) {
                Label(model.handsFreeBadge, systemImage: "lock.fill")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.35))
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .transition(.opacity)
            }

            Spacer(minLength: 8)

            if displayPhase == .polishing {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text("Polishing…")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.55), in: Capsule())
                .transition(.opacity)
            }

            if let cue = model.commandCue {
                Text(cue)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.62, green: 0.86, blue: 1.0))
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .background(Color.blue.opacity(0.22), in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .padding(.horizontal, NotchOverlayLayout.horizontalPadding(metrics: model.metrics))
        .padding(.bottom, NotchOverlayLayout.contentPadding(notchHeight: model.metrics.notchHeight))
        .frame(width: expandedWidth, height: contentHeight, alignment: .bottom)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.18), value: model.commandCue)
    }
}

/// Multi-line live transcript. Shows up to ~6 lines, grows with the text, and once the
/// text is longer it keeps the newest words visible at the bottom and fades the top edge.
private struct TranscriptPreview: View {
    let finalized: String
    let volatile: String

    private var viewportHeight: CGFloat {
        NotchOverlayLayout.transcriptViewportHeight(finalized: finalized, volatile: volatile)
    }

    private var overflows: Bool {
        NotchOverlayLayout.transcriptOverflows(finalized: finalized, volatile: volatile)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            styledText
                .font(.system(size: NotchOverlayLayout.transcriptFontSize, weight: .regular))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDisabled(true)
        .frame(height: viewportHeight, alignment: .bottom)
        .clipped()
        .mask(
            LinearGradient(
                stops: overflows
                    ? [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.55), location: 0.12),
                        .init(color: .black, location: 0.32),
                        .init(color: .black, location: 1)
                    ]
                    : [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 1)
                    ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: viewportHeight)
    }

    private var styledText: Text {
        if !finalized.isEmpty && !volatile.isEmpty {
            return Text(finalized + " ")
                .foregroundColor(.white)
                + Text(volatile)
                .foregroundColor(.white.opacity(0.58))
        } else if !finalized.isEmpty {
            return Text(finalized)
                .foregroundColor(.white)
        } else {
            return Text(volatile)
                .foregroundColor(.white.opacity(0.68))
        }
    }
}

/// Interpolates the shader's anchor with the same animation as the black pill.
private struct AnchoredAurora: AnimatableModifier {
    var bottom: CGFloat
    var pillWidth: CGFloat
    let textTop: CGFloat
    var textBottom: CGFloat
    let expandedWidth: CGFloat
    let hasText: Bool
    let canvas: CGSize
    let level: CGFloat
    let isActive: Bool
    let spectrum: AudioSpectrum?

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(bottom, pillWidth), textBottom) }
        set {
            bottom = newValue.first.first
            pillWidth = newValue.first.second
            textBottom = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let scale = max(0.2, pillWidth / expandedWidth)
        let width = NotchOverlayLayout.transcriptWidth * scale
        AuroraWaveformView(
            level: level,
            isActive: isActive,
            rendering: true,
            spectrum: spectrum,
            ribbon: CGRect(x: (canvas.width - width) / 2, y: bottom - 1, width: width, height: 2),
            textTop: hasText ? textTop : nil,
            textBottom: hasText ? textBottom : nil
        )
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
    }
}

/// Clip that animates the same dimensions and corners as the black background.
private struct AnimatedNotchClip: Shape {
    var width: CGFloat
    var height: CGFloat
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat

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

    func path(in rect: CGRect) -> Path {
        let bounds = CGRect(x: rect.midX - max(0, width) / 2, y: rect.minY, width: max(0, width), height: max(0, height))
        return NotchPillShape(topEarRadius: topEarRadius, bottomCornerRadius: bottomCornerRadius)
            .path(in: bounds)
    }
}

/// Everything outside the current notch shape, used to keep the panel shadow outer.
private struct OuterNotchMask: Shape {
    var clip: AnimatedNotchClip

    var animatableData: AnimatedNotchClip.AnimatableData {
        get { clip.animatableData }
        set { clip.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect.insetBy(dx: -120, dy: -120))
        path.addPath(clip.path(in: rect))
        return path
    }
}
