import AppKit
import Foundation

public enum OverlayPhase: Equatable, Sendable {
    case hidden
    case starting
    case downloadingModel
    case listening
    case finalizing
    /// Running on-device smart corrections after the microphone has stopped.
    case polishing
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
    @Published public var phase: OverlayPhase = .hidden {
        didSet {
            if phase.isExpanded {
                displayedPhase = phase
            }
            switch phase {
            case .starting:
                if oldValue != .starting {
                    spinDelay.begin()
                }
            case .listening:
                if oldValue == .starting {
                    spinDelay.finish()
                }
            default:
                // Closing, ending, errors and permission messages clear the indicator at once.
                spinDelay.cancel()
            }
        }
    }
    /// Whether the delayed microphone indicator is shown, including its minimum display time.
    @Published public private(set) var showsStartingIndicator: Bool = false
    private let spinDelay: SpinDelay
    /// The last expanded state remains visible while the content fades out.
    public private(set) var displayedPhase: OverlayPhase = .starting
    @Published public var autoPasteActive: Bool = false
    @Published public var audioSpectrum: AudioSpectrum?
    @Published public var isHandsFree: Bool = false
    @Published public var finalizedTranscript: String = ""
    @Published public var volatileTranscript: String = ""
    /// Live mic level 0...1 (dB-mapped, per display frame) driving the aurora visualizer,
    /// which applies the Strands activity/pace smoothing itself.
    @Published public var voiceLevel: CGFloat = 0
    @Published public var waveformBars: [CGFloat] = Array(repeating: 0.08, count: 28)
    /// Brief chip shown when a voice command fires, e.g. "Scratched".
    @Published public var commandCue: String?
    /// Text removed by the latest command, shown struck through while the chip is visible.
    @Published public var commandRemovedText: String = ""
    @Published public var hotkeyBadge: String = HotkeyOption.defaultHotkey.shortBadge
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

    public var handsFreeBadge: String {
        let action = autoPasteActive ? "paste" : "copy"
        return "\(hotkeyBadge) to \(action) · Esc cancels"
    }

    public override convenience init() { self.init(spinDelay: SpinDelay()) }

    init(spinDelay: SpinDelay) {
        self.spinDelay = spinDelay
        super.init()
        spinDelay.onChange = { [weak self] visible in
            self?.showsStartingIndicator = visible
        }
    }

    /// Starts presentation for a new dictation session with a fresh delay.
    func beginStartingSession() {
        if phase == .starting {
            spinDelay.begin()
        } else {
            phase = .starting
        }
    }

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
        let spectrum: AudioSpectrum
        if demoLevelProvider != nil {
            spectrum = AudioSpectrum.demo(at: ProcessInfo.processInfo.systemUptime - demoStart, level: Float(level))
        } else {
            spectrum = levelMailbox.currentSpectrum
        }
        if audioSpectrum != spectrum {
            audioSpectrum = spectrum
        }
        let bars = levelSmoother.advance(level: level)
        if abs(level - voiceLevel) > 0.002 {
            voiceLevel = level
        }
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
        audioSpectrum = nil
        levelSmoother.reset()
        waveformBars = levelSmoother.bars
        voiceLevel = 0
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
        voiceLevel = Self.demoLevel(at: 28.0 / 60.0)
    }

    /// Synthetic speech for the demo preview, ported from React Bits Strands `speech(t)`.
    public static func demoLevel(at t: TimeInterval) -> CGFloat {
        func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let k = min(1, max(0, (x - a) / (b - a)))
            return k * k * (3 - 2 * k)
        }
        let phrase = smooth(-0.8, -0.3, 0.6 * sin(t * 2.7) + 0.5 * sin(t * 1.53 + 1.2))
        let syllable = max(0, sin(t * 17 + 1.6 * sin(t * 5.3)))
        let stress = 0.6 + 0.4 * sin(t * 3.7 + 0.7)
        return CGFloat(min(1, max(0, phrase * (0.35 + 0.65 * syllable) * (0.25 + stress))))
    }
}
