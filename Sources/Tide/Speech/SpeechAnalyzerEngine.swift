import AVFoundation
import Foundation
import Speech

@available(macOS 26.0, *)
public actor SpeechAnalyzerEngine: SpeechEngine {
    public nonisolated let spectrumRelay: AudioSpectrumRelay? = AudioSpectrumRelay()
    public nonisolated let displayName = "Apple SpeechAnalyzer (On-Device)"
    public nonisolated let isOnDevice = true

    private var audioEngine: AVAudioEngine?
    private var hasInstalledTap = false
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<String, Error>?
    private var activeToken: UUID?
    private var isRunning = false

    public init() {}

    public func start(
        onTranscript: @escaping @Sendable (TranscriptUpdate) -> Void,
        onAudioLevel: @escaping @Sendable (CGFloat) -> Void,
        onStatus: @escaping @Sendable (SpeechEngineStatus) -> Void
    ) async throws {
        guard !isRunning else { throw SpeechEngineError.alreadyRunning }

        let token = UUID()
        isRunning = true
        activeToken = token
        onStatus(.starting)

        do {
            // Non-audio setup first (locale & on-device model assets) so we never touch the mic if cancelled early.
            let preferredLocale = Locale.current
            let resolvedLocale: Locale
            if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: preferredLocale) {
                resolvedLocale = supported
            } else if let enUS = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) {
                resolvedLocale = enUS
            } else {
                throw SpeechEngineError.localeUnsupported(preferredLocale.identifier)
            }
            try ensureActive(token)

            let transcriber = SpeechTranscriber(
                locale: resolvedLocale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            )

            let assetStatus = await AssetInventory.status(forModules: [transcriber])
            try ensureActive(token)

            switch assetStatus {
            case .installed:
                break
            case .supported, .downloading:
                onStatus(.downloadingModel)
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
                try ensureActive(token)
            case .unsupported:
                throw SpeechEngineError.localeUnsupported(resolvedLocale.identifier)
            @unknown default:
                break
            }

            // Create audio engine only when ready to capture; store immediately so cancel() can always tear it down.
            try AudioInputValidator.requireDefaultInput()
            let engine = AVAudioEngine()
            self.audioEngine = engine
            let inputNode = engine.inputNode
            let hardwareFormat = try AudioInputValidator.format(for: inputNode)

            let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber],
                considering: hardwareFormat
            ) ?? hardwareFormat
            try ensureActive(token)

            let converter: AVAudioConverter? = (hardwareFormat == targetFormat)
                ? nil
                : AVAudioConverter(from: hardwareFormat, to: targetFormat)

            if hardwareFormat != targetFormat && converter == nil {
                throw SpeechEngineError.audioConversionFailed
            }

            // Buffer incoming audio right away so opening words are preserved while the analyzer spins up.
            var continuationRef: AsyncStream<AnalyzerInput>.Continuation?
            let inputStream = AsyncStream<AnalyzerInput>(bufferingPolicy: .bufferingNewest(256)) { continuation in
                continuationRef = continuation
            }

            self.transcriber = transcriber
            self.inputContinuation = continuationRef

            let spectrumRelay = self.spectrumRelay
            let spectrumAnalyzer = AudioSpectrumAnalyzer()
            // The device may have disconnected while the speech format was being selected.
            try AudioInputValidator.revalidate(inputNode, expected: hardwareFormat)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: hardwareFormat) { buffer, _ in
                let level = AudioLevelSmoother.normalizedLevel(from: buffer)
                spectrumRelay?.send(spectrumAnalyzer.analyze(buffer))
                onAudioLevel(level)

                if let converter = converter {
                    if let converted = Self.convert(buffer: buffer, using: converter, to: targetFormat) {
                        continuationRef?.yield(AnalyzerInput(buffer: converted))
                    }
                } else {
                    continuationRef?.yield(AnalyzerInput(buffer: buffer))
                }
            }
            self.hasInstalledTap = true

            engine.prepare()
            try engine.start()
            onStatus(.listening)

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer

            self.resultsTask = Task {
                var assembler = TranscriptAssembler()
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    assembler.apply(segment: text, isFinal: result.isFinal)
                    let update = TranscriptUpdate(
                        finalized: assembler.displayFinalizedText,
                        volatile: assembler.displayVolatileText,
                        combined: assembler.combinedText,
                        commandCount: assembler.commandCount,
                        lastCommand: assembler.lastCommand,
                        lastRemovedText: assembler.lastRemovedText
                    )
                    onTranscript(update)
                }
                return assembler.combinedText
            }

            try await analyzer.start(inputSequence: inputStream)
            try ensureActive(token)
        } catch {
            await cleanup(expectedToken: token)
            throw error
        }
    }

    public func stop() async throws -> String {
        guard isRunning else { return "" }
        let token = activeToken

        // Release the microphone immediately before finalizing the transcript.
        stopAudioCapture()
        inputContinuation?.finish()
        inputContinuation = nil

        if let analyzer = analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }

        let finalText: String
        if let task = resultsTask {
            finalText = (try? await task.value) ?? ""
        } else {
            finalText = ""
        }

        await cleanup(expectedToken: token)
        return finalText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cancel() async {
        activeToken = nil
        stopAudioCapture()
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer = analyzer {
            await analyzer.cancelAndFinishNow()
        }
        resultsTask?.cancel()
        await cleanup(expectedToken: nil)
    }

    private func ensureActive(_ token: UUID) throws {
        if Task.isCancelled || activeToken != token {
            throw CancellationError()
        }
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

    private func cleanup(expectedToken: UUID?) async {
        if let expectedToken, activeToken != nil, activeToken != expectedToken {
            return
        }
        stopAudioCapture()
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer = analyzer {
            await analyzer.cancelAndFinishNow()
        }
        resultsTask?.cancel()
        analyzer = nil
        transcriber = nil
        resultsTask = nil
        activeToken = nil
        isRunning = false
    }

    private static func convert(
        buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        to format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return nil
        }

        var error: NSError?
        var consumed = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0 else {
            return nil
        }
        return outputBuffer
    }
}
