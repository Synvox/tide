import SwiftUI

/// Presentation-only hint shown while listening before any words arrive.
/// It is never added to the transcript.
enum StartSpeakingPlaceholder {
    static let text = "Start Speaking..."
    static let shimmerSweepDuration: TimeInterval = 1.5
    static let shimmerPauseDuration: TimeInterval = 0.5
    /// Width of the highlight band relative to the text width.
    static let shimmerBandWidth: CGFloat = 0.5
    static let shimmerOpacity: Double = 0.62

    /// Position of the sweep, from 0 to 1, or nil during the pause between sweeps.
    static func shimmerProgress(elapsed: TimeInterval) -> Double? {
        let cycle = shimmerSweepDuration + shimmerPauseDuration
        let t = max(0, elapsed).truncatingRemainder(dividingBy: cycle)
        guard t < shimmerSweepDuration else { return nil }
        let x = t / shimmerSweepDuration
        // Ease gently while keeping continuous movement through the middle.
        return x * x * (3 - 2 * x)
    }

    static func isVisible(
        phase: OverlayPhase,
        finalized: String,
        volatile: String,
        showsStartingIndicator: Bool,
        commandCue: String?
    ) -> Bool {
        phase == .listening
            && finalized.isEmpty
            && volatile.isEmpty
            && !showsStartingIndicator
            && commandCue == nil
    }
}

extension NotchOverlayModel {
    var showsStartSpeakingPlaceholder: Bool {
        StartSpeakingPlaceholder.isVisible(
            phase: phase,
            finalized: finalizedTranscript,
            volatile: volatileTranscript,
            showsStartingIndicator: showsStartingIndicator,
            commandCue: commandCue
        )
    }
}

struct StartSpeakingPlaceholderView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()

    private var label: some View {
        Text(StartSpeakingPlaceholder.text)
            .font(.system(size: NotchOverlayLayout.transcriptFontSize, weight: .regular))
            .multilineTextAlignment(.leading)
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: NotchOverlayLayout.transcriptLineHeight + 2, alignment: .top)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(StartSpeakingPlaceholder.text)
            .transaction { $0.animation = nil }
            .onAppear { startDate = Date() }
    }

    @ViewBuilder
    private var content: some View {
        if reduceMotion {
            label.foregroundColor(.gray)
        } else {
            TimelineView(.animation) { context in
                label
                    .foregroundColor(.gray)
                    .overlay {
                        GeometryReader { proxy in
                            if let progress = StartSpeakingPlaceholder.shimmerProgress(
                                elapsed: context.date.timeIntervalSince(startDate)
                            ) {
                                let width = proxy.size.width
                                let band = width * StartSpeakingPlaceholder.shimmerBandWidth
                                LinearGradient(
                                    stops: [
                                        .init(color: .white.opacity(0), location: 0),
                                        .init(color: .white.opacity(StartSpeakingPlaceholder.shimmerOpacity * 0.3), location: 0.25),
                                        .init(color: .white.opacity(StartSpeakingPlaceholder.shimmerOpacity), location: 0.5),
                                        .init(color: .white.opacity(StartSpeakingPlaceholder.shimmerOpacity * 0.3), location: 0.75),
                                        .init(color: .white.opacity(0), location: 1)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: band, height: proxy.size.height)
                                // Begin and end completely outside the text so looping is seamless.
                                .offset(x: -band + (width + band) * CGFloat(progress))
                            }
                        }
                        .mask(label)
                        .allowsHitTesting(false)
                    }
            }
        }
    }
}
