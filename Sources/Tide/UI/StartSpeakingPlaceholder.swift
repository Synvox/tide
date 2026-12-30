import SwiftUI

/// Presentation-only hint shown while listening before any words arrive.
/// It is never added to the transcript.
enum StartSpeakingPlaceholder {
    static let text = "Start Speaking"
    static let stepInterval: TimeInterval = 0.400
    static let dotCounts = [1, 2, 3, 2]

    static func dots(at step: Int, reduceMotion: Bool = false) -> String {
        if reduceMotion { return "..." }
        let index = ((step % dotCounts.count) + dotCounts.count) % dotCounts.count
        return String(repeating: ".", count: dotCounts[index])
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
    @State private var step = 0
    @State private var timer: Timer?

    var body: some View {
        ZStack(alignment: .leading) {
            // Reserve the full width so the words stay put as the dots change.
            Text(StartSpeakingPlaceholder.text + "...")
                .hidden()
            Text(StartSpeakingPlaceholder.text + StartSpeakingPlaceholder.dots(at: step, reduceMotion: reduceMotion))
                .foregroundColor(.gray)
        }
        .font(.system(size: NotchOverlayLayout.transcriptFontSize, weight: .regular))
        .multilineTextAlignment(.leading)
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: NotchOverlayLayout.transcriptLineHeight + 2, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StartSpeakingPlaceholder.text + "...")
        .transaction { $0.animation = nil }
        .onAppear { restartTimer() }
        .onDisappear { stopTimer() }
        .onChange(of: reduceMotion) { _, _ in restartTimer() }
    }

    private func restartTimer() {
        stopTimer()
        step = 0
        guard !reduceMotion else { return }
        let t = Timer(timeInterval: StartSpeakingPlaceholder.stepInterval, repeats: true) { _ in
            MainActor.assumeIsolated {
                step = (step + 1) % StartSpeakingPlaceholder.dotCounts.count
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
