import Foundation

public struct TranscriptUpdate: Equatable, Sendable {
    public let finalized: String
    public let volatile: String
    public let combined: String
    /// Number of voice commands applied to the finalized text so far in this session.
    public let commandCount: Int
    /// The most recent voice command applied, if any.
    public let lastCommand: VoiceCommand?
    /// Text removed by the most recent removing command.
    public let lastRemovedText: String

    public init(
        finalized: String,
        volatile: String,
        combined: String,
        commandCount: Int = 0,
        lastCommand: VoiceCommand? = nil,
        lastRemovedText: String = ""
    ) {
        self.finalized = finalized
        self.volatile = volatile
        self.combined = combined
        self.commandCount = commandCount
        self.lastCommand = lastCommand
        self.lastRemovedText = lastRemovedText
    }
}

public enum SpeechEngineStatus: Equatable, Sendable {
    case idle
    case starting
    case downloadingModel
    case listening
    case finalizing
    case error(String)
}

public enum SpeechEngineError: LocalizedError, Sendable {
    case microphoneUnavailable
    case localeUnsupported(String)
    case onDeviceUnavailable
    case alreadyRunning
    case audioConversionFailed

    public var errorDescription: String? {
        switch self {
        case .microphoneUnavailable:
            return "No microphone available. Connect one or select an input in System Settings → Sound → Input."
        case .localeUnsupported(let id):
            return "On-device speech model is not available for locale \(id)."
        case .onDeviceUnavailable:
            return "On-device speech recognition is unavailable on this Mac."
        case .alreadyRunning:
            return "Speech engine is already recording."
        case .audioConversionFailed:
            return "Could not convert microphone audio to the speech model format."
        }
    }
}

/// Extensible on-device speech-to-text protocol.
/// Additional engines (WhisperKit, Parakeet CoreML) can conform to this protocol.
public protocol SpeechEngine: AnyObject, Sendable {
    var spectrumRelay: AudioSpectrumRelay? { get }
    var displayName: String { get }
    var isOnDevice: Bool { get }

    func start(
        onTranscript: @escaping @Sendable (TranscriptUpdate) -> Void,
        onAudioLevel: @escaping @Sendable (CGFloat) -> Void,
        onStatus: @escaping @Sendable (SpeechEngineStatus) -> Void
    ) async throws

    func stop() async throws -> String
    func cancel() async
}

public extension SpeechEngine {
    var spectrumRelay: AudioSpectrumRelay? { nil }
}
