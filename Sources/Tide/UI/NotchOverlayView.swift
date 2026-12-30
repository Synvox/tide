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
    @State private var pulseDot = false

    public init(model: NotchOverlayModel) {
        self.model = model
    }

    private var isExpanded: Bool {
        model.phase.isExpanded
    }

    private var targetWidth: CGFloat {
        isExpanded ? NotchOverlayLayout.expandedWidth : model.metrics.notchWidth + 24
    }

    private var targetHeight: CGFloat {
        NotchOverlayLayout.pillHeight(
            phase: model.phase,
            finalized: model.finalizedTranscript,
            volatile: model.volatileTranscript,
            metrics: model.metrics
        )
    }

    private var hasTranscript: Bool {
        !model.finalizedTranscript.isEmpty || !model.volatileTranscript.isEmpty
    }

    public var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchPillShape(
                    topEarRadius: isExpanded ? 14 : 10,
                    bottomCornerRadius: isExpanded ? 24 : 12
                )
                .fill(Color.black)
                .overlay(
                    NotchPillShape(
                        topEarRadius: isExpanded ? 14 : 10,
                        bottomCornerRadius: isExpanded ? 24 : 12
                    )
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.08), Color.white.opacity(0.16)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isExpanded ? 0.75 : 0
                    )
                )
                .shadow(color: Color.black.opacity(isExpanded ? 0.45 : 0.0), radius: 18, x: 0, y: 10)

                if isExpanded {
                    expandedContent
                        .padding(.horizontal, 26)
                        .padding(.top, NotchOverlayLayout.pillTopPadding(metrics: model.metrics))
                        .padding(.bottom, 14)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            .frame(width: targetWidth, height: targetHeight)
            .opacity(isExpanded ? 1.0 : 0.0)
            .animation(.spring(response: 0.34, dampingFraction: 0.80), value: isExpanded)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: targetHeight)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The black pill extends to the screen's top edge; content padding is applied above.
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulseDot = true
            }
        }
    }

    @ViewBuilder
    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top status bar
            HStack(spacing: 8) {
                statusIndicator
                Text(statusTitle)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))

                if model.isHandsFree && (model.phase == .listening || model.phase == .starting) {
                    Label("Hands-free", systemImage: "lock.fill")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.35))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                }

                Spacer()

                if let cue = model.commandCue {
                    Text(cue)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(red: 0.62, green: 0.86, blue: 1.0))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.22), in: Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                Text(model.isHandsFree && model.phase == .listening ? "Press \(model.hotkeyBadge) to finish" : model.hotkeyBadge)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.white.opacity(0.10), in: Capsule())
            }

            switch model.phase {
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
                .padding(.top, 4)

            case .listening, .finalizing, .polishing:
                HStack(spacing: 14) {
                    AuroraWaveformView(
                        level: model.voiceLevel,
                        isActive: model.phase == .listening
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                }

                if model.phase == .polishing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("Polishing…")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }

                if hasTranscript {
                    transcriptLine
                } else if model.phase == .polishing {
                    EmptyView()
                } else {
                    Text(model.isHandsFree ? "Speak now — press \(model.hotkeyBadge) to finish · Esc to cancel" : "Speak now — release \(model.hotkeyBadge) to insert")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.48))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .lineLimit(1)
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
                .padding(.top, 4)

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

    @ViewBuilder
    private var statusIndicator: some View {
        switch model.phase {
        case .listening:
            Circle()
                .fill(Color(red: 1.0, green: 0.27, blue: 0.27))
                .frame(width: 8, height: 8)
                .shadow(color: Color.red.opacity(pulseDot ? 0.85 : 0.25), radius: pulseDot ? 6 : 2)
                .scaleEffect(pulseDot ? 1.15 : 0.90)
        case .starting, .finalizing, .polishing, .downloadingModel:
            Circle()
                .fill(Color.orange)
                .frame(width: 8, height: 8)
        case .inserted, .copied:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.green)
        case .permissionRequired, .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.orange)
        case .hidden:
            EmptyView()
        }
    }

    private var statusTitle: String {
        switch model.phase {
        case .starting: return "Starting…"
        case .listening: return "Listening"
        case .finalizing: return "Transcribing…"
        case .polishing: return "Polishing…"
        case .downloadingModel: return "Downloading Model"
        case .inserted: return "Inserted"
        case .copied: return "Copied"
        case .permissionRequired: return "Permissions Required"
        case .error: return "Dictation Error"
        case .hidden: return ""
        }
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
