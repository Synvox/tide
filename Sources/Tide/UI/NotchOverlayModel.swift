import AppKit
import Foundation

public enum OverlayPhase: Equatable, Sendable {
    case hidden
    case starting
    case downloadingModel
    case listening
    case finalizing
    case inserted(String)
    /// Copy mode: text is on the clipboard and the user pastes it with ⌘V.
    case copied(String)
    case permissionRequired([String])
    case error(String)

    public var isExpanded: Bool {
        self != .hidden
    }

    public var allowsPointerInteraction: Bool {
        switch self {
        case .permissionRequired, .error:
            return true
        default:
            return false
        }
    }
}

@MainActor
public final class NotchOverlayModel: NSObject, ObservableObject {
    @Published public var phase: OverlayPhase = .hidden
    @Published public var isHandsFree: Bool = false
    @Published public var finalizedTranscript: String = ""
    @Published public var volatileTranscript: String = ""
    @Published public var waveformBars: [CGFloat] = Array(repeating: 0.08, count: 28)
    @Published public var hotkeyBadge: String = HotkeyOption.rightOption.shortBadge
    @Published public var metrics: NotchMetrics = NotchMetrics(
        screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        notchWidth: NotchGeometry.defaultVirtualNotchWidth,
        notchHeight: NotchGeometry.defaultVirtualNotchHeight,
        hasPhysicalNotch: false
    )

    public var onOpenPermissions: (() -> Void)?

    /// Written by the audio tap thread, drained once per display frame on the main thread.
    public let levelMailbox = AudioLevelMailbox()

    private var levelSmoother = AudioLevelSmoother(barCount: 28)
    private var displayLink: CADisplayLink?
    private var fallbackTimer: Timer?
    private var demoLevelProvider: ((TimeInterval) -> CGFloat)?
    private var demoStart: TimeInterval = 0

    public var isLevelDisplayRunning: Bool {
        displayLink != nil || fallbackTimer != nil
    }

    public override init() { super.init() }

    /// Starts the ~60 Hz display-rate update loop that turns buffered audio levels into bars.
    public func startLevelDisplay(demoLevelProvider: ((TimeInterval) -> CGFloat)? = nil) {
        self.demoLevelProvider = demoLevelProvider
        demoStart = ProcessInfo.processInfo.systemUptime
        guard !isLevelDisplayRunning else { return }

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let link = screen.displayLink(target: self, selector: #selector(displayLinkFired(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallbackTimer = timer
        }
    }

    public func stopLevelDisplay() {
        displayLink?.invalidate()
        displayLink = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        demoLevelProvider = nil
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        tick()
    }

    private func tick() {
        let level: CGFloat
        if let demoLevelProvider {
            level = demoLevelProvider(ProcessInfo.processInfo.systemUptime - demoStart)
        } else {
            level = CGFloat(levelMailbox.drain())
        }
        let bars = levelSmoother.advance(level: level)
        if bars != waveformBars {
            waveformBars = bars
        }
    }

    /// Legacy entry point: stores a level for the next display frame (never publishes directly).
    public func pushAudioLevel(_ level: CGFloat) {
        levelMailbox.submit(Float(level))
    }

    public func resetWaveform() {
        levelMailbox.reset()
        levelSmoother.reset()
        waveformBars = levelSmoother.bars
    }

    public func applyDemoState() {
        isHandsFree = false
        phase = .listening
        finalizedTranscript = "Hey, let's build the native Swift notch dictation app with live on-device transcription. The panel should grow as I keep talking so I can read several lines of what I just said,"
        volatileTranscript = "and the newest words stay visible at the bottom while older lines fade out at the top."
        // Prime the scrolling history so the screenshot shows a lively waveform.
        for i in 0..<28 {
            let t = Double(i) / 60.0
            _ = levelSmoother.advance(level: Self.demoLevel(at: t))
        }
        waveformBars = levelSmoother.bars
    }

    /// Synthetic speech-like envelope: syllables at ~4 Hz grouped into words with short pauses.
    public static func demoLevel(at t: TimeInterval) -> CGFloat {
        let syllable = pow(max(0, sin(t * 2 * .pi * 4.1)), 1.6)
        let word = 0.55 + 0.45 * sin(t * 2 * .pi * 0.9)
        let pause = sin(t * 2 * .pi * 0.23) > -0.75 ? 1.0 : 0.05
        let detail = 0.85 + 0.15 * sin(t * 2 * .pi * 11.0)
        return CGFloat(min(1, max(0, syllable * word * pause * detail)))
    }
}
