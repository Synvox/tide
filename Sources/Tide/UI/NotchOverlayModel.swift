import Foundation

public enum OverlayPhase: Equatable, Sendable {
    case hidden
    case starting
    case downloadingModel
    case listening
    case finalizing
    case inserted(String)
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
public final class NotchOverlayModel: ObservableObject {
    @Published public var phase: OverlayPhase = .hidden
    @Published public var isHandsFree: Bool = false
    @Published public var finalizedTranscript: String = ""
    @Published public var volatileTranscript: String = ""
    @Published public var waveformBars: [CGFloat] = Array(repeating: 0.10, count: 28)
    @Published public var hotkeyBadge: String = HotkeyOption.rightOption.shortBadge
    @Published public var metrics: NotchMetrics = NotchMetrics(
        screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        notchWidth: NotchGeometry.defaultVirtualNotchWidth,
        notchHeight: NotchGeometry.defaultVirtualNotchHeight,
        hasPhysicalNotch: false
    )

    public var onOpenPermissions: (() -> Void)?

    private var levelSmoother = AudioLevelSmoother(barCount: 28)

    public init() {}

    public func pushAudioLevel(_ level: CGFloat) {
        waveformBars = levelSmoother.push(normalizedLevel: level)
    }

    public func resetWaveform() {
        levelSmoother.reset()
        waveformBars = levelSmoother.bars
    }

    public func applyDemoState() {
        isHandsFree = false
        phase = .listening
        finalizedTranscript = "Hey, let's build the native Swift notch dictation app"
        volatileTranscript = "with live on-device transcription..."
        waveformBars = [
            0.12, 0.18, 0.24, 0.34, 0.42, 0.56, 0.48, 0.68, 0.82, 0.64,
            0.90, 0.76, 0.96, 0.88, 0.94, 0.78, 0.86, 0.62, 0.72, 0.50,
            0.58, 0.40, 0.34, 0.26, 0.20, 0.16, 0.12, 0.10
        ]
    }
}
