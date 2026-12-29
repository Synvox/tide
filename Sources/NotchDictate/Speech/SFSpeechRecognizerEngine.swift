import AVFoundation
import Foundation
import Speech

public final class SFSpeechRecognizerEngine: SpeechEngine {
    public let displayName = "SFSpeechRecognizer (On-Device)"
    public let isOnDevice = true

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestTranscript: String = ""
    private var finalContinuation: CheckedContinuation<String, Never>?
    private var isRunning = false
    private let lock = NSLock()

    public init() {}

    public func start(
        onTranscript: @escaping @Sendable (TranscriptUpdate) -> Void,
        onAudioLevel: @escaping @Sendable (CGFloat) -> Void,
        onStatus: @escaping @Sendable (SpeechEngineStatus) -> Void
    ) async throws {
        guard !isRunning else { throw SpeechEngineError.alreadyRunning }

        guard let recognizer = SFSpeechRecognizer(locale: Locale.current)
                ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            throw SpeechEngineError.onDeviceUnavailable
        }

        guard recognizer.supportsOnDeviceRecognition else {
            throw SpeechEngineError.onDeviceUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw SpeechEngineError.microphoneUnavailable
        }

        isRunning = true
        latestTranscript = ""
        self.audioEngine = engine
        self.recognitionRequest = request

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                self.lock.lock()
                self.latestTranscript = text
                self.lock.unlock()

                let update = TranscriptUpdate(
                    finalized: result.isFinal ? text : "",
                    volatile: result.isFinal ? "" : text,
                    combined: text
                )
                onTranscript(update)

                if result.isFinal {
                    self.resumeFinalIfWaiting(with: text)
                }
            } else if error != nil {
                self.lock.lock()
                let fallback = self.latestTranscript
                self.lock.unlock()
                self.resumeFinalIfWaiting(with: fallback)
            }
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            let level = AudioLevelSmoother.normalizedLevel(from: buffer)
            onAudioLevel(level)
            request.append(buffer)
        }

        engine.prepare()
        try engine.start()
        onStatus(.listening)
    }

    public func stop() async throws -> String {
        guard isRunning else { return "" }

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        recognitionRequest?.endAudio()

        let text: String = await withCheckedContinuation { continuation in
            lock.lock()
            let current = latestTranscript
            finalContinuation = continuation
            lock.unlock()

            // Safety timeout so we never hang if SFSpeechRecognizer doesn't emit isFinal
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.resumeFinalIfWaiting(with: current)
            }
        }

        cleanup()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cancel() async {
        recognitionTask?.cancel()
        resumeFinalIfWaiting(with: "")
        cleanup()
    }

    private func resumeFinalIfWaiting(with text: String) {
        lock.lock()
        let cont = finalContinuation
        finalContinuation = nil
        let resolved = text.isEmpty ? latestTranscript : text
        lock.unlock()
        cont?.resume(returning: resolved)
    }

    private func cleanup() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isRunning = false
    }
}
