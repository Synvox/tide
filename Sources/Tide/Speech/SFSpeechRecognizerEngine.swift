import AVFoundation
import Foundation
import Speech

public final class SFSpeechRecognizerEngine: SpeechEngine, @unchecked Sendable {
    public let spectrumRelay: AudioSpectrumRelay? = AudioSpectrumRelay()
    public let displayName = "SFSpeechRecognizer (On-Device)"
    public let isOnDevice = true

    private var audioEngine: AVAudioEngine?
    private var hasInstalledTap = false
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
        lock.lock()
        guard !isRunning else {
            lock.unlock()
            throw SpeechEngineError.alreadyRunning
        }
        isRunning = true
        latestTranscript = ""
        lock.unlock()

        onStatus(.starting)

        do {
            try Task.checkCancellation()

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
            self.audioEngine = engine
            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                throw SpeechEngineError.microphoneUnavailable
            }

            self.recognitionRequest = request

            self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    let rawText = result.bestTranscription.formattedString
                    let processed = VoiceCommandParser.process(rawText)
                    let text = processed.text
                    self.lock.lock()
                    self.latestTranscript = text
                    self.lock.unlock()

                    let update = TranscriptUpdate(
                        finalized: result.isFinal ? text : "",
                        volatile: result.isFinal ? "" : text,
                        combined: text,
                        commandCount: processed.commands.count,
                        lastCommand: processed.commands.last,
                        lastRemovedText: processed.lastRemovedText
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

            let spectrumRelay = self.spectrumRelay
            let spectrumAnalyzer = AudioSpectrumAnalyzer()
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                let level = AudioLevelSmoother.normalizedLevel(from: buffer)
                spectrumRelay?.send(spectrumAnalyzer.analyze(buffer))
                onAudioLevel(level)
                request.append(buffer)
            }
            self.hasInstalledTap = true

            engine.prepare()
            try engine.start()
            try Task.checkCancellation()
            onStatus(.listening)
        } catch {
            cleanup()
            throw error
        }
    }

    public func stop() async throws -> String {
        lock.lock()
        let running = isRunning
        lock.unlock()
        guard running else { return "" }

        stopAudioCapture()
        recognitionRequest?.endAudio()

        let text: String = await withCheckedContinuation { continuation in
            lock.lock()
            let current = latestTranscript
            finalContinuation = continuation
            lock.unlock()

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

    private func stopAudioCapture() {
        guard let engine = audioEngine else { return }
        if hasInstalledTap {
            engine.inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
        audioEngine = nil
    }

    private func cleanup() {
        stopAudioCapture()
        recognitionRequest = nil
        recognitionTask = nil
        lock.lock()
        isRunning = false
        lock.unlock()
    }
}
